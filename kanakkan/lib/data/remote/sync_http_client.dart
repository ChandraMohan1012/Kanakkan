import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;

/// Bounded HTTP client enforcing explicit connect and response deadlines
/// and aborting underlying sockets on timeout (C02).
class BoundedHttpClient extends http.BaseClient {
  final Duration connectTimeout;
  final Duration responseTimeout;
  final HttpClient _inner;

  BoundedHttpClient({
    this.connectTimeout = const Duration(seconds: 10),
    this.responseTimeout = const Duration(seconds: 30),
    HttpClient? inner,
  }) : _inner = inner ?? HttpClient() {
    _inner.connectionTimeout = connectTimeout;
    _inner.idleTimeout = const Duration(seconds: 15);
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    HttpClientRequest? ioReq;
    try {
      ioReq = await _inner
          .openUrl(request.method, request.url)
          .timeout(connectTimeout);
      ioReq.followRedirects = request.followRedirects;
      ioReq.maxRedirects = request.maxRedirects;
      ioReq.persistentConnection = request.persistentConnection;

      request.headers.forEach((name, value) {
        ioReq!.headers.set(name, value);
      });

      final bodyStream = request.finalize();
      await ioReq.addStream(bodyStream).timeout(responseTimeout);

      final ioRes = await ioReq.close().timeout(responseTimeout);

      final headers = <String, String>{};
      ioRes.headers.forEach((name, values) {
        headers[name] = values.join(',');
      });

      final controller = StreamController<List<int>>();
      late final StreamSubscription<List<int>> sub;
      final timer = Timer(responseTimeout, () {
        sub.cancel();
        if (!controller.isClosed) {
          controller.addError(
            TimeoutException('Response body timed out', responseTimeout),
          );
          controller.close();
        }
      });

      sub = ioRes.listen(
        controller.add,
        onError: (Object error, StackTrace stack) {
          timer.cancel();
          if (!controller.isClosed) {
            controller.addError(error, stack);
            controller.close();
          }
        },
        onDone: () {
          timer.cancel();
          if (!controller.isClosed) {
            controller.close();
          }
        },
        cancelOnError: true,
      );

      controller.onCancel = () {
        timer.cancel();
        sub.cancel();
      };

      return http.StreamedResponse(
        controller.stream,
        ioRes.statusCode,
        contentLength: ioRes.contentLength < 0 ? null : ioRes.contentLength,
        request: request,
        headers: headers,
        isRedirect: ioRes.isRedirect,
        persistentConnection: ioRes.persistentConnection,
        reasonPhrase: ioRes.reasonPhrase,
      );
    } on TimeoutException {
      ioReq?.abort();
      rethrow;
    } on SocketException catch (e) {
      ioReq?.abort();
      throw http.ClientException(e.message, request.url);
    }
  }

  @override
  void close() {
    _inner.close(force: true);
    super.close();
  }
}
