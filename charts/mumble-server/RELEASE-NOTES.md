No breaking changes and no manual steps when upgrading from 0.3.0.

## Added
* PostgreSQL as an alternative to SQLite (`database.type: postgresql`), e.g. with a [CloudNativePG](https://cloudnative-pg.io/) cluster. SQLite stays the default. See the [README](https://github.com/max-pfeiffer/mumble-server-helm-chart#postgresql) for setup, SSL and limitations.
* `startupProbe`, `readinessProbe` and `livenessProbe` are configurable.

## Changed
* Mumble server v1.5.939 (was v1.5.857).
* The readiness and liveness probes check every 30 and 60 seconds (was every 10 seconds). Mumble logs each probe connection, which flooded the log. A new startup probe keeps the pod startup fast.
