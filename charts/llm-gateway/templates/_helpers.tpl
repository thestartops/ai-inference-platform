{{- define "llmgw.name" -}}litellm{{- end -}}
{{- define "llmgw.labels" -}}
app.kubernetes.io/name: litellm
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/version: {{ .Values.image.tag | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
app.kubernetes.io/part-of: ai-inference-platform
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version }}
{{- end -}}
{{- define "llmgw.selector" -}}
app.kubernetes.io/name: litellm
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}
{{- define "llmgw.image" -}}
{{- if .Values.image.digest -}}{{ printf "%s@%s" .Values.image.repository .Values.image.digest }}{{- else -}}{{ printf "%s:%s" .Values.image.repository .Values.image.tag }}{{- end -}}
{{- end -}}
{{/* the full config: values.config plus what the switches below add */}}
{{- define "llmgw.config" -}}
{{- $c := deepCopy .Values.config -}}
{{- with .Values.gemini }}
{{- $params := dict "model" (required "gemini.model is required" .model) "api_key" "os.environ/GEMINI_API_KEY" }}
{{- $_ := set $c "model_list" (append $c.model_list (dict "model_name" (required "gemini.alias is required" .alias) "litellm_params" $params)) }}
{{- end }}
{{- $gs := $c.general_settings | default dict -}}
{{- if .Values.database.enabled -}}
{{- $_ := set $gs "database_url" "os.environ/DATABASE_URL" -}}
{{- $_ := set $gs "database_connection_pool_limit" .Values.database.connectionPoolLimit -}}
{{- $_ := set $gs "allow_requests_on_db_unavailable" .Values.database.allowRequestsOnDbUnavailable -}}
{{- end -}}
{{- $_ := set $c "general_settings" $gs -}}
{{- if .Values.langsmith.enabled -}}
{{- $ls := $c.litellm_settings | default dict -}}
{{- $_ := set $ls "success_callback" (append ($ls.success_callback | default list) "langsmith") -}}
{{- $_ := set $c "litellm_settings" $ls -}}
{{- end -}}
{{- if .Values.redis.enabled -}}
{{- $rs := $c.router_settings | default dict -}}
{{- $_ := set $rs "redis_host" "os.environ/REDIS_HOST" -}}
{{- $_ := set $rs "redis_port" "os.environ/REDIS_PORT" -}}
{{- if .Values.redis.passwordAuth }}{{ $_ := set $rs "redis_password" "os.environ/REDIS_PASSWORD" }}{{ end -}}
{{- $_ := set $c "router_settings" $rs -}}
{{- end -}}
{{- toYaml $c -}}
{{- end -}}
{{/* env shared by the proxy and the migration job */}}
{{- define "llmgw.env" -}}
- name: LITELLM_MASTER_KEY
  valueFrom: {secretKeyRef: {name: {{ .Values.secrets.name }}, key: {{ .Values.secrets.keys.masterKey }}}}
- name: LITELLM_SALT_KEY
  valueFrom: {secretKeyRef: {name: {{ .Values.secrets.name }}, key: {{ .Values.secrets.keys.saltKey }}}}
{{- if .Values.database.enabled }}
- name: DATABASE_URL
  valueFrom: {secretKeyRef: {name: {{ .Values.secrets.name }}, key: {{ .Values.secrets.keys.databaseUrl }}}}
{{- end }}
- name: LITELLM_LOCAL_MODEL_COST_MAP     # use the price list baked in the image; no download at start
  value: "True"
{{- end -}}
{{/* langsmith env, main container only */}}
{{- define "llmgw.langsmithEnv" -}}
- name: LANGSMITH_API_KEY
  valueFrom: {secretKeyRef: {name: {{ .Values.langsmith.apiKeySecret.name | default .Values.secrets.name }}, key: {{ .Values.langsmith.apiKeySecret.key }}}}
- name: LANGSMITH_PROJECT
  value: {{ .Values.langsmith.project | quote }}
{{- if .Values.langsmith.endpoint }}
- name: LANGSMITH_BASE_URL
  value: {{ .Values.langsmith.endpoint | quote }}
{{- end }}
{{- end -}}
