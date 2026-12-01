{{- define "apigw.labels" -}}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
app.kubernetes.io/part-of: ai-inference-platform
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version }}
{{- end -}}

{{/* EnvoyProxy: how envoy gateway runs one fleet. args: dict "root" . "name" "edge" "v" .Values.edge "svc" dict */}}
{{- define "apigw.envoyproxy" -}}
{{- $v := .v -}}
apiVersion: gateway.envoyproxy.io/v1alpha1
kind: EnvoyProxy
metadata:
  name: {{ .name }}
  labels:
    {{- include "apigw.labels" .root | nindent 4 }}
spec:
  logging:
    level:
      default: {{ .root.Values.logLevel }}
  shutdown:
    drainTimeout: {{ $v.drainTimeout }}
  provider:
    type: Kubernetes
    kubernetes:
      envoyDeployment:
        {{- if not $v.autoscaling.enabled }}
        replicas: {{ $v.replicas }}
        {{- end }}
        container:
          resources:
            {{- toYaml $v.resources | nindent 12 }}
        {{- if or .root.Values.nodeSelector .root.Values.tolerations .root.Values.topologySpreadConstraints }}
        pod:
          {{- with .root.Values.nodeSelector }}
          nodeSelector:
            {{- toYaml . | nindent 12 }}
          {{- end }}
          {{- with .root.Values.tolerations }}
          tolerations:
            {{- toYaml . | nindent 12 }}
          {{- end }}
          {{- with .root.Values.topologySpreadConstraints }}
          topologySpreadConstraints:
            {{- range . }}
            - {{ toYaml . | nindent 14 | trim }}
              labelSelector:
                matchLabels:
                  gateway.envoyproxy.io/owning-gateway-name: {{ $.name }}
            {{- end }}
          {{- end }}
        {{- end }}
      envoyService:
        {{- toYaml .svc | nindent 8 }}
      envoyPDB:
        minAvailable: {{ $v.pdbMinAvailable }}
      {{- if $v.autoscaling.enabled }}
      envoyHpa:
        minReplicas: {{ $v.autoscaling.minReplicas }}
        maxReplicas: {{ $v.autoscaling.maxReplicas }}
        metrics:
          - type: Resource
            resource:
              name: cpu
              target: {type: Utilization, averageUtilization: {{ $v.autoscaling.cpuTarget }}}
      {{- end }}
{{- end -}}
