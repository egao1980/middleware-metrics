;;;; HEALTH-HANDLER (health.lisp).

(in-package #:middleware-metrics/tests)

(defun %health-handler (&rest initargs)
  (apply #'make-handler '(health-handler clack-handler) :app (%app) initargs))

(deftest healthz-with-no-checks
  (let* ((*app-calls* 0)
         (response (handle (%health-handler) (%request :get "/healthz"))))
    (ok (= 0 *app-calls*))
    (ok (= 200 (first response)))
    (ok (equal "text/plain; charset=utf-8" (%header response :content-type)))
    (ok (equal "no-store" (%header response :cache-control)))
    (ok (equal (format nil "healthz check passed~%") (%body response)))))

(deftest healthz-checks-pass-and-fail
  (let* ((db-up t)
         (h (%health-handler :health-checks (list (cons "ping" (constantly t))
                                                  (cons "db" (lambda () db-up))))))
    (let ((response (handle h (%request :get "/healthz"))))
      (ok (= 200 (first response)))
      (ok (equal (format nil "[+]ping ok~%[+]db ok~%healthz check passed~%") (%body response))))
    (setf db-up nil)
    (let ((response (handle h (%request :get "/healthz"))))
      (ok (= 503 (first response)))
      (ok (equal (format nil "[+]ping ok~%[-]db failed~%healthz check failed~%")
                 (%body response))))))

(deftest check-error-is-a-failure
  (let* ((h (%health-handler :health-checks
                             (list (cons "db" (lambda () (error "connection refused"))))))
         (seen '())
         (response (handler-bind ((health-check-failed
                                    (lambda (c)
                                      (push (list (health-check-failed-name c)
                                                  (health-check-failed-kind c)
                                                  (type-of (health-check-failed-cause c)))
                                            seen))))
                     (handle h (%request :get "/healthz")))))
    (ok (= 503 (first response)))
    (ok (equal (format nil "[-]db failed: connection refused~%healthz check failed~%")
               (%body response)))
    (ok (equal '(("db" :live simple-error)) seen) "HEALTH-CHECK-FAILED signalled")))

(deftest failed-false-signals-without-cause
  (let ((seen nil))
    (handler-bind ((health-check-failed (lambda (c)
                                          (setf seen (list (health-check-failed-name c)
                                                           (health-check-failed-cause c))))))
      (handle (%health-handler :health-checks (list (cons "q" (constantly nil))))
              (%request :get "/healthz")))
    (ok (equal '("q" nil) seen))))

(deftest readyz-runs-live-and-ready-checks
  (let* ((warm nil)
         (h (%health-handler :health-checks (list (cons "ping" (constantly t)))
                             :ready-checks (list (cons "cache-warm" (lambda () warm))))))
    (ok (= 200 (first (handle h (%request :get "/healthz")))) "liveness ignores ready checks")
    (let ((response (handle h (%request :get "/readyz"))))
      (ok (= 503 (first response)))
      (ok (equal (format nil "[+]ping ok~%[-]cache-warm failed~%readyz check failed~%")
                 (%body response))))
    (setf warm t)
    (ok (= 200 (first (handle h (%request :get "/readyz")))))))

(deftest register-and-unregister
  (let ((h (%health-handler)))
    (ok (equal "db" (register-health-check h "db" (constantly nil))))
    (ok (= 503 (first (handle h (%request :get "/healthz")))))
    (register-health-check h "db" (constantly t))
    (ok (= 1 (length (health-checks h :live))) "same name replaces")
    (ok (= 200 (first (handle h (%request :get "/healthz")))))
    (register-health-check h "warm" (constantly nil) :kind :ready)
    (ok (equal '("warm") (mapcar #'car (health-checks h :ready))))
    (ok (= 503 (first (handle h (%request :get "/readyz")))))
    (ok (unregister-health-check h "warm" :kind :ready))
    (ng (unregister-health-check h "warm" :kind :ready))
    (ok (= 200 (first (handle h (%request :get "/readyz")))))
    (ok (signals (register-health-check h "x" (constantly t) :kind :other) 'type-error))
    (ok (signals (register-health-check h "x" 42) 'type-error))))

(deftest run-health-checks-results
  (let ((h (%health-handler :health-checks (list (cons "a" (constantly t))
                                                 (cons "b" (constantly nil))))))
    (multiple-value-bind (passed results) (run-health-checks h :live)
      (ng passed)
      (ok (equal '(("a" t nil) ("b" nil nil)) results)))))

(deftest health-paths
  (let ((*app-calls* 0))
    (let ((h (%health-handler :health-path "/live" :ready-path nil)))
      (ok (= 200 (first (handle h (%request :get "/live")))))
      (ok (= 0 *app-calls*))
      (handle h (%request :get "/readyz"))
      (ok (= 1 *app-calls*) "NIL: not served")
      (handle h (%request :post "/live"))
      (ok (= 2 *app-calls*) "POST reaches the app"))))

(deftest health-and-metrics-together
  (let* ((backend (tel:make-aggregating-telemetry-backend))
         (h (make-handler '(metrics-handler health-handler clack-handler)
                          :app (%app) :metrics-backend backend)))
    (handle h (%request :get "/healthz"))
    (handle h (%request :get "/x"))
    (let ((f (%family backend +duration+)))
      (ok (= 2 (%sample f "http_server_request_duration_seconds_count")) "an outer metrics-handler records /healthz too"))))

(deftest readme-order-does-not-count-probes
  ;; middleware-metrics#2: the README stack, HEALTH-HANDLER outside
  ;; METRICS-HANDLER: probes are answered before the histogram sees them.
  (let* ((backend (tel:make-aggregating-telemetry-backend))
         (h (make-handler '(health-handler metrics-handler error-handler clack-handler)
                          :app (%app) :metrics-backend backend)))
    (ok (= 200 (first (handle h (%request :get "/healthz")))))
    (ok (= 200 (first (handle h (%request :get "/readyz")))))
    (handle h (%request :get "/x"))
    (let ((f (%family backend +duration+)))
      (ok (= 1 (%sample f "http_server_request_duration_seconds_count")) "only /x counted"))
    (ok (%contains (%body (handle h (%request :get "/metrics"))) "http_server_request_duration_seconds")
        "/metrics still served from inside health-handler")))
