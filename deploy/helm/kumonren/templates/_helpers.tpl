{{- define "kumonren.labels" -}}
app.kubernetes.io/name: kumonren
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{- define "kumonren.hub" -}}
app.kubernetes.io/name: kumonren
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/component: hub
{{- end }}

{{- define "kumonren.engine" -}}
app.kubernetes.io/name: kumonren
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/component: engine
{{- end }}

{{- define "kumonren.launcher" -}}
app.kubernetes.io/name: kumonren
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/component: launcher
{{- end }}

{{- define "kumonren.models" -}}
app.kubernetes.io/name: kumonren
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/component: models
{{- end }}

{{- define "kumonren.egress" -}}
app.kubernetes.io/name: kumonren
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/component: egress
{{- end }}

{{- /* The labels of a component: (list . "web-search"). */ -}}
{{- define "kumonren.component" -}}
app.kubernetes.io/name: kumonren
app.kubernetes.io/instance: {{ (index . 0).Release.Name }}
app.kubernetes.io/component: {{ index . 1 }}
{{- end }}

{{- /* What a proxy to the outside must never reach, in a NetworkPolicy. */ -}}
{{- define "kumonren.privateRanges" -}}
- 0.0.0.0/8
- 10.0.0.0/8
- 100.64.0.0/10
- 127.0.0.0/8
- 169.254.0.0/16
- 172.16.0.0/12
- 192.0.0.0/24
- 192.168.0.0/16
- 198.18.0.0/15
- 224.0.0.0/3
{{- end }}

{{- /* No process of ours runs as root. Whether a pod gets a token of the
Kubernetes API is said next to this include: only the launcher needs one. */ -}}
{{- define "kumonren.pod" -}}
enableServiceLinks: false
securityContext:
  runAsNonRoot: true
  seccompProfile: {type: RuntimeDefault}
{{- with .Values.nodeSelector }}
nodeSelector:
  {{- toYaml . | nindent 2 }}
{{- end }}
{{- with .Values.tolerations }}
tolerations:
{{- toYaml . | nindent 2 }}
{{- end }}
{{- with .Values.images.pullSecrets }}
imagePullSecrets:
  {{- range . }}
  - name: {{ . | quote }}
  {{- end }}
{{- end }}
{{- end }}

{{- define "kumonren.container" -}}
imagePullPolicy: {{ .Values.images.pullPolicy }}
securityContext:
  allowPrivilegeEscalation: false
  readOnlyRootFilesystem: true
  capabilities: {drop: [ALL]}
{{- end }}

{{- /* The port that the operator reads, on every application of ours. */ -}}
{{- define "kumonren.metricsEnv" -}}
- {name: KUMONREN_METRICS_PORT, value: "9464"}
{{- end }}

{{- define "kumonren.metricsPort" -}}
- {name: metrics, containerPort: 9464}
{{- end }}

{{- define "kumonren.scrape" -}}
{{- if .Values.metrics.annotations }}
annotations:
  prometheus.io/scrape: "true"
  prometheus.io/port: "9464"
  prometheus.io/path: /metrics
{{- end }}
{{- end }}

{{- /* The same container in the Job and in the pod of the hub. */ -}}
{{- define "kumonren.migrate" -}}
- name: migrate
  image: {{ .Values.images.migrate | quote }}
  {{- include "kumonren.container" . | nindent 2 }}
  env:
    - name: DATABASE_URL
      valueFrom:
        secretKeyRef: {name: {{ .Values.secret | quote }}, key: DATABASE_URL}
  resources:
    {{- toYaml .Values.migrate.resources | nindent 4 }}
{{- end }}

{{/* The launcher runs what these lists name, and the hub checks agent files. */}}
{{- define "kumonren.offered" -}}
{{- $images := list -}}
{{- range $name, $image := .Values.launcher.sandbox.images }}{{ $images = append $images (printf "%s=%s" $name $image) }}{{ end -}}
{{- $sizes := list -}}
{{- range $name, $size := .Values.launcher.sandbox.sizes }}{{ $sizes = append $sizes (printf "%s=%d:%d" $name (int $size.cpus) (int $size.memoryMb)) }}{{ end -}}
- {name: SANDBOX_IMAGES, value: {{ join "," $images | quote }}}
- {name: SANDBOX_SIZES, value: {{ join "," $sizes | quote }}}
{{- end -}}
