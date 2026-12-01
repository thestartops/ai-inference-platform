{{- define "pool.name" -}}
{{- printf "%s" (.Values.modelName | replace "." "-") | trunc 50 | trimSuffix "-" -}}
{{- end -}}
{{- define "pool.epp" -}}
{{- printf "%s-epp" (include "pool.name" .) -}}
{{- end -}}
{{- define "pool.labels" -}}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
app.kubernetes.io/part-of: ai-inference-platform
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version }}
{{- end -}}
