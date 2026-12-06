# middleware-metrics

Metrics and health endpoints for [middleware-protocol](https://github.com/egao1980/middleware-protocol) handlers.

- `metrics-handler` records each request's duration into a [telemetry-protocol](https://github.com/egao1980/telemetry-protocol) aggregating backend and serves it at `/metrics` (Prometheus text 0.0.4, or OpenMetrics 1.0.0 when the `Accept` header asks). The exposition is telemetry-protocol's `render-prometheus`.
- One histogram, `http.server.request.duration` (OTel HTTP conventions), exposed as `http_server_request_duration_seconds` with labels `http_request_method`, `http_response_status_code` and `http_route`. Its `_count` is the request count.
- The route label comes from the request property `:route` (a router sets it to the matched template) or a `:metrics-route` function. The raw path is never a label by default: one series per path grows without bound.
- The backend defaults to telemetry-protocol's `*telemetry-backend*` when it aggregates (`use-aggregating-telemetry`), so the app's own instruments show up on `/metrics` too.
- `health-handler` serves `/healthz` (liveness checks) and `/readyz` (liveness, then readiness checks): 200 or 503, one `[+]name ok` / `[-]name failed: reason` line per check, Kubernetes style. A check is a function of no arguments; NIL or an error is a failure, and each failure signals `health-check-failed` for logging.
- Package `middleware-metrics`, nickname `stack-middleware-metrics`. The file headers of `src/metrics.lisp` and `src/health.lisp` are the specification. Clack requests only (needs [middleware-backend-clack](https://github.com/egao1980/middleware-backend-clack)); others pass through.

```lisp
(asdf:load-system "middleware-metrics")

(stack-telemetry:use-aggregating-telemetry)

(defvar *app*
  (stack-middleware:make-handler '(stack-middleware-metrics:health-handler
                                   stack-middleware-metrics:metrics-handler
                                   stack-middleware:error-handler
                                   stack-middleware-clack:clack-handler)
                                 :app #'my-clack-app
                                 :ready-checks (list (cons "db" #'db-reachable-p))))

(stack-middleware-metrics:register-health-check *app* "disk" #'disk-ok-p)

(stack-middleware-clack:clack-app *app*)
;; GET /metrics → http_server_request_duration_seconds_bucket{...}
;; GET /readyz  → [+]disk ok / [+]db ok / readyz check passed
```

Put `health-handler` outside `metrics-handler` so liveness and readiness probes stay out of the request metrics, and `metrics-handler` outside `error-handler` so mapped errors (500s) are counted.

```sh
cl-repo test --system middleware-metrics
```

## Changes

- 0.1.1: README example puts `health-handler` outside `metrics-handler`, so probes are not counted (#2).
- 0.1.0: `metrics-handler` and `health-handler` ([middleware-protocol#7](https://github.com/egao1980/middleware-protocol/issues/7)).

## License

MIT, see [LICENSE](LICENSE).
