{{- define "argocd-ephemeral-access.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end }}

{{- define "argocd-ephemeral-access.fullname" -}}
{{- if .Values.fullnameOverride -}}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end }}

{{- define "argocd-ephemeral-access.namespace" -}}
{{- .Values.namespace.name -}}
{{- end }}

{{- define "argocd-ephemeral-access.labels" -}}
helm.sh/chart: {{ include "argocd-ephemeral-access.name" . }}-{{ .Chart.Version | replace "+" "_" }}
app.kubernetes.io/name: argocd-ephemeral-access
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
{{- end }}

{{- define "argocd-ephemeral-access.selectorLabels" -}}
app.kubernetes.io/name: argocd-ephemeral-access
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}
