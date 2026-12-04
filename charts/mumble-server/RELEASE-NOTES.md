## ⚠️ Breaking changes
This release contains breaking changes, read the [upgrade notes](https://github.com/max-pfeiffer/mumble-server-helm-chart#to-030) before upgrading.

* **Manual step required:** the Service `<fullname>` is now headless. Delete it before upgrading, clients are not affected.
* `config.serverPassword` defaults to empty (was `supersecret`), set it explicitly to keep your server protected.
* `config.superUserPassword` defaults to empty (was `extremelysecret`), a random password is generated and kept on upgrades.
* `config.volumeStorageSize` moved to `persistence.size`.
* `config.port` must be an integer.
* Values are validated with a JSON schema, unknown keys and invalid values fail the installation.
* The init container changing the ownership of the data volume is disabled by default (`initChownData.enabled`).
* `service.externalTrafficPolicy` defaults to `Local` to preserve client IPs.
* `tlsCertificate.certManager.issuerRef.kind` defaults to `ClusterIssuer`, `tlsCertificate.certManager.dnsNames` is required.
* Public server registration settings are only applied if `config.registerName` is set.
* The Mumble server container requests `cpu: 50m` and `memory: 64Mi` by default.
* Requires Kubernetes 1.27 or newer.

## Added
* `extraEnv` and `extraEnvFrom` to configure any `mumble-server.ini` setting. Variables already set by the chart and duplicates in `extraEnv` are rejected.
* `persistence` block: `enabled`, `existingClaim`, `storageClassName`, `accessModes`, `annotations`, `retentionPolicy`.
* `reloader.enabled` to restart the pod via [Reloader](https://github.com/stakater/Reloader) when the TLS certificate is renewed, or when `config.existingSecret` or a ConfigMap/Secret referenced in `extraEnvFrom` changes.
* `service.loadBalancerClass`, `service.loadBalancerIP`, `service.loadBalancerSourceRanges`.
* `tlsCertificate.certManager.issuerRef.group` for external issuers.
* `volumes` and `volumeMounts` are now applied.
* `podSecurityContext.fsGroupChangePolicy: OnRootMismatch` for faster pod startup with large volumes.
* `startupProbe`, `readinessProbe` and `livenessProbe` are configurable.

## Changed
* The readiness and liveness probes check every 30 and 60 seconds (was every 10 seconds). Mumble logs each probe connection, which flooded the log. A new startup probe keeps the pod startup fast.
* Chart metadata: icon, home, sources, keywords, maintainers.

## Fixed
* Values containing quotes or special characters (e.g. HTML in `config.welcomeText`) no longer break rendering.
* The pod is restarted when passwords in values change (with `config.existingSecret`: via `reloader.enabled`).
* Enabling both TLS options now fails instead of silently ignoring one of them.
* The key `registerPassword` is now optional in `config.existingSecret`.
* Installation notes now show the correct Service, a `mumble://` URL and how to get the SuperUser password. For service type `NodePort`, they use the IP of the node running the pod.

## Security
* No default passwords anymore.
* The ServiceAccount token is not mounted into the pod.
* The optional init container drops all capabilities except `CHOWN`, `DAC_OVERRIDE` and `FOWNER`.
