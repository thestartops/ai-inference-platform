{{- define "vllm.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "vllm.fullname" -}}
{{- if .Values.fullnameOverride -}}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-%s" (include "vllm.name" .) (.Values.model.servedName | replace "." "-") | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}

{{- define "vllm.labels" -}}
app.kubernetes.io/name: {{ include "vllm.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/version: {{ .Values.image.tag | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
app.kubernetes.io/part-of: ai-inference-platform
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version }}
{{- end -}}

{{/* the inference pool selects pods with exactly these labels */}}
{{- define "vllm.selectorLabels" -}}
app.kubernetes.io/name: {{ include "vllm.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
inference.platform/model: {{ .Values.model.servedName | replace "." "-" }}
{{- end -}}

{{- define "vllm.image" -}}
{{- if .Values.simulator.enabled -}}
{{- .Values.simulator.image -}}
{{- else if .Values.image.digest -}}
{{- printf "%s@%s" .Values.image.repository .Values.image.digest -}}
{{- else -}}
{{- printf "%s:%s" .Values.image.repository .Values.image.tag -}}
{{- end -}}
{{- end -}}

{{/* what vllm is told to load: a local folder when the weights were copied in, the hub repo otherwise */}}
{{- define "vllm.modelRef" -}}
{{- if eq .Values.model.source "azureBlob" -}}
{{- printf "%s/%s" .Values.modelCache.mountPath (.Values.model.servedName) -}}
{{- else -}}
{{- .Values.model.huggingface.repo -}}
{{- end -}}
{{- end -}}
