// Starts a small gRPC server, then calls it every two seconds through a client
// that logs to DevTools.
//
// Run it with `dart run --observe example/main.dart`, open the DevTools link it
// prints, and enable the grpc_devtools_logger extension.
import 'dart:io';

import 'package:grpc/grpc.dart';
import 'package:grpc_devtools_logger/grpc_devtools_logger.dart';
import 'package:protobuf/well_known_types/google/protobuf/wrappers.pb.dart';

Future<void> main() async {
  final server = Server.create(services: [GreeterService()]);
  await server.serve(address: InternetAddress.loopbackIPv4, port: 0);

  final channel = ClientChannel(
    InternetAddress.loopbackIPv4.address,
    port: server.port!,
    options: const ChannelOptions(credentials: ChannelCredentials.insecure()),
  );

  // Add the interceptor to each client. This is all your app needs.
  final client = GreeterClient(
    channel,
    interceptors: [DevToolsLoggingInterceptor()],
  );

  for (var i = 1;; i++) {
    final reply = await client.sayHello(StringValue(value: 'call $i'));
    print(reply.value);
    await Future<void>.delayed(const Duration(seconds: 2));
  }
}

// In a real app, protoc generates the two classes below from your .proto file.

class GreeterClient extends Client {
  GreeterClient(super.channel, {super.interceptors});

  static final _sayHello = ClientMethod<StringValue, StringValue>(
    '/example.Greeter/SayHello',
    (request) => request.writeToBuffer(),
    StringValue.fromBuffer,
  );

  ResponseFuture<StringValue> sayHello(StringValue request) =>
      $createUnaryCall(_sayHello, request);
}

class GreeterService extends Service {
  GreeterService() {
    $addMethod(ServiceMethod<StringValue, StringValue>(
      'SayHello',
      (ServiceCall call, Future<StringValue> request) async =>
          StringValue(value: 'Hello, ${(await request).value}!'),
      false,
      false,
      StringValue.fromBuffer,
      (StringValue reply) => reply.writeToBuffer(),
    ));
  }

  @override
  String get $name => 'example.Greeter';
}
