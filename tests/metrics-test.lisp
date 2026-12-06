;;;; METRICS-HANDLER (metrics.lisp).

(in-package #:middleware-metrics/tests)

(defparameter +duration+ "http_server_request_duration_seconds")

(defun %metrics-handler (&rest initargs &key (response nil response-p) &allow-other-keys)
  "A METRICS-HANDLER with a fresh aggregating backend in front of a counting app."
  (let ((initargs (loop for (k v) on initargs by #'cddr
                        unless (eq k :response) collect k and collect v)))
    (apply #'make-handler '(metrics-handler clack-handler)
           :app (if response-p (%app response) (%app))
           (append initargs
                   (list :metrics-backend (tel:make-aggregating-telemetry-backend))))))

;;; The duration histogram

(deftest records-duration-per-method-and-status
  (let* ((h (%metrics-handler :metrics-clock (%clock 10 10.25d0)))
         (response (handle h (%request :get "/hello"))))
    (ok (equal '(200 (:content-type "text/plain") ("hi")) response))
    (let ((f (%family (metrics-handler-backend h) +duration+)))
      (ok f "family http_server_request_duration_seconds")
      (ok (eq :histogram (tel:metric-family-type f)))
      (ok (equal "seconds" (tel:metric-family-unit f)))
      (ok (= 1 (%sample f "http_server_request_duration_seconds_count"
                        "http_request_method" "GET"
                        "http_response_status_code" "200")))
      (ok (= 0.25d0 (%sample f "http_server_request_duration_seconds_sum")))
      ;; 0.25 falls in the 0.25 bucket, not in 0.1
      (ok (= 1 (%sample f "http_server_request_duration_seconds_bucket" "le" "0.25")))
      (ok (= 0 (%sample f "http_server_request_duration_seconds_bucket" "le" "0.1")))
      (ok (null (assoc "http_route"
                       (first (%sample-labels f "http_server_request_duration_seconds_count"))
                       :test #'string=))
          "no route label when the route is unknown"))))

(deftest counts-per-status
  (let* ((status 200)
         (h (%metrics-handler :response (lambda (env)
                                          (declare (ignore env))
                                          (list status nil nil)))))
    (handle h (%request :get "/a"))
    (setf status 404)
    (handle h (%request :get "/b"))
    (handle h (%request :post "/b"))
    (let ((f (%family (metrics-handler-backend h) +duration+)))
      (ok (= 1 (%sample f "http_server_request_duration_seconds_count"
                        "http_request_method" "GET" "http_response_status_code" "200")))
      (ok (= 1 (%sample f "http_server_request_duration_seconds_count"
                        "http_request_method" "GET" "http_response_status_code" "404")))
      (ok (= 1 (%sample f "http_server_request_duration_seconds_count"
                        "http_request_method" "POST" "http_response_status_code" "404"))))))

(deftest unknown-method-is-other
  (let ((h (%metrics-handler)))
    (handle h (%request :brew "/pot"))
    (handle h (%request "propfind" "/dav"))
    (let ((f (%family (metrics-handler-backend h) +duration+)))
      (ok (= 2 (%sample f "http_server_request_duration_seconds_count"
                        "http_request_method" "_OTHER"))))))

(deftest route-from-request-property
  ;; A routing layer inside sets :route on the request; the label follows.
  (let* ((h (%metrics-handler :response (lambda (env)
                                          (setf (request-property (env-request env) :route)
                                                "/users/{id}")
                                          (list 200 nil nil)))))
    (handle h (%request :get "/users/7"))
    (handle h (%request :get "/users/8"))
    (let ((f (%family (metrics-handler-backend h) +duration+)))
      (ok (= 2 (%sample f "http_server_request_duration_seconds_count"
                        "http_route" "/users/{id}")))))
  (ok (null (request-route (%request :get "/x"))))
  (let ((r (%request :get "/x")))
    (setf (request-property r :route) "/x")
    (ok (equal "/x" (request-route r)))))

(deftest route-function
  (let ((h (%metrics-handler :metrics-route (lambda (request)
                                               (getf (clack-request-env request) :path-info)))))
    (handle h (%request :get "/p/1"))
    (let ((f (%family (metrics-handler-backend h) +duration+)))
      (ok (= 1 (%sample f "http_server_request_duration_seconds_count" "http_route" "/p/1"))))))

(deftest streaming-response-recorded-at-head
  (let* ((h (%metrics-handler :metrics-clock (%clock 0 2)
                              :response (lambda (env)
                                          (declare (ignore env))
                                          (lambda (responder)
                                            (let ((w (funcall responder '(201 nil))))
                                              (funcall w "x" :close t))))))
         (response (handle h (%request :get "/s"))))
    (ok (functionp response))
    (ok (null (%family (metrics-handler-backend h) +duration+))
        "nothing recorded before the server runs the response")
    (ok (equal '(201 nil) (run-streaming response)))
    (let ((f (%family (metrics-handler-backend h) +duration+)))
      (ok (= 1 (%sample f "http_server_request_duration_seconds_count"
                        "http_response_status_code" "201")))
      (ok (= 2 (%sample f "http_server_request_duration_seconds_sum"))))))

(deftest condition-propagates-unrecorded
  (let ((h (%metrics-handler :response (lambda (env) (declare (ignore env)) (error "boom")))))
    (ok (signals (handle h (%request :get "/x")) 'simple-error))
    (ok (null (%family (metrics-handler-backend h) +duration+)))))

(deftest outside-error-handler-records-mapped-errors
  (let ((h (make-handler '(metrics-handler error-handler clack-handler)
                         :app (lambda (env) (declare (ignore env)) (error "boom"))
                         :error-function (lambda (request c)
                                           (declare (ignore request c))
                                           '(500 nil ("oops")))
                         :metrics-backend (tel:make-aggregating-telemetry-backend))))
    (ok (= 500 (first (handle h (%request :get "/x")))))
    (let ((f (%family (metrics-handler-backend h) +duration+)))
      (ok (= 1 (%sample f "http_server_request_duration_seconds_count"
                        "http_response_status_code" "500"))))))

(deftest custom-buckets
  (let ((h (%metrics-handler :metrics-buckets '(1 2) :metrics-clock (%clock 0 1.5d0))))
    (handle h (%request :get "/x"))
    (let ((f (%family (metrics-handler-backend h) +duration+)))
      (ok (equal '("1.0" "2.0" "+Inf")
                 (mapcar (lambda (l) (cdr (assoc "le" l :test #'string=)))
                         (%sample-labels f "http_server_request_duration_seconds_bucket"))))
      (ok (= 1 (%sample f "http_server_request_duration_seconds_bucket" "le" "2.0")))
      (ok (= 0 (%sample f "http_server_request_duration_seconds_bucket" "le" "1.0"))))))

(deftest default-buckets
  (ok (equal '(0.005d0 0.01d0 0.025d0 0.05d0 0.075d0 0.1d0 0.25d0 0.5d0 0.75d0
               1 2.5d0 5 7.5d0 10)
             +duration-buckets+)))

;;; /metrics

(deftest serves-metrics
  (let* ((h (%metrics-handler))
         (*app-calls* 0))
    (handle h (%request :get "/hello"))
    (let* ((response (handle h (%request :get "/metrics")))
           (body (%body response)))
      (ok (= 1 *app-calls*) "the app does not see /metrics")
      (ok (= 200 (first response)))
      (ok (equal "text/plain; version=0.0.4; charset=utf-8" (%header response :content-type)))
      (ok (equal "no-store" (%header response :cache-control)))
      (ok (equal body (tel:render-prometheus (metrics-handler-backend h))))
      (ok (%contains body "# TYPE http_server_request_duration_seconds histogram"))
      (ok (%contains body "http_server_request_duration_seconds_count{http_request_method=\"GET\",http_response_status_code=\"200\"} 1")))
    ;; The scrape itself is not recorded.
    (let ((f (%family (metrics-handler-backend h) +duration+)))
      (ok (= 1 (%sample f "http_server_request_duration_seconds_count"))))))

(deftest serves-head
  (let ((h (%metrics-handler)))
    (ok (= 200 (first (handle h (%request :head "/metrics")))))))

(deftest openmetrics-on-accept
  (let* ((h (%metrics-handler))
         (response (handle h (%request :get "/metrics" "accept"
                                       "application/openmetrics-text; version=1.0.0,text/plain;q=0.5"))))
    (ok (equal "application/openmetrics-text; version=1.0.0; charset=utf-8"
               (%header response :content-type)))
    (ok (%contains (%body response) "# EOF")))
  (ok (eq :openmetrics (metrics-format (%request :get "/metrics" "accept" "application/openmetrics-text"))))
  (ok (eq :prometheus (metrics-format (%request :get "/metrics" "accept" "text/plain"))))
  (ok (eq :prometheus (metrics-format (%request :get "/metrics")))))

(deftest app-metrics-on-the-same-backend
  (let* ((backend (tel:make-aggregating-telemetry-backend))
         (h (make-handler '(metrics-handler clack-handler)
                          :app (lambda (env)
                                 (declare (ignore env))
                                 (tel:record (tel:get-instrument backend "orders" :counter) 3)
                                 '(200 nil nil))
                          :metrics-backend backend)))
    (handle h (%request :post "/orders"))
    (ok (%contains (%body (handle h (%request :get "/metrics"))) "orders_total 3"))))

(deftest default-backend
  (let ((tel:*telemetry-backend* (tel:make-aggregating-telemetry-backend)))
    (ok (eq tel:*telemetry-backend*
            (metrics-handler-backend (make-instance 'metrics-handler)))
        "the current backend when it aggregates"))
  (let ((tel:*telemetry-backend* (tel:make-noop-telemetry-backend)))
    (ok (typep (metrics-handler-backend (make-instance 'metrics-handler))
               'tel:aggregating-telemetry-backend)
        "else a fresh aggregating backend")))

(deftest path-option
  (let ((*app-calls* 0))
    (let ((h (%metrics-handler :metrics-path "/internal/metrics")))
      (ok (= 200 (first (handle h (%request :get "/internal/metrics")))))
      (ok (= 0 *app-calls*))
      (handle h (%request :get "/metrics"))
      (ok (= 1 *app-calls*) "/metrics reaches the app"))
    (let ((h (%metrics-handler :metrics-path nil)))
      (handle h (%request :get "/metrics"))
      (ok (= 2 *app-calls*) "NIL: not served"))
    (let ((h (%metrics-handler)))
      (handle h (%request :post "/metrics"))
      (ok (= 3 *app-calls*) "POST reaches the app"))))

(deftest non-clack-requests-pass-through
  (let ((h (make-handler (list 'metrics-handler 'function-handler)
                         :function (lambda (r) (list :echo r))
                         :metrics-backend (tel:make-aggregating-telemetry-backend))))
    (ok (equal '(:echo "x") (handle h "x")))
    (ok (null (tel:collect-metrics (metrics-handler-backend h))))))

(deftest response-status-reader
  (ok (= 204 (response-status '(204 nil nil))))
  (ok (null (response-status '(:x nil nil))))
  (ok (null (response-status "x"))))
