#!/usr/bin/env bash
# End-to-end test of the channel provisioner image with a real Mumble server, using podman.
#
# Runs the Mumble server and the channel provisioner in a podman pod. Like in a Kubernetes pod, the containers
# share the network namespace, so the provisioner reaches the Ice interface of Mumble on 127.0.0.1:6502.
# Tests creating channels, a channel rejected by Mumble (nesting limit), applying a changed configuration and a
# restart of the Mumble server.
#
# Usage: e2e-test.sh <provisioner image>
# Environment: MUMBLE_IMAGE (default: the Mumble server image of the chart's appVersion), TIMEOUT (seconds per step)
set -euo pipefail

IMAGE="${1:?Usage: $0 <provisioner image>}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_VERSION="$(sed -n 's/^appVersion: "\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' "${SCRIPT_DIR}/../../charts/mumble-server/Chart.yaml")"
MUMBLE_IMAGE="${MUMBLE_IMAGE:-docker.io/mumblevoip/mumble-server:${APP_VERSION}}"
TIMEOUT="${TIMEOUT:-90}"

POD="mumble-channel-provisioner-e2e-$$"
# Named volume instead of a bind mount of a host directory: with podman machine (macOS) bind mounts are shared via
# virtiofs, which does not replace files and symlinks atomically for the container
CONFIG_VOLUME="${POD}-config"
FAILED=true

log() {
	echo "[e2e] $*"
}

fail() {
	echo "[e2e] FAILED: $*" >&2
	exit 1
}

cleanup() {
	if [[ "$FAILED" == true ]]; then
		log "Logs of the Mumble server:"
		podman logs "${POD}-mumble" 2>&1 | tail -50 || true
		log "Logs of the channel provisioner:"
		podman logs "${POD}-provisioner" 2>&1 || true
	fi
	podman pod rm --force --ignore "$POD" > /dev/null
	podman volume rm --force "$CONFIG_VOLUME" > /dev/null 2>&1 || true
}
trap cleanup EXIT

# Use with a here-string instead of a pipe into "grep -q": grep exits on the first match, podman logs then fails
# with SIGPIPE and the pipeline fails because of pipefail
provisioner_logs() {
	podman logs "${POD}-provisioner" 2>&1
}

# Waits until the provisioner logged a line matching the pattern at least <count> times
wait_for_log() {
	local pattern="$1" count="${2:-1}"
	local deadline=$((SECONDS + TIMEOUT))
	until [[ "$(provisioner_logs | grep -cE -- "$pattern" || true)" -ge "$count" ]]; do
		[[ "$SECONDS" -lt "$deadline" ]] || fail "timeout waiting for log line '${pattern}' (${count}x)"
		sleep 1
	done
}

# Prints the channels on the Mumble server, one JSON object per line
list_channels() {
	podman run --rm --pod "$POD" "$IMAGE" --list
}

assert_channel() {
	local channels="$1" path="$2" expected="$3"
	grep -F "\"path\": \"${path}\"" <<< "$channels" | grep -qF -- "$expected" \
		|| fail "channel ${path}: expected ${expected}, got: $(grep -F "\"path\": \"${path}\"" <<< "$channels")"
}

# Updates the configuration like the kubelet updates a mounted ConfigMap: the file is written to a new directory,
# then the symlink ..data is replaced atomically. channels.json is a symlink to ..data/channels.json.
CONFIG_VERSION=0
write_config() {
	CONFIG_VERSION=$((CONFIG_VERSION + 1))
	# shellcheck disable=SC2016
	podman run --rm --interactive --user 0 --entrypoint sh --volume "${CONFIG_VOLUME}:/config" "$IMAGE" -c '
		set -e
		version="..v$1"
		mkdir "/config/${version}"
		cat > "/config/${version}/channels.json"
		chmod -R a+rX "/config/${version}"
		ln -s "$version" /config/..data_tmp
		# rename(2) replaces the symlink atomically, "mv" would move it into the directory it points to
		python3 -c "import os; os.replace(\"/config/..data_tmp\", \"/config/..data\")"
		[ -L /config/channels.json ] || ln -s ..data/channels.json /config/channels.json
	' sh "$CONFIG_VERSION"
}

podman volume create "$CONFIG_VOLUME" > /dev/null
# "Too deep" exceeds the nesting limit of the Mumble server (2), the other channels are still created
write_config <<'EOF'
{"channels": [
  {"name": "Lobby", "description": "<b>Welcome</b> to \"e2e\"", "position": 0, "default": true},
  {"name": "Gaming", "position": 10, "children": [
    {"name": "Team A", "children": [{"name": "Too deep", "children": [{"name": "Skipped"}]}]},
    {"name": "Team B"}
  ]},
  {"name": "Music", "position": 20}
]}
EOF

log "Provisioner image: ${IMAGE}"
log "Mumble image: ${MUMBLE_IMAGE}"
podman pod create --name "$POD" > /dev/null

# Started first like the native sidecar in Kubernetes, so it has to wait for the Mumble server
log "Starting the channel provisioner"
podman run --detach --pod "$POD" --name "${POD}-provisioner" \
	--volume "${CONFIG_VOLUME}:/config:ro" \
	--env CHECK_INTERVAL=2 \
	"$IMAGE" > /dev/null

log "Starting the Mumble server"
podman run --detach --pod "$POD" --name "${POD}-mumble" \
	--env MUMBLE_CONFIG_ICE='"tcp -h 127.0.0.1 -p 6502"' \
	--env MUMBLE_SUPERUSER_PASSWORD=e2e \
	--env MUMBLE_CONFIG_CHANNELNESTINGLIMIT=2 \
	"$MUMBLE_IMAGE" > /dev/null

log "Test: channels are created, a channel rejected by Mumble does not stop the others"
wait_for_log "Channel configuration applied"
channels="$(list_channels)"
echo "$channels"
assert_channel "$channels" "/Lobby" '"default": true'
assert_channel "$channels" "/Lobby" '"description": "<b>Welcome</b> to \"e2e\""'
assert_channel "$channels" "/Gaming" '"position": 10'
assert_channel "$channels" "/Gaming/Team A" '"default": false'
assert_channel "$channels" "/Gaming/Team B" '"default": false'
assert_channel "$channels" "/Music" '"position": 20'
[[ "$(wc -l <<< "$channels")" -eq 5 ]] || fail "expected 5 channels"
grep -q "ERROR Cannot create channel /Gaming/Team A/Too deep, skipping it and its sub-channels: NestingLimitException" \
	<<< "$(provisioner_logs)" \
	|| fail "expected an error for the channel exceeding the nesting limit"
grep -q "ERROR Channel configuration applied with 1 errors" <<< "$(provisioner_logs)" || fail "expected 1 error"

log "Test: a changed configuration is applied, existing channels are kept"
write_config <<'EOF'
{"channels": [
  {"name": "Lobby", "description": "Changed", "position": 0},
  {"name": "Gaming", "position": 10, "children": [{"name": "Team A"}, {"name": "Team C"}]},
  {"name": "AFK", "position": 100}
]}
EOF
wait_for_log "Channel configuration applied" 2
channels="$(list_channels)"
echo "$channels"
assert_channel "$channels" "/Lobby" '"description": "Changed"'
# The default channel stays set if no channel is marked as default anymore
assert_channel "$channels" "/Lobby" '"default": true'
assert_channel "$channels" "/Gaming/Team B" '"path"'
assert_channel "$channels" "/Gaming/Team C" '"path"'
assert_channel "$channels" "/AFK" '"position": 100'
[[ "$(wc -l <<< "$channels")" -eq 7 ]] || fail "expected 7 channels"

log "Test: the configuration is applied again after a restart of the Mumble server, without changes"
created_before="$(provisioner_logs | grep -c "Created channel")"
podman restart "${POD}-mumble" > /dev/null
wait_for_log "Channel configuration applied" 3
[[ "$(provisioner_logs | grep -c "Created channel")" -eq "$created_before" ]] \
	|| fail "channels were created again after the restart"
[[ "$(list_channels | wc -l)" -eq 7 ]] || fail "expected 7 channels after the restart"

# Only the expected errors of the first configuration, the provisioner never exited
unexpected_errors="$(grep ERROR <<< "$(provisioner_logs)" | grep -vE "Too deep|applied with 1 errors" || true)"
[[ -z "$unexpected_errors" ]] || fail "the provisioner logged unexpected errors: ${unexpected_errors}"
[[ "$(podman inspect --format '{{.RestartCount}} {{.State.Running}}' "${POD}-provisioner")" == "0 true" ]] \
	|| fail "the provisioner exited"

FAILED=false
log "All tests passed"
