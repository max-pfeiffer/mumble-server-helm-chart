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
{{- end }}
