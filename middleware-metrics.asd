(defsystem "middleware-metrics"
  :version "0.1.1"
  :description "middleware-protocol mixins METRICS-HANDLER and HEALTH-HANDLER: /metrics from telemetry-protocol, request duration per route and status, /healthz and /readyz from registered checks"
  :author "Nikolai Matiushev"
  :license "MIT"
  :depends-on ((:version "middleware-protocol" "0.4.0")
               (:version "middleware-backend-clack" "0.2.0")
               (:version "telemetry-protocol" "0.3.2")
               "bordeaux-threads")
  :pathname "src"
  :serial t
  :components ((:file "package")
               (:file "util")
               (:file "metrics")
               (:file "health"))
  :in-order-to ((test-op (test-op "middleware-metrics/tests"))))

(defsystem "middleware-metrics/tests"
  :depends-on ("middleware-metrics"
               "middleware-backend-clack"
               "telemetry-protocol"
               (:version "rove" "0.15.1")
               (:version "rove-fixtures" "0.1.2"))
  :pathname "tests"
  :serial t
  :components ((:file "package")
               (:file "support")
               (:file "metrics-test")
               (:file "health-test"))
  :perform (test-op (o c)
             (unless (symbol-call :rove :run c)
               (error "tests failed for ~A" (component-name c)))))
