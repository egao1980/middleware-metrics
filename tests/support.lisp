;;;; Test support: Clack envs, a fake Clack server side, a virtual clock.

(in-package #:middleware-metrics/tests)

(defun %env (method path &rest headers)
  "A Clack env for METHOD PATH; HEADERS alternate names and values."
  (let ((table (make-hash-table :test 'equal)))
    (loop for (name value) on headers by #'cddr
          do (setf (gethash (string-downcase name) table) value))
    (list :request-method method
          :script-name ""
          :path-info path
          :query-string nil
          :server-name "localhost"
          :server-port 8080
          :remote-addr "127.0.0.1"
          :headers table)))

(defun %request (method path &rest headers)
  (make-instance 'clack-request :env (apply #'%env method path headers)))

(defvar *app-calls* 0 "How many times the terminal app ran.")

(defun %app (&optional (response '(200 (:content-type "text/plain") ("hi"))))
  "A counting Clack app answering RESPONSE (a list, or a function of the env)."
  (lambda (env)
    (incf *app-calls*)
    (if (functionp response) (funcall response env) (copy-list response))))

(defun %clock (&rest readings)
  "A virtual clock giving READINGS in turn, then the last one forever."
  (lambda ()
    (if (cdr readings) (pop readings) (first readings))))

(defun %header (response name)
  "The value of header NAME (STRING-EQUAL) in an immediate RESPONSE, or NIL."
  (loop for (key value) on (second response) by #'cddr
        when (string-equal (string key) (string name))
          return value))

(defun %body (response)
  "The body of an immediate RESPONSE as one string."
  (format nil "~{~A~}" (third response)))

(defun %contains (string part)
  (and (search part string) t))

(defun run-streaming (response)
  "Call the Clack streaming RESPONSE like a server would → the head list."
  (let ((head nil))
    (funcall response
             (lambda (list)
               (setf head list)
               (lambda (data &key start end close)
                 (declare (ignore data start end close))
                 nil)))
    head))

(defun %family (backend name)
  "The METRIC-FAMILY named NAME collected from BACKEND, or NIL."
  (find name (tel:collect-metrics backend) :key #'tel:metric-family-name :test #'string=))

(defun %sample (family name &rest labels)
  "The value of FAMILY's sample NAME whose labels include LABELS (alternating
name value strings), or NIL."
  (loop for s in (tel:metric-family-samples family)
        when (and (string= (tel:metric-sample-name s) name)
                  (loop for (k v) on labels by #'cddr
                        always (equal (cdr (assoc k (tel:metric-sample-labels s)
                                                  :test #'string=))
                                      v)))
          return (tel:metric-sample-value s)))

(defun %sample-labels (family name)
  "The label alists of FAMILY's samples named NAME."
  (loop for s in (tel:metric-family-samples family)
        when (string= (tel:metric-sample-name s) name)
          collect (tel:metric-sample-labels s)))
