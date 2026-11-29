storage:
  {{- with secret (print "secret/acme/worker-a/storage") }}
  bucket: {{ .Data.data.bucket }}
  project: {{ .Data.data.project }}
  {{- end }}
archive:
  bucket: acme-archive-dev
alerts:
  {{- with secret (print "secret/acme/chat") }}
  chatToken: {{ .Data.data.token }}
  {{- end }}
