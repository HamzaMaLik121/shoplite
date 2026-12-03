{{- define "shoplite.image" -}}
{{ .repository }}:{{ .tag }}
{{- end -}}

{{- define "shoplite.pullSecrets" -}}
{{- if .Values.imagePullSecret.enabled -}}
imagePullSecrets:
  - name: {{ .Values.imagePullSecret.name }}
{{- end -}}
{{- end -}}

{{- define "shoplite.dbEnv" -}}
- name: DB_USER
  valueFrom:
    secretKeyRef:
      name: {{ .Values.secrets.dbSecret }}
      key: DB_USER
- name: DB_PASSWORD
  valueFrom:
    secretKeyRef:
      name: {{ .Values.secrets.dbSecret }}
      key: DB_PASSWORD
{{- end -}}

{{- define "shoplite.waitForPostgres" -}}
- name: wait-for-postgres
  image: {{ .Values.waitImage }}
  command: ["sh", "-c", "until nc -z postgres 5432; do echo waiting for postgres; sleep 2; done"]
  resources:
    requests: {cpu: 10m, memory: 8Mi}
    limits: {cpu: 50m, memory: 16Mi}
{{- end -}}
