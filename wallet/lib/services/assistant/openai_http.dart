import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

/// One HTTP client for every OpenAI call (speech-to-text, chat, text-to-speech).
///
/// A voice turn makes three or four requests to api.openai.com in a row. With
/// `http.post` each of them opened a new TCP + TLS connection, which costs
/// 0.3–0.8 s on mobile data every time; this client keeps the connection open
/// between them.
class OpenAiHttp {
  OpenAiHttp._();

  /// Idle connections close after this time on our side, well before the
  /// server would drop them, so a request rarely meets a dead connection.
  static const idleTimeout = Duration(seconds: 12);

  static http.Client? _shared;

  /// The kept-alive client. Under HttpOverrides (tests install one per test
  /// to fake dart:io) every call gets a new client instead, so a kept one
  /// never bypasses the override of a later test. The app sets none.
  static http.Client get client {
    if (HttpOverrides.current != null) return IOClient(HttpClient());
    return _shared ??= IOClient(HttpClient()..idleTimeout = idleTimeout);
  }

  /// A failure this fast is a connection the server had already closed, not
  /// a slow or rejected request: it is sent once more on a new connection.
  static const _staleConnectionWindow = Duration(milliseconds: 1500);

  /// Sends a request built by [build]; retries once when the kept-alive
  /// connection turned out to be closed. [build] is called again for the
  /// retry because a request can be sent only once.
  static Future<http.StreamedResponse> send(
    http.BaseRequest Function() build, {
    http.Client? using,
  }) async {
    final c = using ?? client;
    final started = DateTime.now();
    try {
      return await c.send(build());
    } on http.ClientException {
      if (DateTime.now().difference(started) > _staleConnectionWindow) rethrow;
      return c.send(build());
    }
  }

  /// POST with a JSON or text body (see [send] for the retry).
  static Future<http.Response> post(
    Uri url, {
    required Map<String, String> headers,
    required String body,
    http.Client? using,
  }) async {
    final streamed = await send(() {
      final request = http.Request('POST', url)
        ..headers.addAll(headers)
        ..body = body;
      return request;
    }, using: using);
    return http.Response.fromStream(streamed);
  }
}
