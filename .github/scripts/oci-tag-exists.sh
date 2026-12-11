#!/usr/bin/env bash
# Checks if a tag exists in an OCI registry (image or Helm chart), with skopeo and the podman login.
#
# Usage: oci-tag-exists.sh <registry>/<repository>:<tag>
# Exit status: 0 if the tag exists, 1 if it does not exist, 2 if it cannot be checked.
#
# "manifest unknown" or "name unknown" means that the tag does not exist; GHCR answers this with a token for a
# package which does not exist yet. Without login, GHCR answers "403 Forbidden" instead. A token which cannot read
# an existing package cannot push to it either, so treating 403 as "does not exist" never overwrites a tag. Any other error (registry unavailable, failed login) is retried and then reported as 2,
# so the caller never overwrites a published tag because of a temporary error.
set -uo pipefail

reference="${1:?Usage: $0 <registry>/<repository>:<tag>}"

for attempt in 1 2 3; do
	if output="$(skopeo inspect --raw "docker://${reference}" 2>&1 > /dev/null)"; then
		echo "${reference} exists"
		exit 0
	fi
	if grep -qiE "manifest unknown|name unknown|403 Forbidden" <<< "$output"; then
		echo "${reference} does not exist"
		exit 1
	fi
	echo "Attempt ${attempt}: cannot check ${reference}: ${output}" >&2
	[[ "$attempt" -lt 3 ]] && sleep $((attempt * 10))
done
echo "::error::Cannot check if ${reference} exists"
exit 2
