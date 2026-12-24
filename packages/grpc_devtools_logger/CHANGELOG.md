## 0.2.1

- Add a runnable example.
- Require `grpc` 3.2.2 or later, because the package does not compile with 3.2.1.

## 0.2.0

- `redactedBodyKeys` and `redactedRequestBodyKeys` hide sensitive message
  fields, such as tokens and one-time codes, at any depth.
- `responseError` marks a call as an error when the backend reports a failure
  inside a successful gRPC response.

## 0.1.0

First public release.

- `DevToolsLoggingInterceptor` logs unary and streaming calls to a DevTools tab.
- Call table with search, status filters, keyboard navigation and a resizable
  Headers / Request / Response view.
- Pretty (collapsible tree) and Raw JSON viewer, and "Copy as grpcurl".
- Events are batched and are sent only while the extension tab is open.
