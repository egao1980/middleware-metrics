(defsystem "middleware-metrics"
  :version "0.0.1"
  :description "middleware-protocol mixins METRICS-HANDLER and HEALTH-HANDLER: /metrics from telemetry-protocol, request duration per route and status, /healthz and /readyz from registered checks"
  :author "egao1980"
  :license "MIT"
  :depends-on ((:version "middleware-protocol" "0.4.0"))
  :pathname "src"
  :components ((:file "package")))
