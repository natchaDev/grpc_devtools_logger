# grpc_devtools_logger

See every gRPC call your Flutter app makes in its own **Flutter DevTools** tab.
Works in Android Studio, VS Code and DevTools in the browser.

- Method, type (unary / stream), status, start time, duration and timeout
- Requests and responses as JSON, including the messages of a stream
- Request metadata, response headers and trailers
- `GrpcError` code, name and message
- Search, status filters, and **Copy as grpcurl**

Calls made before you open DevTools are kept in memory (the latest 300 by
default), so they show up too.

## Install

```sh
flutter pub add grpc_devtools_logger
```

Add it as a regular dependency, not a dev dependency, because your app code
imports the interceptor.

## Use

Add the interceptor to each client:

```dart
import 'package:grpc_devtools_logger/grpc_devtools_logger.dart';

final logger = DevToolsLoggingInterceptor();

final greeter = GreeterClient(channel, interceptors: [logger]);
final orders = OrderServiceClient(channel, interceptors: [logger]);
```

Then:

1. Run the app in debug mode and open DevTools.
2. Enable the `grpc_devtools_logger` extension when DevTools asks, or from the
   Extensions menu.
3. Open the **grpc_devtools_logger** tab.

To enable the extension for your whole team, commit `devtools_options.yaml` in
the root of your app:

```yaml
extensions:
  - grpc_devtools_logger: true
```

## Options

| Parameter | Default | Meaning |
|---|---|---|
| `enabled` | `true`, except in release builds | Turns logging on or off |
| `redactedMetadataKeys` | `{'authorization', 'cookie'}` | Request metadata keys shown as `***` (case-insensitive) |
| `redactedBodyKeys` | empty | Message fields shown as `***` in requests and responses, at any depth (ignores case and underscores) |
| `redactedRequestBodyKeys` | empty | Same, for requests only |
| `responseError` | none | Finds errors reported inside a successful response (see below) |
| `maxBodyLength` | `32 * 1024` | Longer message bodies are truncated |
| `maxMessagesPerCall` | `50` | How many of the latest messages to keep per stream |
| `typeRegistry` | empty | Pass `TypeRegistry([...])` to decode `google.protobuf.Any` fields |

To keep more calls: `GrpcCallStore.instance.maxCalls = 500;`

### Errors inside responses

Some backends return gRPC status OK and put the error in the message. Pass
`responseError` to show those calls as errors:

```dart
DevToolsLoggingInterceptor(
  redactedBodyKeys: {'accessToken', 'refreshToken'},
  redactedRequestBodyKeys: {'code'}, // e.g. a one-time password
  responseError: (response) {
    final status = response.status;
    return status.code == 0
        ? null
        : GrpcResponseError(code: status.code, message: status.description);
  },
);
```

If the function throws, for example because a message has no `status` field, the
call is treated as a success. It affects only what DevTools shows.

## Privacy

Logged calls stay in the app's memory and go only to the DevTools instance
connected to it. Message bodies are shown in full unless you set
`redactedBodyKeys`. Error messages, response headers and trailers are never
redacted. In release builds the interceptor
is disabled by default and passes calls straight through.

## Limitations

- Metadata added by `metadataProviders` is not shown, because interceptors run
  before the providers.
- Create the interceptor on the main isolate. Otherwise Reload cannot fetch
  earlier calls.
- Earlier calls cannot be fetched while the app is paused at a breakpoint.
