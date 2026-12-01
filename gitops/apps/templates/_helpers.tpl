{{/* metadata for one Application. dict: name, wave */}}
{{- define "apps.meta" -}}
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: {{ .name }}
  namespace: argocd
  annotations:
    argocd.argoproj.io/sync-wave: {{ .wave | quote }}
  # deleting the app deletes what it created
  finalizers:
    - resources-finalizer.argocd.argoproj.io
{{- end }}

{{/* destination and sync policy. dict: root, namespace, ssa (server-side apply, for big crds) */}}
{{- define "apps.common" -}}
project: {{ .root.Values.project }}
destination:
  server: {{ .root.Values.destinationServer }}
  namespace: {{ .namespace }}
syncPolicy:
  automated:
    prune: true
    selfHeal: true                # a hand edit in the cluster is put back to what git says
  syncOptions:
    - CreateNamespace=true
    {{- if .ssa }}
    - ServerSideApply=true        # crds larger than the 256 KB client-side annotation limit
    {{- end }}
  retry:
    limit: 10
    backoff: {duration: 15s, factor: 2, maxDuration: 5m}
{{- end }}

{{/* this repo as the source of value files: $values/<path> */}}
{{- define "apps.valuesRef" -}}
- repoURL: {{ required "repoURL is required" .Values.repoURL }}
  targetRevision: {{ .Values.targetRevision }}
  ref: values
{{- end }}
