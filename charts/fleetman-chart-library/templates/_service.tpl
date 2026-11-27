{{- define "fleetman-chart-library.service.tpl" -}}
apiVersion: v1
kind: Service

metadata:
  name: {}
  namespace: fleetman
  labels: 
    app.kubernetes.io/name: {} 
    # app.kubernetes.io/part-of: fleetman

spec: 
  type: ClusterIp
  selector:
    app.kubernetes.io/name: {} 
  port:
    - name: {}
      port: {}
      targetPort: {}
      protocol: TCP
{{- end -}}
{{- define "fleetman-chart-library.configmap" -}}
{{- include "fleetman-chart-library.util.merge" (append . "fleetman-chart-library.configmap.tpl") -}}
{{- end -}}