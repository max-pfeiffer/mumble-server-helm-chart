"""Unit tests for provision_channels.py, run with: make image-test"""

import json
import os
import stat
import tempfile
import unittest
from dataclasses import dataclass, field
from pathlib import Path
from unittest import mock

import provision_channels
from provision_channels import ConfigError, init_secret, list_channels, parse_config, read_secret, reconcile, validate


@dataclass
class Channel:
    """Same fields as MumbleServer.Channel"""

    id: int
    name: str
    parent: int
    links: list = field(default_factory=list)
    description: str = ""
    temporary: bool = False
    position: int = 0


class FakeServer:
    """Implements the methods of MumbleServer.ServerPrx used by reconcile()"""

    def __init__(self, channels=(), conf=None, fail_on=None, error=ValueError):
        # Channel name for which addChannel and setChannelState raise `error`
        self.fail_on = fail_on
        self.error = error
        self.channels = {0: Channel(0, "Root", -1)}
        for channel in channels:
            self.channels[channel.id] = channel
        self.conf = dict(conf or {})
        self.calls = []

    def getChannels(self):
        return {k: Channel(**vars(v)) for k, v in self.channels.items()}

    def getChannelState(self, channel_id):
        return Channel(**vars(self.channels[channel_id]))

    def addChannel(self, name, parent):
        if name == self.fail_on:
            raise self.error("rejected")
        channel_id = max(self.channels) + 1
        self.channels[channel_id] = Channel(channel_id, name, parent)
        self.calls.append(("addChannel", name, parent))
        return channel_id

    def setChannelState(self, state):
        if state.name == self.fail_on:
            raise self.error("rejected")
        self.channels[state.id] = Channel(**vars(state))
        self.calls.append(("setChannelState", state.id))

    def getConf(self, key):
        return self.conf.get(key, "")

    def setConf(self, key, value):
        self.conf[key] = value
        self.calls.append(("setConf", key, value))

    def tree(self, parent=0):
        """Channel names as nested dict"""
        return {c.name: self.tree(c.id) for c in self.channels.values() if c.parent == parent}


class ReconcileTest(unittest.TestCase):
    def test_creates_nested_channels(self):
        server = FakeServer()
        reconcile(server, [
            {"name": "Lobby"},
            {"name": "Gaming", "children": [{"name": "Team A"}, {"name": "Team B", "children": [{"name": "X"}]}]},
        ])
        self.assertEqual(server.tree(), {"Lobby": {}, "Gaming": {"Team A": {}, "Team B": {"X": {}}}})

    def test_is_idempotent(self):
        server = FakeServer()
        config = [{"name": "Lobby", "description": "Hi", "position": 1, "default": True,
                   "children": [{"name": "Sub"}]}]
        reconcile(server, config)
        server.calls.clear()
        reconcile(server, config)
        self.assertEqual(server.calls, [])

    def test_keeps_existing_channels_and_matches_by_parent(self):
        server = FakeServer([Channel(1, "Existing", 0), Channel(2, "Sub", 1), Channel(3, "Manual", 0)])
        reconcile(server, [{"name": "Existing", "children": [{"name": "Sub"}, {"name": "New"}]}, {"name": "Sub"}])
        self.assertEqual(server.tree(), {
            "Existing": {"Sub": {}, "New": {}},
            "Manual": {},
            "Sub": {},
        })

    def test_updates_description_and_position_only_if_set(self):
        server = FakeServer([Channel(1, "A", 0, description="old", position=5), Channel(2, "B", 0, description="keep")])
        reconcile(server, [{"name": "A", "description": "new", "position": 0}, {"name": "B"}])
        self.assertEqual(server.channels[1].description, "new")
        self.assertEqual(server.channels[1].position, 0)
        self.assertEqual(server.channels[2].description, "keep")
        self.assertEqual(server.calls, [("setChannelState", 1)])

    def test_sets_description_of_new_channel(self):
        server = FakeServer()
        reconcile(server, [{"name": "A", "description": "<b>Hello</b>", "position": 3}])
        self.assertEqual(server.channels[1].description, "<b>Hello</b>")
        self.assertEqual(server.channels[1].position, 3)

    def test_sets_default_channel(self):
        server = FakeServer()
        reconcile(server, [{"name": "A"}, {"name": "B", "children": [{"name": "C", "default": True}]}])
        self.assertEqual(server.conf["defaultchannel"], "3")

    def test_continues_after_a_failed_channel(self):
        server = FakeServer(fail_on="Bad")
        errors = reconcile(server, [
            {"name": "Bad", "children": [{"name": "Child"}]},
            {"name": "Good", "default": True, "children": [{"name": "Sub"}]},
        ])
        self.assertEqual(errors, 1)
        # Sub-channels of a channel which could not be created are skipped
        self.assertEqual(server.tree(), {"Good": {"Sub": {}}})
        self.assertEqual(server.conf["defaultchannel"], "1")

    def test_continues_after_a_failed_update(self):
        server = FakeServer([Channel(1, "Bad", 0)], fail_on="Bad")
        errors = reconcile(server, [{"name": "Bad", "position": 1, "children": [{"name": "Child"}]}, {"name": "B"}])
        self.assertEqual(errors, 1)
        self.assertEqual(server.tree(), {"Bad": {"Child": {}}, "B": {}})

    def test_raises_fatal_errors(self):
        server = FakeServer(fail_on="A", error=ConnectionError)
        with self.assertRaises(ConnectionError):
            reconcile(server, [{"name": "A"}, {"name": "B"}], fatal=ConnectionError)

    def test_leaves_default_channel_unchanged_if_none_is_marked(self):
        server = FakeServer(conf={"defaultchannel": "7"})
        reconcile(server, [{"name": "A"}])
        self.assertEqual(server.conf["defaultchannel"], "7")


class ListChannelsTest(unittest.TestCase):
    def test_lists_channels_with_path(self):
        server = FakeServer([Channel(1, "B", 0, position=2), Channel(2, "Sub", 1, description="d"), Channel(3, "A", 0)],
                            conf={"defaultchannel": "2"})
        self.assertEqual(list_channels(server), [
            {"path": "/A", "id": 3, "position": 0, "description": "", "temporary": False, "default": False},
            {"path": "/B", "id": 1, "position": 2, "description": "", "temporary": False, "default": False},
            {"path": "/B/Sub", "id": 2, "position": 0, "description": "d", "temporary": False, "default": True},
        ])


class ValidateTest(unittest.TestCase):
    def test_accepts_valid_config(self):
        validate([{"name": "A", "description": "", "position": -1, "default": True,
                   "children": [{"name": "A", "position": 2**31 - 1}, {"name": "B", "position": -(2**31)}]}])

    def assertInvalid(self, channels, message):
        with self.assertRaisesRegex(ConfigError, message):
            validate(channels)

    def test_rejects_missing_name(self):
        self.assertInvalid([{"description": "x"}], "non-empty name")
        self.assertInvalid([{"name": " "}], "non-empty name")

    def test_rejects_duplicate_siblings(self):
        self.assertInvalid([{"name": "A", "children": [{"name": "B"}, {"name": "B"}]}], "/A/B: .*unique")

    def test_rejects_multiple_defaults(self):
        self.assertInvalid([{"name": "A", "default": True, "children": [{"name": "B", "default": True}]}],
                           "only one channel")

    def test_rejects_wrong_types(self):
        self.assertInvalid([{"name": "A", "position": "1"}], "position")
        self.assertInvalid([{"name": "A", "position": True}], "position")
        self.assertInvalid([{"name": "A", "position": 2**31}], "position must be between")
        self.assertInvalid([{"name": "A", "position": -(2**31) - 1}], "position must be between")
        self.assertInvalid([{"name": "A", "description": 1}], "description")
        self.assertInvalid([{"name": "A", "default": "yes"}], "default")
        self.assertInvalid([{"name": "A", "children": {}}], "expected a list")
        self.assertInvalid([{"name": "A", "foo": 1}], "unknown keys")

    def test_parse_config(self):
        self.assertEqual(parse_config(json.dumps({"channels": [{"name": "A"}]})), [{"name": "A"}])
        with self.assertRaisesRegex(ConfigError, "invalid JSON"):
            parse_config("{")


class SecretTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()  # pylint: disable=consider-using-with
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)

    def test_writes_the_same_secret_to_all_files(self):
        read, write = self.dir / "read", self.dir / "write"
        secret = init_secret([read, write])
        self.assertEqual(len(secret), 64)
        self.assertEqual(read.read_text(encoding="utf-8"), secret)
        self.assertEqual(write.read_text(encoding="utf-8"), secret)
        # Not writable by the group, no access for others
        self.assertEqual(stat.S_IMODE(os.stat(write).st_mode) & 0o037, 0)

    def test_keeps_an_existing_secret(self):
        read, write = self.dir / "read", self.dir / "write"
        write.write_text("existing\n", encoding="utf-8")
        self.assertEqual(init_secret([read, write]), "existing")
        self.assertEqual(read.read_text(encoding="utf-8"), "existing")
        self.assertEqual(write.read_text(encoding="utf-8"), "existing\n")

    def test_generates_a_new_secret_per_call(self):
        self.assertNotEqual(init_secret([self.dir / "a"]), init_secret([self.dir / "b"]))

    def test_read_secret(self):
        path = self.dir / "secret"
        path.write_text("s3cret\n", encoding="utf-8")
        with mock.patch.object(provision_channels, "ICE_SECRET_FILE", str(path)):
            self.assertEqual(read_secret(), "s3cret")
        with mock.patch.object(provision_channels, "ICE_SECRET_FILE", ""):
            self.assertIsNone(read_secret())
        path.write_text("", encoding="utf-8")
        with mock.patch.object(provision_channels, "ICE_SECRET_FILE", str(path)), self.assertRaises(ValueError):
            read_secret()


if __name__ == "__main__":
    unittest.main()
