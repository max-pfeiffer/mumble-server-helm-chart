# mumble-server

![Version: 1.1.0](https://img.shields.io/badge/Version-1.1.0-informational?style=flat-square) ![Type: application](https://img.shields.io/badge/Type-application-informational?style=flat-square) ![AppVersion: v1.5.939](https://img.shields.io/badge/AppVersion-v1.5.939-informational?style=flat-square)

Mumble server, a low-latency, high quality voice chat server, running as StatefulSet with SQLite or PostgreSQL database.

**Homepage:** <https://github.com/max-pfeiffer/mumble-server-helm-chart>

## Installation
```shell
helm repo add mumble-server https://max-pfeiffer.github.io/mumble-server-helm-chart
helm install mumble-server mumble-server/mumble-server --values your_values.yaml --namespace yournamespace
```

Documentation: [channels](https://github.com/max-pfeiffer/mumble-server-helm-chart#channels), [PostgreSQL](https://github.com/max-pfeiffer/mumble-server-helm-chart#postgresql),
[TLS certificate renewal](https://github.com/max-pfeiffer/mumble-server-helm-chart#tls-certificate-renewal), [backup](https://github.com/max-pfeiffer/mumble-server-helm-chart#backup) and
[upgrading](https://github.com/max-pfeiffer/mumble-server-helm-chart#upgrading). Read the upgrade notes before upgrading.

## Maintainers

* [Max Pfeiffer](https://github.com/max-pfeiffer)

## Source Code

* <https://github.com/max-pfeiffer/mumble-server-helm-chart>
* <https://github.com/mumble-voip/mumble>
* <https://github.com/mumble-voip/mumble-docker>

## Requirements

Kubernetes: `>=1.27.0-0`

`channels.tree` needs Kubernetes 1.29 or later.

## Values

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| affinity | object | `{}` | Affinity for the pod |
| channels.provisioner.image.pullPolicy | string | `"IfNotPresent"` | Image pull policy |
| channels.provisioner.image.repository | string | `"ghcr.io/max-pfeiffer/mumble-server-channel-provisioner"` | Image of the sidecar container which creates the channels |
| channels.provisioner.image.tag | string | `.Chart.Version` | Image tag |
| channels.provisioner.resources | object | `{"requests":{"cpu":"10m","memory":"32Mi"}}` | Resources for the sidecar container |
| channels.tree | list | `[]` | Channels to create, needs Kubernetes 1.29 or later. Each channel has a `name` (unique among its siblings) and optionally `description` (HTML), `position` (integer), `default: true` (at most one channel, users join it on their first connect) and `children`. Channels are never deleted, see [Channels](https://github.com/max-pfeiffer/mumble-server-helm-chart#channels). |
| config.allowPing | string | `"true"` | Allow pinging the server to show the user count and other information in the server list |
| config.bandwidth | string | `"558000"` | Maximum bandwidth in bits per second per user |
| config.existingSecret | string | `""` | Name of an existing Secret containing `serverPassword`, `superUserPassword` and `registerPassword`. If this is set, the passwords in values.yaml are ignored. The keys `serverPassword` (may be empty) and `superUserPassword` are required, `registerPassword` is optional. |
| config.messageBurst | string | `"5"` | Number of messages a user can send in a burst before being rate limited |
| config.messageLimit | string | `"1"` | Number of messages per second a user can send after the burst |
| config.port | int | `64738` | Port the Mumble server listens on (TCP and UDP) |
| config.registerHostname | string | `""` | Public server registration: hostname clients connect to |
| config.registerLocation | string | `""` | Public server registration: location of the server, two-letter country code |
| config.registerName | string | `""` | Public server registration: name of the server in the public server list. Registration is only configured if this is set. The server password must be empty for public registration. |
| config.registerPassword | string | `""` | Public server registration: password, used to update the registration later |
| config.registerUrl | string | `""` | Public server registration: website URL of the server |
| config.serverPassword | string | `""` | Password required to join the server. Leave empty for a server without password. |
| config.superUserPassword | string | Random password, generated on install and kept on upgrades, see the installation notes. With `helm template` or GitOps tools (e.g. Argo CD), a new one is generated on every render, so set it or `config.existingSecret`. | Password for the SuperUser account |
| config.users | string | `"100"` | Maximum number of concurrent users |
| config.verboseLogging | string | `"false"` | Verbose logging of the Mumble server |
| config.welcomeText | string | `"Hello!"` | Welcome message shown to users when they connect, can contain HTML |
| database.postgresql.database | string | `"mumble"` | Name of the database. It needs to exist with UTF8 encoding, Mumble creates the tables on startup. |
| database.postgresql.existingSecret | string | `""` | Name of an existing Secret with the password of the database user, e.g. the `<cluster>-app` Secret of a CloudNativePG cluster |
| database.postgresql.existingSecretPasswordKey | string | `"password"` | Key of the password in `existingSecret` |
| database.postgresql.host | string | `""` | Hostname of the PostgreSQL server, e.g. `<cluster>-rw` for a CloudNativePG cluster. Required for `postgresql`. |
| database.postgresql.password | string | `""` | Password of the database user, stored in a Secret created by the chart. Ignored if `existingSecret` is set. |
| database.postgresql.port | int | `5432` | Port of the PostgreSQL server |
| database.postgresql.sslMode | string | `""` | SSL mode (`PGSSLMODE`): `disable`, `allow`, `prefer` (default if empty), `require`, `verify-ca` or `verify-full`. The last two need the CA certificate, see the [example](https://github.com/max-pfeiffer/mumble-server-helm-chart#postgresql). |
| database.postgresql.username | string | `"mumble"` | Database user. The user needs to be allowed to create tables, e.g. by owning the database. |
| database.type | string | `"sqlite"` | Database type: `sqlite` or `postgresql` |
| extraEnv | list | `[]` | Additional environment variables for the Mumble server container. Any setting from mumble-server.ini can be configured with an environment variable `MUMBLE_CONFIG_<SETTING>`, see: https://github.com/mumble-voip/mumble-docker#configuration. Variables which the chart already sets from other values (e.g. `MUMBLE_CONFIG_PORT`) are rejected. Note that the Mumble Docker image ignores case and underscores in the setting name, e.g. `MUMBLE_CONFIG_SERVERPASSWORD` is the same setting as `MUMBLE_CONFIG_SERVER_PASSWORD`. |
| extraEnvFrom | list | `[]` | Additional environment variables from ConfigMaps or Secrets for the Mumble server container. Variables set by the chart or in `extraEnv` take precedence over variables from `extraEnvFrom`, so settings which have a dedicated value (e.g. `config.port`) cannot be overridden here. Unlike `extraEnv`, the chart cannot check the keys of these ConfigMaps and Secrets, so make sure they don't contain such settings. With `reloader.enabled`, the pod is restarted when one of these ConfigMaps or Secrets changes. |
| fullnameOverride | string | `""` | Overrides the full name of the resources |
| image.pullPolicy | string | `"IfNotPresent"` | Image pull policy |
| image.repository | string | `"mumblevoip/mumble-server"` | Mumble server image repository, see: https://hub.docker.com/r/mumblevoip/mumble-server |
| image.tag | string | `.Chart.AppVersion` | Image tag |
| imagePullSecrets | list | `[]` | Secrets for pulling images from a private registry, see: https://kubernetes.io/docs/tasks/configure-pod-container/pull-image-private-registry/ |
| initChownData.enabled | bool | `false` | Enable an init container which changes the ownership of the data volume to the user configured in `securityContext`. It runs as root, with only the `CHOWN`, `DAC_OVERRIDE` and `FOWNER` capabilities. Usually not needed, `podSecurityContext.fsGroup` makes the volume writable for most storage drivers. Enable it only if your storage driver does not support fsGroup. Note that it is not compatible with the "restricted" Pod Security Standard. |
| initChownData.image.pullPolicy | string | `"IfNotPresent"` | Init container image pull policy |
| initChownData.image.repository | string | `"alpine"` | Init container image repository |
| initChownData.image.tag | string | `"3.23"` | Init container image tag |
| initChownData.resources | object | `{}` | Resources for the init container |
| livenessProbe | object | `{"failureThreshold":3,"periodSeconds":60,"tcpSocket":{"port":"mumble-tcp"}}` | Liveness probe, restarts the container after 3 failed checks (about 3 minutes) |
| nameOverride | string | `""` | Overrides the chart name |
| nodeSelector | object | `{}` | Node selector for the pod |
| persistence.accessModes | list | `["ReadWriteOnce"]` | Access modes of the PersistentVolumeClaim |
| persistence.annotations | object | `{}` | Annotations for the PersistentVolumeClaim |
| persistence.enabled | bool | `true` | Enable persistent storage. If false, an emptyDir is used and all data is lost when the pod is deleted. |
| persistence.existingClaim | string | `""` | Use an existing PersistentVolumeClaim instead of creating one |
| persistence.retentionPolicy | object | `{}` | What happens to the PersistentVolumeClaim when the StatefulSet is deleted or scaled down, e.g. `{whenDeleted: Retain, whenScaled: Retain}`, see: https://kubernetes.io/docs/concepts/workloads/controllers/statefulset/#persistentvolumeclaim-retention |
| persistence.size | string | `"1Gi"` | Size of the PersistentVolumeClaim |
| persistence.storageClassName | string | `""` | StorageClass of the PersistentVolumeClaim, uses the cluster's default StorageClass if empty |
| podAnnotations | object | `{}` | Annotations for the pod |
| podLabels | object | `{}` | Labels for the pod |
| podSecurityContext | object | `{"fsGroup":10000,"fsGroupChangePolicy":"OnRootMismatch"}` | Security context for the pod |
| readinessProbe | object | `{"failureThreshold":2,"periodSeconds":30,"tcpSocket":{"port":"mumble-tcp"}}` | Readiness probe |
| reloader.enabled | bool | `false` | Add annotations for [Reloader](https://github.com/stakater/Reloader), which then restarts the pod when the TLS Secret, `config.existingSecret` or a ConfigMap/Secret referenced in `extraEnvFrom` changes. Mumble reads the TLS certificate only on startup, so it does not pick up certificates renewed by cert-manager otherwise. Reloader needs to be installed in the cluster. |
| resources | object | `{"requests":{"cpu":"50m","memory":"64Mi"}}` | Resources for the Mumble server container. The requests make sure the pod is not evicted first under node pressure (QoS class Burstable instead of BestEffort). A CPU limit is not set on purpose, CPU throttling causes audio dropouts. Increase the requests for servers with many concurrent users. |
| securityContext | object | `{"allowPrivilegeEscalation":false,"capabilities":{"drop":["ALL"]},"runAsGroup":10000,"runAsNonRoot":true,"runAsUser":10000,"seccompProfile":{"type":"RuntimeDefault"}}` | Security context for the Mumble server container, also used by the containers creating the channels |
| service.externalTrafficPolicy | string | `"Local"` | `Local` preserves the client source IP, which Mumble needs for IP bans and per-IP limits. Only applies to service types `LoadBalancer` and `NodePort`. |
| service.loadBalancerClass | string | `""` | Load balancer class, only applies to service type `LoadBalancer` |
| service.loadBalancerIP | string | `""` | Load balancer IP, only applies to service type `LoadBalancer`. Deprecated in Kubernetes, prefer the annotations of your load balancer implementation if supported. |
| service.loadBalancerSourceRanges | list | `[]` | Source IP ranges allowed to connect, only applies to service type `LoadBalancer` |
| service.metadata.annotations | object | `{}` | Annotations for the Service |
| service.metadata.labels | object | `{}` | Additional labels for the Service |
| service.port | int | `64738` | Service port for TCP and UDP |
| service.type | string | `"LoadBalancer"` | Service type: `LoadBalancer`, `NodePort` or `ClusterIP` |
| startupProbe | object | `{"failureThreshold":30,"periodSeconds":2,"tcpSocket":{"port":"mumble-tcp"}}` | Startup probe, see: https://kubernetes.io/docs/concepts/configuration/liveness-readiness-startup-probes/ |
| tlsCertificate.certManager.create | bool | `false` | Create a TLS certificate and Secret using cert-manager. Without `certManager.create` or `existingSecret.use`, Mumble generates a self-signed certificate, which clients show a warning for. |
| tlsCertificate.certManager.dnsNames | list | `[]` | DNS names of the certificate, at least one is required |
| tlsCertificate.certManager.issuerRef.group | string | `cert-manager.io` | Group of the cert-manager issuer, only needed for external issuers |
| tlsCertificate.certManager.issuerRef.kind | string | `"ClusterIssuer"` | Kind of the cert-manager issuer: `ClusterIssuer` or `Issuer`, or the kind of an external issuer |
| tlsCertificate.certManager.issuerRef.name | string | `""` | Name of the cert-manager issuer |
| tlsCertificate.existingSecret.name | string | `""` | Name of the existing TLS Secret |
| tlsCertificate.existingSecret.use | bool | `false` | Use an existing Secret with TLS certificate data, needs to have `tls.crt` and `tls.key` in data |
| tolerations | list | `[]` | Tolerations for the pod |
| volumeMounts | list | `[]` | Additional volumeMounts for the Mumble server container |
| volumes | list | `[]` | Additional volumes for the pod |

----------------------------------------------
This README is generated from `README.md.gotmpl` by [helm-docs](https://github.com/norwoodj/helm-docs), do not edit it manually.
