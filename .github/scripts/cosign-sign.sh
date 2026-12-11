#!/usr/bin/env bash
# Signs an image or Helm chart in an OCI registry with cosign (keyless), unless it already has a valid signature of
# this workflow. So a re-run signs an artifact which was pushed, but not signed before, e.g. because the Sigstore
# transparency log was unavailable. Signing is retried on errors.
#
# Usage: cosign-sign.sh <registry>/<repository>:<tag>
# Needs: cosign login, podman login (for skopeo), the id-token permission and the GitHub Actions environment.
set -euo pipefail

reference="${1:?Usage: $0 <registry>/<repository>:<tag>}"
repository="${reference%:*}"

# The digest of a manifest (list) is the SHA-256 of its raw content
digest="sha256:$(skopeo inspect --raw "docker://${reference}" | sha256sum | cut -d ' ' -f 1)"
artifact="${repository}@${digest}"
# Certificate identity of the signatures created by this workflow, e.g.
# https://github.com/<owner>/<repo>/.github/workflows/helm-release.yaml@refs/heads/main
identity="${GITHUB_SERVER_URL}/${GITHUB_WORKFLOW_REF}"

if cosign verify --certificate-identity "$identity" \
	--certificate-oidc-issuer https://token.actions.githubusercontent.com "$artifact" > /dev/null 2>&1; then
	echo "${reference} (${digest}) is already signed"
	exit 0
fi
echo "No valid signature of ${identity} found for ${reference} (${digest}), signing it"

for attempt in 1 2 3; do
	if cosign sign --yes "$artifact"; then
		echo "Signed ${reference} (${digest})"
		exit 0
	fi
	if [[ "$attempt" -lt 3 ]]; then
		echo "Attempt ${attempt}: cannot sign ${artifact}, retrying" >&2
		sleep $((attempt * 30))
	fi
done
echo "::error::Cannot sign ${artifact}, re-run the workflow later"
exit 1
