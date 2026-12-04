[![Lint and Test Helm Chart](https://github.com/max-pfeiffer/mumble-server-helm-chart/actions/workflows/helm-lint.yaml/badge.svg)](https://github.com/max-pfeiffer/mumble-server-helm-chart/actions/workflows/helm-lint.yaml)
[![Release Helm Charts](https://github.com/max-pfeiffer/mumble-server-helm-chart/actions/workflows/helm-release.yaml/badge.svg)](https://github.com/max-pfeiffer/mumble-server-helm-chart/actions/workflows/helm-release.yaml)

# Mumble Server Helm Chart
Helm chart for [Mumble server](https://www.mumble.info/).

This Helm chart runs [Mumble server](https://www.mumble.info/) as Statefulset with SQLite database.
As this application does not seem to scale horizontally.  

## Installation
The installation is done as follows:
```shell
$ helm repo add mumble-server https://max-pfeiffer.github.io/mumble-server-helm-chart
$ helm install mumble-server mumble-server/mumble-server --values your_values.yaml --namespace yournamespace 
```

## Configuration
See the [chart README](charts/mumble-server/README.md) for all options. Any setting from
[mumble-server.ini](https://github.com/mumble-voip/mumble/blob/master/auxiliary_files/mumble-server.ini)
which has no dedicated value can be set with `extraEnv`, using the environment variable
`MUMBLE_CONFIG_<SETTING>`:
```yaml
extraEnv:
  - name: MUMBLE_CONFIG_TIMEOUT
    value: "30"
```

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
$ helm plugin install https://github.com/helm-unittest/helm-unittest --verify=false   # Helm 3: omit --verify=false
```
Before opening a pull request:
```shell
$ helm-docs --chart-search-root charts    # regenerates charts/mumble-server/README.md, commit the result
$ helm unittest charts/mumble-server
$ helm lint --strict charts/mumble-server
```
When increasing the chart version in `Chart.yaml`, update `charts/mumble-server/RELEASE-NOTES.md` as well.
CI additionally runs [chart-testing](https://github.com/helm/chart-testing) and installs the chart on a kind
cluster with each values file in `charts/mumble-server/ci/`. The tool versions used in CI are set in
`.github/workflows/helm-lint.yaml`.

## Additional Information Sources
* [Mumble Docker Image](https://github.com/mumble-voip/mumble-docker)
* [mumble-server.ini](https://github.com/mumble-voip/mumble/blob/master/auxiliary_files/mumble-server.ini)