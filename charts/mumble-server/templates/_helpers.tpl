{{/*
Expand the name of the chart.
*/}}
{{- define "mumble-server.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Create a default fully qualified app name.
We truncate at 63 chars because some Kubernetes name fields are limited to this (by the DNS naming spec).
If release name contains chart name it will be used as a full name.
*/}}
{{- define "mumble-server.fullname" -}}
{{- if .Values.fullnameOverride }}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- $name := default .Chart.Name .Values.nameOverride }}
{{- if contains $name .Release.Name }}
{{- .Release.Name | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" }}
{{- end }}
{{- end }}
{{- end }}

{{/*
Create chart name and version as used by the chart label.
*/}}
{{- define "mumble-server.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Common labels
*/}}
{{- define "mumble-server.labels" -}}
helm.sh/chart: {{ include "mumble-server.chart" . }}
{{ include "mumble-server.selectorLabels" . }}
{{- if .Chart.AppVersion }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{/*
Selector labels
*/}}
{{- define "mumble-server.selectorLabels" -}}
app.kubernetes.io/name: {{ include "mumble-server.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{/*
Name of the Secret containing serverPassword, superUserPassword and registerPassword
*/}}
{{- define "mumble-server.secretName" -}}
{{- .Values.config.existingSecret | default (include "mumble-server.fullname" .) }}
{{- end }}

{{/*
Returns "true" if TLS is enabled, empty string otherwise
*/}}
{{- define "mumble-server.tlsEnabled" -}}
{{- if or .Values.tlsCertificate.existingSecret.use .Values.tlsCertificate.certManager.create }}true{{ end }}
{{- end }}

{{/*
Name of the Secret containing the TLS certificate
*/}}
{{- define "mumble-server.tlsSecretName" -}}
{{- if .Values.tlsCertificate.existingSecret.use }}
{{- .Values.tlsCertificate.existingSecret.name }}
{{- else }}
{{- printf "%s-tls" (include "mumble-server.fullname" .) }}
{{- end }}
{{- end }}

{{/*
Returns "true" if PostgreSQL is used as database, empty string otherwise
*/}}
{{- define "mumble-server.postgresqlEnabled" -}}
{{- if eq .Values.database.type "postgresql" }}true{{ end }}
{{- end }}

{{/*
Name of the Secret containing the PostgreSQL password
*/}}
{{- define "mumble-server.postgresqlSecretName" -}}
{{- .Values.database.postgresql.existingSecret | default (printf "%s-postgresql" (include "mumble-server.fullname" .)) }}
{{- end }}

{{/*
Key of the PostgreSQL password in the Secret
*/}}
{{- define "mumble-server.postgresqlSecretKey" -}}
{{- if .Values.database.postgresql.existingSecret }}
{{- .Values.database.postgresql.existingSecretPasswordKey }}
{{- else -}}
password
{{- end }}
{{- end }}

{{/*
Returns "true" if channels are created by the channel provisioner sidecar, empty string otherwise.
"channels" can be missing after "helm upgrade --reuse-values" from a chart version before 1.1.0, which reuses the
values of the release without the defaults of values.yaml.
*/}}
{{- define "mumble-server.channelsEnabled" -}}
{{- if (.Values.channels | default (dict)).tree }}true{{ end }}
{{- end }}

{{/*
Settings of the channel provisioner as JSON object with "image", "pullPolicy" and "resources". Falls back to the
defaults of values.yaml for settings which are missing, e.g. after "helm upgrade --reuse-values" from a chart
version before 1.1.0 with only channels.tree set.
*/}}
{{- define "mumble-server.provisioner" -}}
{{- $provisioner := (.Values.channels | default (dict)).provisioner | default (dict) }}
{{- $image := $provisioner.image | default (dict) }}
{{- $resources := $provisioner.resources }}
{{- if not (hasKey $provisioner "resources") }}
{{- $resources = dict "requests" (dict "cpu" "10m" "memory" "32Mi") }}
{{- end }}
{{- dict
  "image" (printf "%s:%s" ($image.repository | default "ghcr.io/max-pfeiffer/mumble-server-channel-provisioner") ($image.tag | default .Chart.Version))
  "pullPolicy" ($image.pullPolicy | default "IfNotPresent")
  "resources" ($resources | default (dict))
  | toJson }}
{{- end }}

{{/*
Returns "true" if extraEnv sets the Ice endpoint of the Mumble server (MUMBLE_CONFIG_ICE), empty string otherwise
*/}}
{{- define "mumble-server.extraEnvSetsIce" -}}
{{- range .Values.extraEnv }}
{{- if eq (include "mumble-server.normalizeEnvName" .name) "MUMBLE_CONFIG_ICE" }}true{{ end }}
{{- end }}
{{- end }}

{{/*
Validates a list of channels and their children recursively. Fails if names of sibling channels are not unique.
Outputs one "x" per channel marked as default channel.
Parameters: dict with "channels" (list of channels) and "path" (path of the parent channel)
*/}}
{{- define "mumble-server.validateChannels" -}}
{{- $names := list }}
{{- range .channels }}
{{- $path := printf "%s/%s" $.path .name }}
{{- if has .name $names }}
{{- fail (printf "channels.tree: channel %s is defined more than once, channel names must be unique within the same parent channel" $path) }}
{{- end }}
{{- $names = append $names .name }}
{{- if .default }}x{{ end }}
{{- include "mumble-server.validateChannels" (dict "channels" (.children | default list) "path" $path) }}
{{- end }}
{{- end }}

{{/*
Normalizes an environment variable name the same way as the entrypoint of the Mumble Docker image:
for MUMBLE_CONFIG_* variables, the setting name is case-insensitive and underscores are ignored,
e.g. MUMBLE_CONFIG_SERVER_PASSWORD and MUMBLE_CONFIG_serverpassword set the same setting.
*/}}
{{- define "mumble-server.normalizeEnvName" -}}
{{- if hasPrefix "MUMBLE_CONFIG_" . }}
{{- printf "MUMBLE_CONFIG_%s" (trimPrefix "MUMBLE_CONFIG_" . | upper | replace "_" "") }}
{{- else }}
{{- . }}
{{- end }}
{{- end }}

{{/*
Names of the environment variables set by the chart, which must not be set again with extraEnv
*/}}
{{- define "mumble-server.reservedEnvNames" -}}
{{- $names := list
  "MUMBLE_CONFIG_DB_DRIVER" "MUMBLE_CONFIG_WELCOME_TEXT" "MUMBLE_CONFIG_PORT" "MUMBLE_CONFIG_SERVER_PASSWORD"
  "MUMBLE_CONFIG_BANDWIDTH" "MUMBLE_CONFIG_USERS" "MUMBLE_CONFIG_MESSAGE_BURST" "MUMBLE_CONFIG_MESSAGE_LIMIT"
  "MUMBLE_CONFIG_ALLOW_PING" "MUMBLE_SUPERUSER_PASSWORD" "MUMBLE_VERBOSE" "MUMBLE_CHOWN_DATA" }}
{{- if .Values.config.registerName }}
{{- $names = concat $names (list "MUMBLE_CONFIG_REGISTER_NAME" "MUMBLE_CONFIG_REGISTER_PASSWORD" "MUMBLE_CONFIG_REGISTER_URL" "MUMBLE_CONFIG_REGISTER_HOSTNAME" "MUMBLE_CONFIG_REGISTER_LOCATION") }}
{{- end }}
{{- if include "mumble-server.tlsEnabled" . }}
{{- $names = concat $names (list "MUMBLE_CONFIG_SSL_CERT" "MUMBLE_CONFIG_SSL_KEY") }}
{{- end }}
{{- if include "mumble-server.channelsEnabled" . }}
{{- $names = concat $names (list "MUMBLE_CONFIG_ICE" "MUMBLE_CONFIG_ICESECRETREAD" "MUMBLE_CONFIG_ICESECRETWRITE") }}
{{- end }}
{{- if include "mumble-server.postgresqlEnabled" . }}
{{- $names = concat $names (list "MUMBLE_CONFIG_DATABASE" "MUMBLE_CONFIG_DB_HOST" "MUMBLE_CONFIG_DB_PORT" "MUMBLE_CONFIG_DB_USERNAME" "MUMBLE_CONFIG_DB_PASSWORD") }}
{{- if .Values.database.postgresql.sslMode }}
{{- $names = append $names "PGSSLMODE" }}
{{- end }}
{{- end }}
{{- $normalized := list }}
{{- range $names }}
{{- $normalized = append $normalized (include "mumble-server.normalizeEnvName" .) }}
{{- end }}
{{- toJson $normalized }}
{{- end }}

{{/*
Validate values
*/}}
{{- define "mumble-server.validateValues" -}}
{{- if and .Values.tlsCertificate.existingSecret.use .Values.tlsCertificate.certManager.create }}
{{- fail "tlsCertificate.existingSecret.use and tlsCertificate.certManager.create are mutually exclusive, enable only one of them" }}
{{- end }}
{{- if and .Values.tlsCertificate.existingSecret.use (not .Values.tlsCertificate.existingSecret.name) }}
{{- fail "tlsCertificate.existingSecret.name is required when tlsCertificate.existingSecret.use is true" }}
{{- end }}
{{- if and .Values.tlsCertificate.certManager.create (not .Values.tlsCertificate.certManager.issuerRef.name) }}
{{- fail "tlsCertificate.certManager.issuerRef.name is required when tlsCertificate.certManager.create is true" }}
{{- end }}
{{- if and .Values.tlsCertificate.certManager.create (not .Values.tlsCertificate.certManager.issuerRef.kind) }}
{{- fail "tlsCertificate.certManager.issuerRef.kind is required when tlsCertificate.certManager.create is true" }}
{{- end }}
{{- if and .Values.tlsCertificate.certManager.create (not .Values.tlsCertificate.certManager.dnsNames) }}
{{- fail "tlsCertificate.certManager.dnsNames must contain at least one DNS name when tlsCertificate.certManager.create is true" }}
{{- end }}
{{- if include "mumble-server.postgresqlEnabled" . }}
{{- if not .Values.database.postgresql.host }}
{{- fail "database.postgresql.host is required when database.type is postgresql" }}
{{- end }}
{{- if not (or .Values.database.postgresql.existingSecret .Values.database.postgresql.password) }}
{{- fail "database.postgresql.password or database.postgresql.existingSecret is required when database.type is postgresql" }}
{{- end }}
{{- end }}
{{- if include "mumble-server.channelsEnabled" . }}
{{- if semverCompare "<1.29.0-0" .Capabilities.KubeVersion.Version }}
{{- fail "channels.tree needs Kubernetes 1.29 or later (native sidecar containers)" }}
{{- end }}
{{- $defaults := include "mumble-server.validateChannels" (dict "channels" .Values.channels.tree "path" "") | len }}
{{- if gt $defaults 1 }}
{{- fail "channels.tree: only one channel can be the default channel" }}
{{- end }}
{{- if gt $defaults 0 }}
{{- range .Values.extraEnv }}
{{- if eq (include "mumble-server.normalizeEnvName" .name) "MUMBLE_CONFIG_DEFAULTCHANNEL" }}
{{- fail (printf "extraEnv: %s conflicts with the default channel set in channels.tree, remove one of them" .name) }}
{{- end }}
{{- end }}
{{- end }}
{{- end }}
{{- $reserved := include "mumble-server.reservedEnvNames" . | fromJsonArray }}
{{- $seen := list }}
{{- range .Values.extraEnv }}
{{- $name := include "mumble-server.normalizeEnvName" .name }}
{{- if has $name $reserved }}
{{- fail (printf "extraEnv: %s is already set by the chart, use the corresponding value in values.yaml instead" .name) }}
{{- end }}
{{- if has $name $seen }}
{{- fail (printf "extraEnv: %s is defined more than once (setting names of MUMBLE_CONFIG_* variables are case-insensitive and underscores are ignored)" .name) }}
{{- end }}
{{- $seen = append $seen $name }}
{{- end }}
{{- end }}
