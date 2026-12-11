No manual steps when upgrading from 1.0.0.

## Added
* Channels can be configured in `channels.tree`: name, sub-channels, description, position and the default channel. A sidecar container creates them through the Ice interface of the Mumble server, which listens on localhost inside the pod and is protected by a random secret generated for each pod. Channels are only created, never deleted, and changes are applied without restarting the pod. Errors of the sidecar don't affect a running Mumble server. Needs Kubernetes 1.29 or newer, see the [README](https://github.com/max-pfeiffer/mumble-server-helm-chart#channels).
* Image of the sidecar container: `ghcr.io/max-pfeiffer/mumble-server-channel-provisioner`, published with the chart version as tag. `python3 /app/provision_channels.py --list` in the sidecar lists the channels on the server.

## Changed
* The Ice interface of the Mumble server is disabled unless channels are configured. The Mumble Docker image enabled it on `127.0.0.1` without a secret, so it was reachable with `kubectl port-forward`. To use it yourself, set `MUMBLE_CONFIG_ICE` in `extraEnv`, see the [README](https://github.com/max-pfeiffer/mumble-server-helm-chart#to-110).
