# Build and test the channel provisioner image (images/channel-provisioner) with podman.
# The release workflow publishes it as ghcr.io/max-pfeiffer/mumble-server-channel-provisioner:<chart version>.
#
#   make image-build             Build the image for the local platform
#   make image-test              Run the unit tests inside the image
#   make image-e2e               Run the end-to-end test with a real Mumble server in a podman pod
#   make image-scan              Scan the image for fixable HIGH and CRITICAL vulnerabilities with Trivy
#   make image-scan-remote       Same for $(IMAGE):$(TAG) in the registry, e.g. TAG=1.1.0 for a published image
#   make image-build-multiarch   Build a manifest list for all published platforms (needs qemu-user-static)
#   make image-update-base       Pin the base image in the Containerfile to the current digest of its tag
#   make test                    image-test, image-e2e and image-scan
#
# Variables: IMAGE, TAG (default: dev), PLATFORMS
#
# Bind mounts use the "z" option, which relabels them for SELinux (e.g. Fedora, RHEL) and is ignored elsewhere.

IMAGE ?= ghcr.io/max-pfeiffer/mumble-server-channel-provisioner
TAG ?= dev
PLATFORMS ?= linux/amd64,linux/arm64
CONTEXT := images/channel-provisioner
BUILD_DIR := $(CURDIR)/.build
TRIVY_IMAGE := ghcr.io/aquasecurity/trivy:0.77.0
SKOPEO_IMAGE := quay.io/skopeo/stable:v1.25.1
# Base image of the Containerfile without digest
BASE_IMAGE := docker.io/library/debian:trixie-slim

TRIVY_ARGS := --cache-dir /cache --no-progress --severity HIGH,CRITICAL --ignore-unfixed --exit-code 1

.PHONY: test image-build image-test image-e2e image-scan image-scan-remote image-build-multiarch image-update-base

test: image-test image-e2e image-scan

image-build:
	podman build --tag $(IMAGE):$(TAG) --file $(CONTEXT)/Containerfile $(CONTEXT)

# The tests are not part of the image, they are mounted to run them with the Python and Ice version of the image
image-test: image-build
	podman run --rm --volume $(CURDIR)/$(CONTEXT):/src:ro,z --workdir /src --entrypoint python3 \
		$(IMAGE):$(TAG) -m unittest discover -v -s /src

image-e2e: image-build
	$(CONTEXT)/e2e-test.sh $(IMAGE):$(TAG)

# Fails on HIGH and CRITICAL vulnerabilities which have a fix, i.e. the base image or the Debian packages need an
# update. The vulnerability database is cached in a podman volume.
image-scan: image-build
	mkdir -p $(BUILD_DIR)
	podman save --format docker-archive --output $(BUILD_DIR)/channel-provisioner.tar $(IMAGE):$(TAG)
	podman run --rm --volume $(BUILD_DIR)/channel-provisioner.tar:/image.tar:ro,z \
		--volume mumble-server-helm-chart-trivy-cache:/cache $(TRIVY_IMAGE) \
		image $(TRIVY_ARGS) --input /image.tar
	rm -f $(BUILD_DIR)/channel-provisioner.tar

# Registry credentials are passed by name from the environment variables TRIVY_USERNAME and TRIVY_PASSWORD, if set
image-scan-remote:
	podman run --rm --env TRIVY_USERNAME --env TRIVY_PASSWORD \
		--volume mumble-server-helm-chart-trivy-cache:/cache $(TRIVY_IMAGE) \
		image $(TRIVY_ARGS) $(IMAGE):$(TAG)

# Builds a manifest list $(IMAGE):$(TAG) with one image per platform. Push it with:
#   podman manifest push --all $(IMAGE):$(TAG) docker://$(IMAGE):$(TAG)
image-build-multiarch:
	podman manifest rm $(IMAGE):$(TAG) 2> /dev/null || true
	podman build --platform $(PLATFORMS) --manifest $(IMAGE):$(TAG) --file $(CONTEXT)/Containerfile $(CONTEXT)

# The digest of the manifest list (all platforms) is the SHA-256 of its raw content
image-update-base:
	digest="$$(podman run --rm --entrypoint sh $(SKOPEO_IMAGE) -c 'skopeo inspect --raw docker://$(BASE_IMAGE) | sha256sum' \
		| cut -d ' ' -f 1)" && \
	[ "$${#digest}" -eq 64 ] && \
	sed -i.bak "s|^FROM $(BASE_IMAGE)@sha256:[0-9a-f]*$$|FROM $(BASE_IMAGE)@sha256:$${digest}|" $(CONTEXT)/Containerfile && \
	rm $(CONTEXT)/Containerfile.bak && \
	grep "^FROM" $(CONTEXT)/Containerfile
