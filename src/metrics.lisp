;;;; middleware-metrics 0.1.0: METRICS-HANDLER, request durations and /metrics.
;;;;
;;;; The exposition is telemetry-protocol's (RENDER-PROMETHEUS on an
;;;; AGGREGATING-TELEMETRY-BACKEND, text 0.0.4 or OpenMetrics 1.0.0); this
;;;; mixin records into that backend and serves it. Names follow the OTel HTTP
;;;; semantic conventions, which telemetry-protocol maps to Prometheus names.
;;;; Brief: cl-stack docs/capabilities/middleware.md (metrics and health).
;;;;
;;;; METRICS-HANDLER (a mixin, subclass of HANDLER)
;;;;
;;;;   Initargs, accessors, defaults:
;;;;     :METRICS-BACKEND  METRICS-HANDLER-BACKEND (reader)
;;;;         The AGGREGATING-TELEMETRY-BACKEND recorded into and served. Default:
;;;;         TELEMETRY-PROTOCOL:*TELEMETRY-BACKEND* when, at MAKE-INSTANCE, it
;;;;         is an aggregating backend (USE-AGGREGATING-TELEMETRY), so the app's
;;;;         own instruments show on /metrics too; else a fresh one.
;;;;     :METRICS-PATH     METRICS-HANDLER-PATH    "/metrics"; NIL: not served
;;;;     :METRICS-ROUTE    METRICS-HANDLER-ROUTE   #'REQUEST-ROUTE
;;;;         A function of the request → the route template (a string) or NIL.
;;;;         Called after the inner layers ran, so a router inside may set it.
;;;;     :METRICS-CLOCK    METRICS-HANDLER-CLOCK
;;;;         A function of no arguments → seconds (a real), never decreasing.
;;;;         Default: internal real time in seconds.
;;;;     :METRICS-BUCKETS  METRICS-HANDLER-BUCKETS (reader)  +DURATION-BUCKETS+
;;;;         Histogram bucket bounds in seconds. Used when this handler creates
;;;;         the instrument; an instrument already on the backend keeps its own.
;;;;
;;;;   The instrument: histogram "http.server.request.duration", unit "s"
;;;;   (family http_server_request_duration_seconds), one observation per
;;;;   request, with attributes
;;;;     "http.request.method"        GET HEAD POST PUT DELETE CONNECT OPTIONS
;;;;                                  TRACE PATCH, any other method "_OTHER"
;;;;     "http.response.status_code"  the status (RESPONSE-STATUS)
;;;;     "http.route"                 the route, only when known (not NIL)
;;;;   The request count is the histogram's _count. The path is never a label
;;;;   by default: a label per path grows without bound.
;;;;
;;;;   HANDLE :AROUND on (METRICS-HANDLER CLACK-REQUEST):
;;;;   * A GET or HEAD request for METRICS-PATH is answered here and not
;;;;     recorded: 200, Content-Type (PROMETHEUS-CONTENT-TYPE format),
;;;;     Cache-Control: no-store, body (RENDER-PROMETHEUS backend :format
;;;;     format), FORMAT being (METRICS-FORMAT request). Inner layers do not run.
;;;;   * Otherwise the clock is read on entry, then (map-response
;;;;     (call-next-method) f): F reads the clock again and records the
;;;;     difference, when the immediate response (or a streamed head) is
;;;;     produced, and returns the response unchanged (EQ). A response with no
;;;;     status (RESPONSE-STATUS NIL) is not recorded.
;;;;   * A condition from an inner layer propagates and nothing is recorded:
;;;;     put this mixin outside ERROR-HANDLER to count mapped errors, and
;;;;     inside HEALTH-HANDLER to keep probes out.
;;;;   Other request classes pass through.
;;;;
;;;; REQUEST-ROUTE request → string or NIL
;;;;   The request property :ROUTE when it is a string (a routing layer sets it
;;;;   to the matched template, e.g. "/users/{id}"), else NIL.
;;;;
;;;; RESPONSE-STATUS response → integer or NIL
;;;;   Generic. On a LIST: its first element when an integer (Clack's
;;;;   (status headers [body])). Other objects: NIL.
;;;;
;;;; METRICS-FORMAT request → :OPENMETRICS or :PROMETHEUS
;;;;   :OPENMETRICS when the Accept header names application/openmetrics-text.

(in-package #:middleware-metrics)

(defparameter +duration-buckets+
  '(0.005d0 0.01d0 0.025d0 0.05d0 0.075d0 0.1d0 0.25d0 0.5d0 0.75d0 1 2.5d0 5 7.5d0 10)
  "Bucket bounds in seconds of http.server.request.duration (OTel HTTP semantic
conventions, the recommended boundaries).")

(defparameter +known-methods+
  '("GET" "HEAD" "POST" "PUT" "DELETE" "CONNECT" "OPTIONS" "TRACE" "PATCH")
  "Methods kept as label values; any other is \"_OTHER\" (OTel HTTP conventions).")

(defun %internal-real-seconds ()
  "The default clock: internal real time in seconds, a rational."
  (/ (get-internal-real-time) internal-time-units-per-second))

(defun %default-backend ()
  (if (typep telemetry-protocol:*telemetry-backend*
             'telemetry-protocol:aggregating-telemetry-backend)
      telemetry-protocol:*telemetry-backend*
      (telemetry-protocol:make-aggregating-telemetry-backend)))

(defun request-route (request)
  "The request property :ROUTE when it is a string, else NIL (file header)."
  (let ((route (request-property request :route)))
    (and (stringp route) route)))

(defclass metrics-handler (handler)
  ((%metrics-backend :initarg :metrics-backend :initform (%default-backend)
                     :reader metrics-handler-backend)
   (%metrics-path :initarg :metrics-path :initform "/metrics" :accessor metrics-handler-path)
   (%metrics-route :initarg :metrics-route :initform #'request-route
                   :accessor metrics-handler-route)
   (%metrics-clock :initarg :metrics-clock :initform #'%internal-real-seconds
                   :accessor metrics-handler-clock)
   (%metrics-buckets :initarg :metrics-buckets :initform +duration-buckets+
                     :reader metrics-handler-buckets)
   (%metrics-instrument :initform nil))
  (:documentation "Mixin recording request durations and serving /metrics (file header)."))

(defmethod initialize-instance :after ((handler metrics-handler) &key)
  (check-type (slot-value handler '%metrics-backend)
              telemetry-protocol:aggregating-telemetry-backend)
  (setf (slot-value handler '%metrics-instrument)
        (telemetry-protocol:get-instrument
         (metrics-handler-backend handler) "http.server.request.duration" :histogram
         :unit "s"
         :description "Duration of HTTP server requests."
         :boundaries (metrics-handler-buckets handler))))

(defgeneric response-status (response)
  (:documentation "The status of an immediate RESPONSE, or NIL (file header).")
  (:method (response)
    (declare (ignore response))
    nil)
  (:method ((response list))
    (let ((status (first response)))
      (and (integerp status) status))))

(defun metrics-format (request)
  "The exposition format REQUEST asks for (file header)."
  (let ((accept (%request-header request "accept")))
    (if (and (stringp accept) (search "application/openmetrics-text" accept :test #'char-equal))
        :openmetrics
        :prometheus)))

(defun %method-label (request)
  (let ((name (%method-name request)))
    (if (member name +known-methods+ :test #'equal) name "_OTHER")))

(defun %record-duration (handler request response seconds)
  (let ((status (response-status response)))
    (when status
      (let ((route (funcall (metrics-handler-route handler) request)))
        (telemetry-protocol:record
         (slot-value handler '%metrics-instrument) seconds
         :attributes (list* "http.request.method" (%method-label request)
                            "http.response.status_code" status
                            (and route (list "http.route" route))))))))

(defmethod handle :around ((handler metrics-handler) (request clack-request))
  "Serve METRICS-PATH, record the duration of everything else (file header)."
  (if (%endpoint-request-p request (metrics-handler-path handler))
      (let ((format (metrics-format request)))
        (%text-response 200 (telemetry-protocol:prometheus-content-type format)
                        (telemetry-protocol:render-prometheus
                         (metrics-handler-backend handler) :format format)))
      (let* ((clock (metrics-handler-clock handler))
             (start (funcall clock)))
        (map-response (call-next-method)
                      (lambda (response)
                        (%record-duration handler request response (- (funcall clock) start))
                        response)))))
