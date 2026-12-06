(defpackage #:middleware-metrics/tests
  (:use #:cl #:rove #:middleware-protocol #:middleware-backend-clack #:middleware-metrics)
  (:local-nicknames (#:tel #:telemetry-protocol))
  (:documentation "Rove suite of middleware-metrics. Specification: the file headers of
src/metrics.lisp and src/health.lisp."))
