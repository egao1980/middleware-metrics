(defpackage #:middleware-metrics
  (:use #:cl #:middleware-protocol #:middleware-backend-clack)
  (:nicknames #:stack-middleware-metrics)
  (:documentation "METRICS-HANDLER (/metrics from telemetry-protocol, request durations)
and HEALTH-HANDLER (/healthz, /readyz), mixins of middleware-protocol for Clack
requests (file headers of metrics.lisp and health.lisp).")
  (:export
   ;; metrics.lisp
   #:metrics-handler
   #:metrics-handler-backend
   #:metrics-handler-path
   #:metrics-handler-route
   #:metrics-handler-clock
   #:metrics-handler-buckets
   #:+duration-buckets+
   #:request-route
   #:response-status
   #:metrics-format
   ;; health.lisp
   #:health-handler
   #:health-handler-path
   #:health-handler-ready-path
   #:register-health-check
   #:unregister-health-check
   #:health-checks
   #:run-health-checks
   #:health-check-failed
   #:health-check-failed-name
   #:health-check-failed-kind
   #:health-check-failed-cause))
