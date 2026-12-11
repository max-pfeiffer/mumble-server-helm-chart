[![Lint and Test Helm Chart](https://github.com/max-pfeiffer/mumble-server-helm-chart/actions/workflows/helm-lint.yaml/badge.svg)](https://github.com/max-pfeiffer/mumble-server-helm-chart/actions/workflows/helm-lint.yaml)
[![Release Helm Charts](https://github.com/max-pfeiffer/mumble-server-helm-chart/actions/workflows/helm-release.yaml/badge.svg)](https://github.com/max-pfeiffer/mumble-server-helm-chart/actions/workflows/helm-release.yaml)

# Mumble Server Helm Chart
Helm chart for [Mumble server](https://www.mumble.info/). Mumble runs as a StatefulSet with one replica, as it
does not scale horizontally, with SQLite (default) or PostgreSQL as database.

Requirements: Kubernetes 1.27 or later (1.29 or later with `channels.tree`), Helm 3.8 or later (OCI charts).

## Installation
The chart is published as OCI artifact on GHCR:
```shell
$ helm install mumble-server oci://ghcr.io/max-pfeiffer/charts/mumble-server --version <version> \
    --values your_values.yaml --namespace yournamespace
```
With Argo CD, use `repoURL: ghcr.io/max-pfeiffer/charts` (without `oci://`) and `chart: mumble-server`.

From version 1.2.0, the chart and the channel provisioner image are signed with [cosign](https://docs.sigstore.dev/),
e.g.:
```shell
$ cosign verify ghcr.io/max-pfeiffer/charts/mumble-server:<version> \
    --certificate-identity https://github.com/max-pfeiffer/mumble-server-helm-chart/.github/workflows/helm-release.yaml@refs/heads/main \
    --certificate-oidc-issuer https://token.actions.githubusercontent.com
```
Clients connect through the Service `<fullname>-0` on port 64738, TCP and UDP (voice). It is a `LoadBalancer`
by default, with `externalTrafficPolicy: Local` to keep client IPs for IP bans; set `service.type` and
`service.externalTrafficPolicy` to change this. The installation notes (`helm get notes <release-name>`) show the
server address and how to get the SuperUser password, which is generated if `config.superUserPassword` is empty.

`helm uninstall` keeps the data volume (see `persistence.retentionPolicy`).

## Configuration
See the [chart README](charts/mumble-server/README.md) for all options. Any setting from
[mumble-server.ini](https://github.com/mumble-voip/mumble/blob/master/auxiliary_files/mumble-server.ini)
which has no dedicated value can be set with `extraEnv`, using the environment variable
`MUMBLE_CONFIG_<SETTING>`. Settings which the chart sets itself are rejected with an error naming the variable.
```yaml
extraEnv:
  - name: MUMBLE_CONFIG_TIMEOUT
    value: "30"
```

## Backup
Users, channels, ACLs and the server certificate are stored in the database: the SQLite file
`/data/mumble-server.sqlite` on the data volume (e.g. back it up with volume snapshots), or the PostgreSQL database.

## Channels
Mumble stores channels in its database, they cannot be set in `mumble-server.ini`. Usually they are created in
the Mumble client: connect as user `SuperUser` with the SuperUser password (see the installation notes), right-click
a channel and select "Add".

Alternatively, the chart creates channels listed in `channels.tree`:
```yaml
channels:
  tree:
    - name: Lobby
      description: "Welcome! Please be nice."
      position: 0
      default: true # users join this channel when connecting for the first time
    - name: Gaming
      position: 10
      children:
        - name: Team A
        - name: Team B
    - name: AFK
      position: 100
```
A [native sidecar container](https://kubernetes.io/docs/concepts/workloads/pods/sidecar-containers/)
(`channel-provisioner`) creates them through the
[Ice interface](https://www.mumble.info/documentation/mumble-server/scripting/ice/) of the Mumble server, which is
only enabled on localhost inside the pod and protected by a random secret generated for each pod. The sidecar:
* Creates missing channels, matched by name and parent channel. It never deletes channels: channels created in the
  client are kept, and channels removed from `channels.tree` stay on the server until you delete them in the client.
* Sets `description` and `position` only if they are set in `channels.tree`, otherwise changes made in the client
  are kept.
* Makes the channel with `default: true` the `defaultchannel` of the server. Don't also set
  `MUMBLE_CONFIG_DEFAULTCHANNEL` in `extraEnv`.
* Applies changes of `channels.tree` without restarting the pod, up to about two minutes after `helm upgrade`
  (until Kubernetes updates the mounted ConfigMap).
* Logs and skips channels which Mumble rejects (e.g. because of `channelnestinglimit`) and applies the others.

Logs: `kubectl logs <pod> -c channel-provisioner`. Channels on the server:
`kubectl exec <pod> -c channel-provisioner -- python3 /app/provision_channels.py --list`.

Clients can connect while the channels are created, and errors of the sidecar don't affect the Mumble server. But
the Mumble server does not start if the image `ghcr.io/max-pfeiffer/mumble-server-channel-provisioner` cannot be
pulled; mirror it to your own registry (`channels.provisioner.image.repository`) if that is a concern.

ACLs and groups are not configured by the chart, set them in the client.

## PostgreSQL
SQLite is the default database and is recommended by the Mumble project. Alternatively, Mumble can use an
existing PostgreSQL database, the chart does not deploy PostgreSQL itself. The database must exist with UTF8
encoding, and the user must be allowed to create tables (e.g. own the database). Mumble creates the tables on
startup. Running more than one Mumble server on the same database is not supported.

Example with a [CloudNativePG](https://cloudnative-pg.io/) cluster, which creates the database, the user and the
Secret `mumble-db-app` with its password:
```yaml
apiVersion: postgresql.cnpg.io/v1
kind: Cluster
metadata:
  name: mumble-db
spec:
  instances: 1
  storage:
    size: 1Gi
  bootstrap:
    initdb:
      database: mumble
      owner: mumble
```
```yaml
database:
  type: postgresql
  postgresql:
    host: mumble-db-rw
    existingSecret: mumble-db-app
    sslMode: require
# All data is stored in PostgreSQL, the data volume only holds the configuration generated on startup
persistence:
  enabled: false
```
Mumble does not reconnect to the database. When the database connection drops (restart, upgrade or failover of
PostgreSQL), Mumble exits and Kubernetes restarts it, so all clients are disconnected and need to reconnect.
No data is lost. If PostgreSQL is unavailable for longer, Kubernetes increases the delay between restarts up
to 5 minutes, so Mumble may come back a few minutes after the database. Running PostgreSQL with several
instances (e.g. `instances: 3` with CloudNativePG) keeps the interruption short. Note that a CloudNativePG
instance first waits up to 3 minutes (`smartShutdownTimeout`) for Mumble to disconnect when it is shut down.

To also verify the certificate of the PostgreSQL server (`sslMode: verify-full`), mount the CA certificate,
CloudNativePG stores it in the Secret `<cluster>-ca`:
```yaml
database:
  type: postgresql
  postgresql:
    host: mumble-db-rw
    existingSecret: mumble-db-app
    sslMode: verify-full
volumes:
  - name: postgresql-ca
    secret:
      secretName: mumble-db-ca
      items:
        - key: ca.crt
          path: ca.crt
volumeMounts:
  - name: postgresql-ca
    mountPath: /mumble/postgresql-ca
    readOnly: true
extraEnv:
  - name: PGSSLROOTCERT
    value: /mumble/postgresql-ca/ca.crt
```

Switching an existing installation from SQLite to PostgreSQL does not migrate the data, Mumble 1.5 has no tool
for this. Mumble starts with an empty database: users, channels and ACLs are gone, and a new server certificate
is generated, so clients show a certificate warning. The SQLite database stays on the data volume. Changing
`persistence.enabled` at the same time requires deleting the StatefulSet with
`kubectl delete statefulset --cascade=orphan <name>` before upgrading, as Kubernetes does not allow changing
the volume configuration of an existing StatefulSet.

## TLS Certificate Renewal
Mumble server reads the TLS certificate only on startup, so it does not pick up a certificate renewed by
cert-manager. If [Reloader](https://github.com/stakater/Reloader) is installed in your cluster, set
`reloader.enabled: true` and the pod is restarted when the TLS Secret changes (as well as `config.existingSecret`
and ConfigMaps/Secrets referenced in `extraEnvFrom`).
Otherwise, restart the pod after each renewal yourself.

## Upgrading
Upgrade with your values file, like the installation:
```shell
$ helm upgrade mumble-server oci://ghcr.io/max-pfeiffer/charts/mumble-server --version <version> \
    --values your_values.yaml --namespace yournamespace
```
Avoid `--reuse-values`: it reuses the values of the installed release without the defaults of new settings in the
new chart version. Use `--reset-then-reuse-values` instead if you don't have a values file.

If the pod doesn't become ready after an upgrade, roll back with `helm rollback`. If the pod is still not running
afterwards (e.g. because an image cannot be pulled or an init container fails), delete it with
`kubectl delete pod --namespace yournamespace <release name>-mumble-server-0`. Kubernetes does not replace a pod of
a StatefulSet which never became ready, even after a rollback (see
[forced rollback](https://kubernetes.io/docs/concepts/workloads/controllers/statefulset/#forced-rollback)).

### To 1.2.0
The chart is now only published as OCI artifact (see [Installation](#installation)), the Helm repository
`https://max-pfeiffer.github.io/mumble-server-helm-chart` was removed. Remove it with `helm repo remove mumble-server`
(otherwise `helm repo update` fails) and upgrade the existing release from the OCI chart. Older chart versions are
still available as assets of their [GitHub releases](https://github.com/max-pfeiffer/mumble-server-helm-chart/releases).
No other changes.

### To 1.1.0
No manual steps when upgrading from 1.0.0. The Ice interface of the Mumble server is now disabled unless
`channels.tree` is set: the Mumble Docker image enabled it on localhost without a secret, reachable with
`kubectl port-forward`. To use Ice yourself (only possible without `channels.tree`), set `MUMBLE_CONFIG_ICE`,
`MUMBLE_CONFIG_ICESECRETREAD` and `MUMBLE_CONFIG_ICESECRETWRITE` in `extraEnv`; without the read secret, anyone
reaching Ice can read users, IP addresses and the configuration.

### To 1.0.0
No breaking changes and no manual steps when upgrading from 0.3.0. When upgrading from an older version, read
the notes for 0.3.0 below first.

### To 0.3.0
This release contains breaking changes:

* **`config.serverPassword` now defaults to empty.** The previous default was `supersecret`. If you relied on
  that default, your server becomes joinable without a password after upgrading. Set `config.serverPassword`
  (or use `config.existingSecret`) to keep it protected.
* **`config.superUserPassword` now defaults to empty, and a random password is generated.** The previous
  default was `extremelysecret`. The generated password is stored in the release Secret and kept on upgrades.
  The install notes (`helm get notes <release-name>`) show how to retrieve it. With the installation example
  above, this is:
  ```shell
  $ kubectl get secret --namespace yournamespace mumble-server -o jsonpath="{.data.superUserPassword}" | base64 -d
  ```
  If you deploy with `helm template` or a GitOps tool like Argo CD, Helm cannot read the existing Secret and
  generates a new password on every render. In that case set `config.superUserPassword` or
  `config.existingSecret` explicitly.
* **The init container which changes ownership of the data volume is now disabled by default.** The volume is
  made writable via `podSecurityContext.fsGroup` instead. Existing volumes already have the correct ownership.
  For new installations on storage that does not support `fsGroup` (e.g. `hostPath` volumes, which the k3s
  `local-path` provisioner creates by default, or some NFS/CSI drivers), set `initChownData.enabled: true`.
* **`service.externalTrafficPolicy` now defaults to `Local`** for service types `LoadBalancer` and `NodePort`.
  This preserves client source IPs, which Mumble needs for IP bans. Traffic is then only accepted on the node
  running the pod; set it to `Cluster` if your load balancer setup does not support this.
* **`config.volumeStorageSize` moved to `persistence.size`.** The new `persistence` block also supports
  `storageClassName`, `accessModes`, `annotations`, `existingClaim` and `retentionPolicy`. Kubernetes does not
  allow changing these on an existing StatefulSet, see the comment in `values.yaml`.
* **Enabling both `tlsCertificate.existingSecret.use` and `tlsCertificate.certManager.create` now fails** instead
  of silently using the existing Secret.
* **The public server registration settings (`config.register*`) are only applied if `config.registerName` is
  set.**
* **The Service `<fullname>` (not the `<fullname>-0` Service exposing the server) is now headless**, as
  required for the `serviceName` of a StatefulSet. Kubernetes does not allow changing `clusterIP` of an
  existing Service, so delete it before upgrading. This does not affect clients, they connect through the
  `<fullname>-0` Service.
  `<fullname>` is the release name if it contains `mumble-server` (e.g. `mumble-server` with the installation
  example above), otherwise `<release-name>-mumble-server`. You can list the Services of a release with
  `kubectl get service --namespace yournamespace -l app.kubernetes.io/instance=<release-name>`.
  ```shell
  $ kubectl delete service --namespace yournamespace <fullname>
  ```
  With Argo CD, you can instead sync the Service once with the `Replace=true` sync option.
* **Values are validated with a JSON schema (`values.schema.json`).** Unknown keys (e.g. typos or renamed
  values like `config.volumeStorageSize`) and invalid values now fail the installation. `config.port` must be
  an integer (`port: 64738`, not `port: "64738"`).
* **`tlsCertificate.certManager.issuerRef.kind` defaults to `ClusterIssuer`** and
  `tlsCertificate.certManager.dnsNames` is required when using cert-manager.
* **The Mumble server container requests `cpu: 50m` and `memory: 64Mi` by default.** Set `resources` to
  override.
* **Requires Kubernetes 1.27 or newer.**

## Development
Set up once:
```shell
$ brew install helm-docs
$ helm plugin install https://github.com/helm-unittest/helm-unittest   # Helm 4: add --verify=false
```
Before opening a pull request:
```shell
$ helm-docs --chart-search-root charts    # regenerates charts/mumble-server/README.md, commit the result
$ helm unittest charts/mumble-server
$ helm lint --strict charts/mumble-server
```
CI additionally runs [chart-testing](https://github.com/helm/chart-testing) and installs the chart on a kind
cluster with each values file in `charts/mumble-server/ci/`. The tool versions used in CI are set in
`.github/workflows/helm-lint.yaml`.

### Releases
Releases are created by [release-please](https://github.com/googleapis/release-please). Pull requests are squash
merged, and their title must follow [Conventional Commits](https://www.conventionalcommits.org/) (checked by CI):
`feat: ...` releases a minor version, `feat!: ...` a major version, `fix:`, `perf:`, `deps:`, `revert:`, `docs:` and
`build:` (e.g. the image build) a patch version. `ci:`, `chore:`, `test:`, `refactor:` and `style:` don't release. Don't change the
version in `Chart.yaml`: release-please keeps a release pull request with the next version and `CHANGELOG.md`
up to date. Merging it creates the tag `mumble-server-<version>` and the GitHub release, then the workflow
`helm-release.yaml` publishes the channel provisioner image and the chart with this version as tag on GHCR and signs
both with cosign. Published tags are never overwritten. If publishing failed, run the workflow again for the
release (1.2.0 or later), it publishes and signs what is missing:
```shell
$ gh workflow run helm-release.yaml --ref main -f version=<version>
```

The workflow authenticates release-please as a GitHub App (secrets `RELEASE_BOT_CLIENT_ID` and
`RELEASE_BOT_PRIVATE_KEY`, permissions: contents and pull requests, read and write), so CI runs on its pull requests.

### Channel Provisioner Image
The image of the channel provisioner sidecar is built with [podman](https://podman.io/) from
`images/channel-provisioner/Containerfile`:
```shell
$ make image-build             # builds ghcr.io/max-pfeiffer/mumble-server-channel-provisioner:dev
$ make image-test              # runs the unit tests inside the image
$ make image-e2e               # runs the image with a real Mumble server in a podman pod
$ make image-scan              # fails on fixable HIGH or CRITICAL vulnerabilities (Trivy)
$ make image-build-multiarch   # builds the published platforms (linux/amd64, linux/arm64) as manifest list
$ make image-update-base       # pins the base image in the Containerfile to the current digest of its tag
```
The image is released together with the chart, with the chart version as tag. CI runs the image targets above
and installs the chart with the image on kind.

When updating `appVersion`, copy `MumbleServer.ice` from the same Mumble version, e.g.
[v1.5.939](https://github.com/mumble-voip/mumble/blob/v1.5.939/src/murmur/MumbleServer.ice).

Published images are not rebuilt. The workflow `image-scan.yaml` scans the image of the current chart version
weekly; when it or `image-scan` fails, run `make image-update-base` and merge it as `fix: ...` to release it.

To try a locally built image in a cluster, push it to a registry the cluster can pull from and set
`channels.provisioner.image.repository` and `channels.provisioner.image.tag`.

## Additional Information Sources
* [Mumble Docker Image](https://github.com/mumble-voip/mumble-docker)
* [mumble-server.ini](https://github.com/mumble-voip/mumble/blob/master/auxiliary_files/mumble-server.ini)