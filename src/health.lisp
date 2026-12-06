;;;; middleware-metrics 0.1.0: HEALTH-HANDLER, /healthz and /readyz from
;;;; registered checks. The answer follows the Kubernetes API server's
;;;; verbose health endpoints: one line per check, then the verdict line.
;;;;
;;;; HEALTH-HANDLER (a mixin, subclass of HANDLER)
;;;;
;;;;   Initargs, accessors, defaults:
;;;;     :HEALTH-PATH    HEALTH-HANDLER-PATH        "/healthz"; NIL: not served
;;;;     :READY-PATH     HEALTH-HANDLER-READY-PATH  "/readyz"; NIL: not served
;;;;     :HEALTH-CHECKS  liveness checks, an alist ((name . function) ...)
;;;;     :READY-CHECKS   readiness checks, same shape
;;;;   A check is a string NAME and a FUNCTION of no arguments. It passes when
;;;;   it returns true; it fails when it returns NIL or signals an ERROR (the
;;;;   error is the failure's cause and goes no further: a broken dependency
;;;;   must give a 503, never a debugger). Checks run in registration order.
;;;;
;;;; REGISTER-HEALTH-CHECK handler name function &key (kind :live) → name
;;;;   Adds the check, or replaces the one of that NAME (STRING=) in place.
;;;;   KIND :LIVE or :READY. A wrong KIND, NAME or FUNCTION: TYPE-ERROR.
;;;; UNREGISTER-HEALTH-CHECK handler name &key (kind :live) → true when removed
;;;; HEALTH-CHECKS handler kind → a fresh alist of the checks of KIND
;;;;   Registration may run while requests are served (a lock guards it);
;;;;   a request runs the checks registered when it started.
;;;;
;;;; RUN-HEALTH-CHECKS handler kind → passed-p, results
;;;;   KIND :LIVE runs the liveness checks; :READY runs the liveness checks,
;;;;   then the readiness ones. RESULTS: one (name passed-p cause) per check, in
;;;;   order; CAUSE the ERROR it signalled, or NIL. PASSED-P: every check passed
;;;;   (true with no checks). Each failure SIGNALs HEALTH-CHECK-FAILED (a
;;;;   CONDITION, not an error; readers HEALTH-CHECK-FAILED-NAME, -KIND (the
;;;;   kind the check is registered under) and -CAUSE): a HANDLER-BIND may log
;;;;   it; unhandled, nothing happens.
;;;;
;;;; HANDLE :AROUND on (HEALTH-HANDLER CLACK-REQUEST)
;;;;   A GET or HEAD request for HEALTH-PATH (kind :LIVE, word "healthz") or
;;;;   READY-PATH (kind :READY, word "readyz") is answered here; inner layers
;;;;   do not run. Status 200 when every check passed, else 503; Content-Type
;;;;   "text/plain; charset=utf-8"; Cache-Control: no-store; body one line per
;;;;   check, "[+]NAME ok", "[-]NAME failed" or "[-]NAME failed: CAUSE"
;;;;   (the cause's report), then "WORD check passed" or "WORD check failed".
;;;;   Anything else: (call-next-method). Other request classes pass through.

(in-package #:middleware-metrics)

(define-condition health-check-failed (condition)
  ((name :initarg :name :reader health-check-failed-name
         :documentation "The check's name.")
   (kind :initarg :kind :reader health-check-failed-kind
         :documentation ":LIVE or :READY, the kind the check is registered under.")
   (cause :initarg :cause :initform nil :reader health-check-failed-cause
          :documentation "The ERROR the check signalled, or NIL when it returned NIL."))
  (:report (lambda (c s)
             (format s "Health check ~S failed~@[: ~A~]"
                     (health-check-failed-name c) (health-check-failed-cause c))))
  (:documentation "Signalled (not an error) for each failing health check (file header)."))

(defclass health-handler (handler)
  ((%health-path :initarg :health-path :initform "/healthz" :accessor health-handler-path)
   (%ready-path :initarg :ready-path :initform "/readyz" :accessor health-handler-ready-path)
   (%live-checks :initarg :health-checks :initform nil)
   (%ready-checks :initarg :ready-checks :initform nil)
   (%health-lock :initform (bt2:make-lock :name "middleware-metrics health checks")))
  (:documentation "Mixin serving /healthz and /readyz from registered checks (file header)."))

(deftype %check-kind () '(member :live :ready))

(defun %check-slot (kind)
  (check-type kind %check-kind)
  (ecase kind (:live '%live-checks) (:ready '%ready-checks)))

(defmethod initialize-instance :after ((handler health-handler) &key)
  ;; Fresh conses: registration replaces whole lists, never the caller's.
  (dolist (kind '(:live :ready))
    (let ((slot (%check-slot kind)))
      (setf (slot-value handler slot)
            (loop for (name . function) in (slot-value handler slot)
                  do (check-type name string)
                     (check-type function function)
                  collect (cons name function))))))

(defun health-checks (handler kind)
  "A fresh alist of HANDLER's checks of KIND (file header)."
  (let ((slot (%check-slot kind)))
    (bt2:with-lock-held ((slot-value handler '%health-lock))
      (copy-alist (slot-value handler slot)))))

(defun register-health-check (handler name function &key (kind :live))
  "Add or replace the check NAME of KIND (file header)."
  (check-type name string)
  (check-type function function)
  (let ((slot (%check-slot kind)))
    (bt2:with-lock-held ((slot-value handler '%health-lock))
      (let ((checks (slot-value handler slot)))
        (setf (slot-value handler slot)
              (if (assoc name checks :test #'string=)
                  (loop for entry in checks
                        collect (if (string= (car entry) name) (cons name function) entry))
                  (append checks (list (cons name function))))))))
  name)

(defun unregister-health-check (handler name &key (kind :live))
  "Remove the check NAME of KIND; true when it was there (file header)."
  (let ((slot (%check-slot kind)))
    (bt2:with-lock-held ((slot-value handler '%health-lock))
      (let ((checks (slot-value handler slot)))
        (when (assoc name checks :test #'string=)
          (setf (slot-value handler slot)
                (remove name checks :key #'car :test #'string=))
          t)))))

(defun %run-check (name function kind)
  "→ (name passed-p cause). A check's ERROR is its failure (file header)."
  (multiple-value-bind (passed cause)
      (handler-case (values (and (funcall function) t) nil)
        (error (c) (values nil c)))
    (unless passed
      (signal 'health-check-failed :name name :kind kind :cause cause))
    (list name passed cause)))

(defun run-health-checks (handler kind)
  "Run the checks for KIND → passed-p, results (file header)."
  (check-type kind %check-kind)
  (let* ((live (health-checks handler :live))
         (ready (and (eq kind :ready) (health-checks handler :ready)))
         (results (append (loop for (name . function) in live
                                collect (%run-check name function :live))
                          (loop for (name . function) in ready
                                collect (%run-check name function :ready)))))
    (values (every #'second results) results)))

(defun %health-response (handler kind word)
  (multiple-value-bind (passed results) (run-health-checks handler kind)
    (%text-response (if passed 200 503) "text/plain; charset=utf-8"
                    (with-output-to-string (s)
                      (loop for (name ok cause) in results
                            do (format s "[~:[-~;+~]]~A ~:[failed~@[: ~A~]~;ok~*~]~%"
                                       ok name ok cause))
                      (format s "~A check ~:[failed~;passed~]~%" word passed)))))

(defmethod handle :around ((handler health-handler) (request clack-request))
  "Answer HEALTH-PATH and READY-PATH (file header)."
  (cond ((%endpoint-request-p request (health-handler-path handler))
         (%health-response handler :live "healthz"))
        ((%endpoint-request-p request (health-handler-ready-path handler))
         (%health-response handler :ready "readyz"))
        (t (call-next-method))))
