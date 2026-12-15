import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../Logger.dart';
import '../../WeebVerseBridge.dart';

class JavaBridgeServer {
  final Future<dynamic> Function(String, Map<String, dynamic>) handler;

  HttpServer? _server;

  JavaBridgeServer(this.handler);

  static JavaBridgeServer? _shared;
  static Future<void>? _sharedStarting;
  static Future<String?> Function(String url)? _externalCookieGetter;
  static Future<void> Function(String url, List<String> setCookieHeaders)?
      _externalCookieSetter;

  static void configureCookieCallbacks({
    Future<String?> Function(String url)? getCookies,
    Future<void> Function(String url, List<String> setCookieHeaders)? setCookies,
  }) {
    if (getCookies != null) _externalCookieGetter = getCookies;
    if (setCookies != null) _externalCookieSetter = setCookies;
  }

  static String? _parentDomain(String host) {
    final parts = host.split('.');
    if (parts.length <= 2) return null;
    return parts.sublist(parts.length - 2).join('.');
  }

  static String _mergeCookieHeader(String? existing, List<String> setCookies) {
    final map = <String, String>{};
    void addPair(String raw) {
      final trimmed = raw.trim();
      final eq = trimmed.indexOf('=');
      if (eq <= 0) return;
      final k = trimmed.substring(0, eq).trim();
      final v = trimmed.substring(eq + 1).trim();
      if (k.isNotEmpty) map[k] = v;
    }

    if (existing != null && existing.isNotEmpty) {
      for (final p in existing.split(';')) {
        addPair(p);
      }
    }
    for (final header in setCookies) {
      final firstPart = header.split(';').first;
      addPair(firstPart);
    }
    return map.entries.map((e) => '${e.key}=${e.value}').join('; ');
  }

  static Future<void> ensureSharedStarted({int port = 4567}) async {
    if (_shared?._server != null) return;
    if (_sharedStarting != null) {
      await _sharedStarting;
      return;
    }
    final completer = Completer<void>();
    _sharedStarting = completer.future;
    try {
      final server = JavaBridgeServer((method, args) async {
        switch (method) {
          case 'getCookies':
            final url = args['url']?.toString() ?? '';
            final uri = Uri.tryParse(url);
            final host = uri?.host.toLowerCase() ?? '';
            final parent = _parentDomain(host);
            final fromExternal =
                _externalCookieGetter != null ? await _externalCookieGetter!(url) : null;
            final fromMap = WeebVerseRuntimeBridge.cookiesMap[host] ??
                (parent != null ? WeebVerseRuntimeBridge.cookiesMap[parent] : null);
            if (fromExternal != null && fromExternal.isNotEmpty) {
              if (fromMap != null && fromMap.isNotEmpty) {
                return _mergeCookieHeader(
                  fromExternal,
                  fromMap.split(';').map((s) => s.trim()).toList(),
                );
              }
              return fromExternal;
            }
            return fromMap ?? '';

          case 'setCookies':
            final url = args['url']?.toString() ?? '';
            final rawCookies = args['cookies'];
            final headers = <String>[
              if (rawCookies is List)
                ...rawCookies.map((e) => e.toString())
              else if (rawCookies is String && rawCookies.isNotEmpty)
                rawCookies,
            ];
            if (headers.isNotEmpty) {
              final uri = Uri.tryParse(url);
              final host = uri?.host.toLowerCase() ?? '';
              if (host.isNotEmpty) {
                final merged = _mergeCookieHeader(
                  WeebVerseRuntimeBridge.cookiesMap[host],
                  headers,
                );
                if (merged.isNotEmpty) {
                  WeebVerseRuntimeBridge.cookiesMap[host] = merged;
                  final parent = _parentDomain(host);
                  if (parent != null) {
                    WeebVerseRuntimeBridge.cookiesMap[parent] = _mergeCookieHeader(
                      WeebVerseRuntimeBridge.cookiesMap[parent],
                      headers,
                    );
                  }
                }
              }
              if (_externalCookieSetter != null) {
                await _externalCookieSetter!(url, headers);
              }
            }
            return true;

          case 'logger':
            final msg = args['message']?.toString() ?? '';
            if (msg.isNotEmpty) {
              Logger.log(msg);
            }
            return true;

          default:
            return null;
        }
      });
      await server.start(port: port);
      _shared = server;
    } catch (e) {
      Logger.log('JavaBridgeServer failed to start on port $port: $e');
    } finally {
      if (!completer.isCompleted) completer.complete();
      _sharedStarting = null;
    }
  }

  int? get port => _server?.port;

  Future<void> start({int port = 4567}) async {
    try {
      _server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    } on SocketException {
      // Port already bound (e.g. another instance in same process/session)
      return;
    }

    _server!.listen((request) async {
      try {
        final body = await const Utf8Decoder(
          allowMalformed: true,
        ).bind(request).join();

        final json = jsonDecode(body) as Map<String, dynamic>;

        final method = json["method"] as String;

        final args = (json["args"] as Map?)?.cast<String, dynamic>() ?? {};

        final result = await handler(method, args);

        request.response.headers.contentType = ContentType.json;

        request.response.write(jsonEncode({"success": true, "result": result}));
      } catch (e, st) {
        request.response.statusCode = 500;

        request.response.write(
          jsonEncode({
            "success": false,
            "error": e.toString(),
            "stack": st.toString(),
          }),
        );
      }

      await request.response.close();
    });
  }

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
    if (_shared == this) {
      _shared = null;
    }
  }
}
