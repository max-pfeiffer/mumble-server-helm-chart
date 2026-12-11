#!/usr/bin/env python3
"""Creates the channels configured in the Helm chart (values `channels.tree`) on the Mumble server.

Runs as a sidecar container in the Mumble server pod and talks to the Ice interface of the Mumble server on
localhost. Channels are only created, never deleted: missing channels are created, the description and position
of existing channels are updated if they are set in the configuration. Channels created in the Mumble client
are kept.

The configuration is applied when the Mumble server becomes reachable (also after a restart of the Mumble server
container) and whenever the configuration file changes, e.g. when Kubernetes updates the mounted ConfigMap.

Usage:
  provision_channels.py                         Apply the configuration, runs until SIGTERM
  provision_channels.py --list                  Print the channels on the Mumble server as JSON Lines
  provision_channels.py --init-secret FILE...   Write a random Ice secret to the files which don't exist yet
"""

import hashlib
import json
import logging
import os
import secrets
import signal
import sys
import threading
from pathlib import Path

LOG = logging.getLogger("channel-provisioner")

ICE_ENDPOINT = os.environ.get("ICE_ENDPOINT", "tcp -h 127.0.0.1 -p 6502")
CONFIG_FILE = Path(os.environ.get("CONFIG_FILE", "/config/channels.json"))
SLICE_FILE = Path(os.environ.get("SLICE_FILE", "/app/MumbleServer.ice"))
# File containing the Ice secret of the Mumble server (icesecretwrite), optional
ICE_SECRET_FILE = os.environ.get("ICE_SECRET_FILE", "")
# Seconds between checks for configuration changes and restarts of the Mumble server
CHECK_INTERVAL = float(os.environ.get("CHECK_INTERVAL", "30"))
# Seconds between attempts while the configuration has not been applied yet, e.g. while Mumble is starting
RETRY_INTERVAL = float(os.environ.get("RETRY_INTERVAL", "2"))
CHANNEL_KEYS = {"name", "description", "position", "default", "children"}
# Ice transmits the position as 32-bit integer
POSITION_MIN = -(2**31)
POSITION_MAX = 2**31 - 1


class ConfigError(ValueError):
    """The channel configuration is invalid."""


def validate(channels, path=""):
    """Validates the channel tree and returns the number of channels marked as default."""
    if not isinstance(channels, list):
        raise ConfigError(f"{path or 'channels'}: expected a list of channels")
    defaults = 0
    names = set()
    for channel in channels:
        if not isinstance(channel, dict):
            raise ConfigError(f"{path or 'channels'}: expected a channel object, got {channel!r}")
        name = channel.get("name")
        if not isinstance(name, str) or not name.strip():
            raise ConfigError(f"{path or 'channels'}: every channel needs a non-empty name")
        channel_path = f"{path}/{name}"
        unknown = set(channel) - CHANNEL_KEYS
        if unknown:
            raise ConfigError(f"{channel_path}: unknown keys {sorted(unknown)}")
        if name in names:
            raise ConfigError(f"{channel_path}: channel names must be unique within the same parent channel")
        names.add(name)
        if "description" in channel and not isinstance(channel["description"], str):
            raise ConfigError(f"{channel_path}: description must be a string")
        if "position" in channel and (
            isinstance(channel["position"], bool) or not isinstance(channel["position"], int)
        ):
            raise ConfigError(f"{channel_path}: position must be an integer")
        if "position" in channel and not POSITION_MIN <= channel["position"] <= POSITION_MAX:
            raise ConfigError(f"{channel_path}: position must be between {POSITION_MIN} and {POSITION_MAX}")
        if "default" in channel and not isinstance(channel["default"], bool):
            raise ConfigError(f"{channel_path}: default must be true or false")
        defaults += 1 if channel.get("default") else 0
        defaults += validate(channel.get("children", []), channel_path)
    if not path and defaults > 1:
        raise ConfigError("only one channel can be the default channel")
    return defaults


def describe(error):
    """Short description of an exception for the log, Ice exceptions have a multi-line string representation."""
    lines = str(error).strip().splitlines()
    # Ice exceptions without message only repeat their type, e.g. "exception ::MumbleServer::NestingLimitException"
    if not lines or lines[0].startswith("exception ::"):
        return type(error).__name__
    return f"{type(error).__name__}: {lines[0]}"


def reconcile(server, channels, fatal=()):
    """Creates missing channels and updates description and position of existing ones.

    `server` is a MumbleServer.ServerPrx (or an object with the same methods). Errors are logged per channel and
    the remaining channels are still applied. Sub-channels of a channel which could not be created are skipped.
    Exceptions of the types in `fatal` (e.g. a lost connection) are raised instead. Returns the number of errors.
    """
    existing = {}
    for state in server.getChannels().values():
        existing.setdefault((state.parent, state.name), state)

    default_channel_id = None
    errors = 0

    def apply(items, parent_id, parent_path):
        nonlocal default_channel_id, errors
        for item in items:
            path = f"{parent_path}/{item['name']}"
            try:
                state = existing.get((parent_id, item["name"]))
                if state is None:
                    channel_id = server.addChannel(item["name"], parent_id)
                    state = server.getChannelState(channel_id)
                    LOG.info("Created channel %s (ID %d)", path, channel_id)
            except fatal:
                raise
            except Exception as e:  # pylint: disable=broad-exception-caught
                LOG.error("Cannot create channel %s, skipping it and its sub-channels: %s", path, describe(e))
                errors += 1
                continue
            try:
                changed = []
                if "description" in item and state.description != item["description"]:
                    state.description = item["description"]
                    changed.append("description")
                if "position" in item and state.position != item["position"]:
                    state.position = item["position"]
                    changed.append("position")
                if changed:
                    server.setChannelState(state)
                    LOG.info("Updated %s of channel %s", " and ".join(changed), path)
            except fatal:
                raise
            except Exception as e:  # pylint: disable=broad-exception-caught
                LOG.error("Cannot update channel %s: %s", path, describe(e))
                errors += 1
            if item.get("default"):
                default_channel_id = state.id
            apply(item.get("children", []), state.id, path)

    # The root channel always has ID 0
    apply(channels, 0, "")

    # Stored in the database of the virtual server, overrides the setting in the config file and is applied
    # without a restart
    try:
        if default_channel_id is not None and server.getConf("defaultchannel") != str(default_channel_id):
            server.setConf("defaultchannel", str(default_channel_id))
            LOG.info("Set default channel to ID %d", default_channel_id)
    except fatal:
        raise
    except Exception as e:  # pylint: disable=broad-exception-caught
        LOG.error("Cannot set the default channel: %s", describe(e))
        errors += 1
    return errors


def parse_config(raw):
    """Returns the validated channel tree of the configuration file content."""
    try:
        config = json.loads(raw)
    except json.JSONDecodeError as e:
        raise ConfigError(f"{CONFIG_FILE}: invalid JSON: {e}") from e
    channels = config.get("channels", []) if isinstance(config, dict) else config
    validate(channels)
    return channels


def list_channels(server):
    """Returns the channels of a virtual server as list of dicts, sorted by path. The root channel is omitted."""
    channels = server.getChannels()
    default_channel = server.getConf("defaultchannel")

    def path(state):
        names = []
        while state.id != 0:
            names.append(state.name)
            state = channels[state.parent]
        return "/" + "/".join(reversed(names))

    result = [
        {
            "path": path(state),
            "id": state.id,
            "position": state.position,
            "description": state.description,
            "temporary": state.temporary,
            "default": str(state.id) == default_channel,
        }
        for state in channels.values()
        if state.id != 0
    ]
    return sorted(result, key=lambda c: c["path"])


def init_secret(paths):
    """Writes the same random secret to all files which don't exist yet and returns the secret.

    The secret of an existing file is kept, e.g. after a restart of the container, so the Mumble server and the
    provisioner keep using the same secret. Files are only readable by the owner and the group (fsGroup).
    """
    existing = [path for path in paths if path.exists()]
    secret = existing[0].read_text(encoding="utf-8").strip() if existing else secrets.token_hex(32)
    if not secret:
        raise ValueError(f"{existing[0]} is empty")
    for path in paths:
        if path not in existing:
            fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o640)
            with os.fdopen(fd, "w", encoding="utf-8") as file:
                file.write(secret)
    return secret


def read_secret():
    """Returns the Ice secret from ICE_SECRET_FILE, or None if no secret is configured."""
    if not ICE_SECRET_FILE:
        return None
    secret = Path(ICE_SECRET_FILE).read_text(encoding="utf-8").strip()
    if not secret:
        raise ValueError(f"{ICE_SECRET_FILE} is empty")
    return secret


def connect():  # pragma: no cover - needs Ice
    """Loads the Ice slice and returns the Ice and MumbleServer modules, the communicator and the Meta proxy."""
    import Ice  # pylint: disable=import-outside-toplevel

    slice_dir = Ice.getSliceDir() or "/usr/share/ice/slice"
    Ice.loadSlice("", ["-I" + slice_dir, str(SLICE_FILE)])
    import MumbleServer  # pylint: disable=import-outside-toplevel,import-error

    init_data = Ice.InitializationData()
    init_data.properties = Ice.createProperties()
    init_data.properties.setProperty("Ice.ImplicitContext", "Shared")
    # Fail fast if the Mumble server does not respond, the loop retries
    init_data.properties.setProperty("Ice.Default.Timeout", "10000")
    secret = read_secret()
    communicator = Ice.initialize(init_data)
    if secret:
        # Sent with every call, required for reading and writing by icesecretread and icesecretwrite
        communicator.getImplicitContext().put("secret", secret)
    meta = MumbleServer.MetaPrx.uncheckedCast(communicator.stringToProxy(f"Meta:{ICE_ENDPOINT}"))
    return Ice, communicator, meta


def print_channels():  # pragma: no cover - needs a running Mumble server, tested by e2e-test.sh
    """Prints the channels of all booted virtual servers as JSON Lines, used for debugging and the e2e test."""
    _, communicator, meta = connect()
    with communicator:
        for server in meta.getBootedServers():
            server_id = server.id()
            for channel in list_channels(server):
                print(json.dumps({"server": server_id, **channel}, sort_keys=True))


def run(stop):  # pragma: no cover - needs a running Mumble server, tested by e2e-test.sh
    Ice, communicator, meta = connect()  # pylint: disable=invalid-name

    with communicator:

        # Hash of the configuration which was applied (or failed) since the Mumble server became reachable
        handled_hash = None
        # Uptime of the Mumble server in seconds, decreases if it restarted between two checks
        last_uptime = 0
        waiting_logged = False
        while not stop.is_set():
            config_hash = None
            try:
                # Fails while the Mumble server is not running, e.g. during startup or after a container restart.
                # The configuration is then applied again once it is reachable, which also covers an empty
                # database (e.g. without persistence).
                uptime = meta.getUptime()
                if uptime < last_uptime:
                    LOG.info("Mumble server restarted")
                    handled_hash = None
                last_uptime = uptime
                raw = CONFIG_FILE.read_bytes()
                config_hash = hashlib.sha256(raw).hexdigest()
                if config_hash != handled_hash:
                    servers = meta.getBootedServers()
                    if not servers:
                        if not waiting_logged:
                            LOG.info("Waiting for the Mumble server to boot")
                            waiting_logged = True
                    else:
                        waiting_logged = False
                        channels = parse_config(raw)
                        errors = 0
                        for server in servers:
                            LOG.info("Applying channel configuration to virtual server %d", server.id())
                            errors += reconcile(server, channels, fatal=Ice.LocalException)
                        if errors:
                            # Retried when the configuration changes or the Mumble server restarts
                            LOG.error("Channel configuration applied with %d errors", errors)
                        else:
                            LOG.info("Channel configuration applied")
                        handled_hash = config_hash
            except Ice.LocalException as e:
                if not waiting_logged:
                    LOG.info("Waiting for the Ice interface of the Mumble server at %s (%s)", ICE_ENDPOINT,
                             type(e).__name__)
                    waiting_logged = True
                handled_hash = None
                last_uptime = 0
            except ConfigError as e:
                LOG.error("Invalid channel configuration, not applied: %s", e)
                handled_hash = config_hash
            except OSError as e:
                LOG.error("Cannot read %s: %s", CONFIG_FILE, e)
            except Exception:  # pylint: disable=broad-exception-caught
                # Never exit: a crash-looping container makes the pod not ready, which disconnects all Mumble users
                LOG.exception("Unexpected error, retried when the configuration changes or the Mumble server restarts")
                handled_hash = config_hash
            stop.wait(CHECK_INTERVAL if handled_hash else RETRY_INTERVAL)


def main():
    args = sys.argv[1:]
    if args == ["--list"]:
        print_channels()
        return
    if args[:1] == ["--init-secret"] and args[1:]:
        init_secret([Path(arg) for arg in args[1:]])
        print(f"Ice secret written to {', '.join(args[1:])}")
        return
    if args:
        sys.exit(f"Usage: {sys.argv[0]} [--list | --init-secret FILE...]")

    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s", stream=sys.stdout)
    stop = threading.Event()

    def handle_signal(signum, _frame):
        LOG.info("Received signal %d, exiting", signum)
        stop.set()

    # PID 1 ignores SIGTERM without a handler, Kubernetes would kill the container only after the grace period
    signal.signal(signal.SIGTERM, handle_signal)
    signal.signal(signal.SIGINT, handle_signal)
    run(stop)


if __name__ == "__main__":
    main()
