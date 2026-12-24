import 'dart:async';
import 'dart:convert';

import 'package:grpc/grpc.dart';
import 'package:grpc_devtools_logger/grpc_devtools_logger.dart';
import 'package:grpc_devtools_logger/src/call_store.dart';
import 'package:protobuf/protobuf.dart';
import 'package:protobuf/well_known_types/google/protobuf/any.pb.dart';
import 'package:protobuf/well_known_types/google/protobuf/struct.pb.dart';
import 'package:protobuf/well_known_types/google/protobuf/wrappers.pb.dart';
import 'package:test/test.dart';

/// A tiny echo service built from well-known types, so no protoc is needed.
class EchoService extends Service {
  EchoService() {
    $addMethod(ServiceMethod<StringValue, StringValue>(
      'Unary',
      (ServiceCall call, Future<StringValue> req) async {
        final r = await req;
        if (r.value == 'fail') {
          throw GrpcError.notFound('no such thing');
        }
        call.headers!['x-server'] = 'echo';
        call.trailers!['x-trailer'] = 'done';
        return StringValue(value: 'hello ${r.value}');
      },
      false,
      false,
      StringValue.fromBuffer,
      (StringValue v) => v.writeToBuffer(),
    ));
    $addMethod(ServiceMethod<StringValue, StringValue>(
      'ServerStream',
      (ServiceCall call, Future<StringValue> req) async* {
        final r = await req;
        for (var i = 0; i < 3; i++) {
          yield StringValue(value: '${r.value} $i');
        }
      },
      false,
      true,
      StringValue.fromBuffer,
      (StringValue v) => v.writeToBuffer(),
    ));
    $addMethod(ServiceMethod<StringValue, StringValue>(
      'Bidi',
      (ServiceCall call, Stream<StringValue> reqs) =>
          reqs.map((r) => StringValue(value: r.value.toUpperCase())),
      true,
      true,
      StringValue.fromBuffer,
      (StringValue v) => v.writeToBuffer(),
    ));
    $addMethod(ServiceMethod<Struct, Struct>(
      'Mirror',
      (ServiceCall call, Stream<Struct> reqs) => reqs,
      true,
      true,
      Struct.fromBuffer,
      (Struct v) => v.writeToBuffer(),
    ));
    $addMethod(ServiceMethod<StringValue, StringValue>(
      'Forever',
      (ServiceCall call, Future<StringValue> req) async* {
        await req;
        while (true) {
          yield StringValue(value: 'tick');
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      },
      false,
      true,
      StringValue.fromBuffer,
      (StringValue v) => v.writeToBuffer(),
    ));
  }

  @override
  String get $name => 'test.Echo';
}

ClientMethod<StringValue, StringValue> _m(String name) =>
    ClientMethod<StringValue, StringValue>(
      '/test.Echo/$name',
      (v) => v.writeToBuffer(),
      StringValue.fromBuffer,
    );

class EchoClient extends Client {
  EchoClient(super.channel, {super.interceptors});

  ResponseFuture<StringValue> unary(StringValue r, {CallOptions? options}) =>
      $createUnaryCall(_m('Unary'), r, options: options);

  ResponseStream<StringValue> serverStream(StringValue r) =>
      $createStreamingCall(_m('ServerStream'), Stream.value(r));

  ResponseStream<StringValue> bidi(Stream<StringValue> r) =>
      $createStreamingCall(_m('Bidi'), r);

  /// Sends each struct back unchanged.
  ResponseStream<Struct> mirror(List<Struct> r) => $createStreamingCall(
      ClientMethod<Struct, Struct>(
          '/test.Echo/Mirror', (v) => v.writeToBuffer(), Struct.fromBuffer),
      Stream.fromIterable(r));

  ResponseStream<StringValue> forever(StringValue r) =>
      $createStreamingCall(_m('Forever'), Stream.value(r));
}

void main() {
  late Server server;
  late ClientChannel channel;
  late EchoClient client;

  setUpAll(() async {
    server = Server.create(services: [EchoService()]);
    await server.serve(port: 0);
    channel = ClientChannel(
      'localhost',
      port: server.port!,
      options: const ChannelOptions(credentials: ChannelCredentials.insecure()),
    );
    client = EchoClient(channel, interceptors: [
      DevToolsLoggingInterceptor(enabled: true),
    ]);
  });

  tearDownAll(() async {
    await channel.shutdown();
    await server.shutdown();
  });

  GrpcCallRecord last() => GrpcCallStore.instance.calls.last;

  /// Headers/trailers/status are recorded asynchronously; let them settle.
  Future<void> settle() =>
      Future<void>.delayed(const Duration(milliseconds: 50));

  test('unary success records request, response, metadata', () async {
    final res = await client.unary(
      StringValue(value: 'world'),
      options: CallOptions(
        metadata: {'authorization': 'Bearer secret', 'x-req': '1'},
        timeout: const Duration(seconds: 5),
      ),
    );
    expect(res.value, 'hello world');
    await settle();

    final c = last();
    expect(c.method, '/test.Echo/Unary');
    expect(c.kind, GrpcCallKind.unary);
    expect(c.status, GrpcCallStatus.success);
    expect(c.durationMs, isNotNull);
    expect(c.timeoutMs, 5000);
    expect(c.requestMetadata['authorization'], '***');
    expect(c.requestMetadata['x-req'], '1');
    expect(jsonDecode(c.requests.single.body), 'world');
    expect(jsonDecode(c.responses.single.body), 'hello world');
    expect(c.responseHeaders?['x-server'], 'echo');
    expect(c.responseTrailers?['x-trailer'], 'done');
  });

  test('unary error records GrpcError code', () async {
    await expectLater(
      client.unary(StringValue(value: 'fail')),
      throwsA(isA<GrpcError>()),
    );
    await settle();
    final c = last();
    expect(c.status, GrpcCallStatus.error);
    expect(c.errorCode, StatusCode.notFound);
    expect(c.errorCodeName, 'NOT_FOUND');
    expect(c.errorMessage, 'no such thing');
  });

  test('server streaming records every response', () async {
    final values = await client
        .serverStream(StringValue(value: 'n'))
        .map((v) => v.value)
        .toList();
    expect(values, ['n 0', 'n 1', 'n 2']);
    await settle();
    final c = last();
    expect(c.kind, GrpcCallKind.streaming);
    expect(c.status, GrpcCallStatus.success);
    expect(c.responses.map((m) => jsonDecode(m.body)), ['n 0', 'n 1', 'n 2']);
  });

  test('bidi streaming records requests and responses', () async {
    final values = await client
        .bidi(Stream.fromIterable(
            [StringValue(value: 'a'), StringValue(value: 'b')]))
        .map((v) => v.value)
        .toList();
    expect(values, ['A', 'B']);
    await settle();
    final c = last();
    expect(c.requests.map((m) => jsonDecode(m.body)), ['a', 'b']);
    expect(c.responses.map((m) => jsonDecode(m.body)), ['A', 'B']);
    expect(c.status, GrpcCallStatus.success);
  });

  test('cancelling a stream marks the call cancelled', () async {
    final first = await client.forever(StringValue(value: 'x')).first;
    expect(first.value, 'tick');
    await settle();
    expect(last().status, GrpcCallStatus.cancelled);
  });

  test('records survive a JSON round trip (what DevTools receives)', () {
    for (final c in GrpcCallStore.instance.calls) {
      final copy = GrpcCallRecord.fromJson(
          jsonDecode(jsonEncode(c.toJson())) as Map<String, Object?>);
      expect(copy.toJson(), c.toJson());
    }
  });

  test('disabled interceptor records nothing', () async {
    final before = GrpcCallStore.instance.calls.length;
    final quiet = EchoClient(channel,
        interceptors: [DevToolsLoggingInterceptor(enabled: false)]);
    await quiet.unary(StringValue(value: 'shh'));
    expect(GrpcCallStore.instance.calls.length, before);
  });

  test('stream deltas carry only new messages and merge back', () async {
    await client.serverStream(StringValue(value: 'd')).toList();
    await settle();
    final c = last();
    expect(c.responses.map((m) => m.index), [0, 1, 2]);

    // The extension had the call up to the first response...
    final before = GrpcCallRecord.fromJson(jsonDecode(jsonEncode(c.toDeltaJson(
        requestsFrom: 0, responsesFrom: 0)
      ..['responses'] = [c.responses.first.toJson()])) as Map<String, Object?>);
    // ...then receives one delta with the rest.
    final deltaJson = c.toDeltaJson(requestsFrom: 1, responsesFrom: 1);
    expect(deltaJson['requests'], isEmpty);
    expect((deltaJson['responses'] as List).length, 2);
    expect(deltaJson['delta'], true);

    final merged = GrpcCallRecord.mergeDelta(
        before,
        GrpcCallRecord.fromJson(
            jsonDecode(jsonEncode(deltaJson)) as Map<String, Object?>));
    expect(merged.toJson(), c.toJson());
  });

  test('message bodies are compact JSON', () async {
    await client.unary(StringValue(value: 'c'));
    await settle();
    expect(last().responses.single.body, '"hello c"');
  });

  Struct struct(Map<String, Object?> json) =>
      Struct()..mergeFromProto3Json(json);

  test('body keys are redacted at any depth, request-only keys in requests',
      () async {
    final c = EchoClient(channel, interceptors: [
      DevToolsLoggingInterceptor(
        enabled: true,
        redactedBodyKeys: {'access_token'},
        redactedRequestBodyKeys: {'code'},
      ),
    ]);
    final sent = struct({
      'code': '123456',
      'phone': '081',
      'items': [
        {
          'accessToken': 'secret',
          'n': 1,
        }
      ],
    });
    final got = await c.mirror([sent]).toList();
    expect(got.single, sent, reason: 'the real call is untouched');
    await settle();
    expect(jsonDecode(last().requests.single.body), {
      'code': '***',
      'phone': '081',
      'items': [
        {'accessToken': '***', 'n': 1}
      ],
    });
    expect(jsonDecode(last().responses.single.body), {
      'code': '123456',
      'phone': '081',
      'items': [
        {'accessToken': '***', 'n': 1}
      ],
    });
  });

  test('redaction happens before truncation and never falls back to raw text',
      () {
    GrpcMessageEncoder encoder(Set<String> keys, [int max = 1000]) =>
        GrpcMessageEncoder(
          maxBodyLength: max,
          typeRegistry: const TypeRegistry.empty(),
          redactedKeys: keys,
        );
    final cut =
        encoder({'token'}, 14).encode(struct({'token': 'secret-value'}));
    expect(cut.truncated, isTrue);
    expect(cut.body, isNot(contains('secret')));

    final unknown = Any.pack(StringValue(value: 'secret'));
    expect(encoder({}).encode(unknown).body, contains('type.googleapis.com'));
    final hidden = encoder({'token'}).encode(unknown).body;
    expect(hidden, startsWith('Hidden:'));
    expect(hidden, isNot(contains('type.googleapis.com')));
  });

  test('responseError marks the call as an error without changing it',
      () async {
    final c = EchoClient(channel, interceptors: [
      DevToolsLoggingInterceptor(
        enabled: true,
        responseError: (response) {
          final code =
              response.fields['status'].structValue.fields['code'].numberValue;
          return code == 0
              ? null
              : GrpcResponseError(code: code.toInt(), message: 'bad otp');
        },
      ),
    ]);
    Struct withCode(int code) => struct({
          'status': {'code': code}
        });

    expect(await c.mirror([withCode(4103)]).toList(), hasLength(1));
    await settle();
    expect(last().status, GrpcCallStatus.error);
    expect(last().errorCode, 4103);
    expect(last().errorMessage, 'bad otp');

    await c.mirror([withCode(0)]).toList();
    await settle();
    expect(last().status, GrpcCallStatus.success);

    // A later success does not hide an earlier error in the same stream.
    await c.mirror([withCode(4103), withCode(0)]).toList();
    await settle();
    expect(last().status, GrpcCallStatus.error);
    expect(last().responses, hasLength(2));

    // StringValue has no `fields`: the resolver throws, the call is fine.
    expect((await c.unary(StringValue(value: 'x'))).value, 'hello x');
    await settle();
    expect(last().status, GrpcCallStatus.success);
  });

  test('live events start only after the extension pings', () async {
    final store = GrpcCallStore.instance;
    expect(store.hasListener, isFalse);
    expect(store.ping(), isTrue, reason: 'first ping asks for a resync');
    expect(store.ping(), isFalse);
    expect(store.hasListener, isTrue);

    store.flushDelay = const Duration(milliseconds: 10);
    await client.unary(StringValue(value: 'live'));
    await settle();
    // Batched changes were flushed (the timer fired and emptied the queue).
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(store.snapshotForListener().last['method'], '/test.Echo/Unary');
  });
}
