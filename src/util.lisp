;;;; Helpers shared by metrics.lisp and health.lisp: Clack env readers and the
;;;; endpoint answer.

(in-package #:middleware-metrics)

(defun %env-value (request key)
  "KEY's value in REQUEST's Clack env."
  (getf (clack-request-env request) key))

(defun %request-header (request name)
  "The value of header NAME (lowercase) in REQUEST's env, or NIL."
  (let ((table (%env-value request :headers)))
    (and (hash-table-p table) (values (gethash name table)))))

(defun %method-name (request)
  "The request method as an uppercase string, or NIL."
  (let ((method (%env-value request :request-method)))
    (and (typep method '(or string symbol))
         (string-upcase (string method)))))

(defun %endpoint-request-p (request path)
  "True for a GET or HEAD request whose path is PATH (a string; NIL never matches)."
  (and (stringp path)
       (member (%method-name request) '("GET" "HEAD") :test #'equal)
       (equal (%env-value request :path-info) path)))

(defun %text-response (status content-type body)
  "An immediate Clack response: STATUS, CONTENT-TYPE, no-store, BODY (a string)."
  (list status
        (list :content-type content-type :cache-control "no-store")
        (list body)))
