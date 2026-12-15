import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:weebverse_extension_bridge/WeebVerseBridge.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart'
    hide CookieManager;
import 'package:get/get.dart';
import 'package:http/http.dart' as http;
import 'package:rhttp/rhttp.dart';

import '../Preferences/PrefManager.dart';
import 'CookieManager.dart';
import 'DnsManager.dart';
import 'LogInterceptor.dart';

class NetworkManager extends GetxController {
  String _userAgent = _buildUserAgent();
  RhttpClient? _client;
  late final _DelegatingHttpClient _delegatingClient = _DelegatingHttpClient(
    this,
  );
  bool _clientDisposed = false;

  String get userAgent => _userAgent;

  RhttpClient get client {
    if (_clientDisposed || _client == null) {
      _initClient();
    }
    return _client!;
  }

  http.Client get compatibleClient => _delegatingClient;

  @override
  void onInit() {
    _initClient();
    super.onInit();
  }

  Future<void> initUserAgent() async {
    try {
      if (Platform.isAndroid || Platform.isIOS) {
        final ua = await InAppWebViewController.getDefaultUserAgent();
        if (ua.isNotEmpty) {
          updateUserAgent(ua);
        }
      }
    } catch (e) {
      debugPrint('Failed to get WebView default user-agent: $e');
    }
  }

  void updateUserAgent(String ua) {
    if (ua.isEmpty) return;
    final changed = _userAgent != ua;
    _userAgent = ua;
    WeebVerseRuntimeBridge.userAgentMap[''] = ua;
    unawaited(WeebVerseRuntimeBridge.setUserAgent('', ua));
    if (changed) {
      final oldClient = _client;
      _delegatingClient.invalidate();
      _initClient();
      if (oldClient != null) {
        try {
          oldClient.dispose();
        } catch (_) {}
      }
    }
  }

  final cookieManager = CookieManager();
  RhttpClient _initClient() {
    try {
      final useDoh = loadCustomData<bool>('enableDoh', defaultValue: false) == true;
      final dns = DohProvider.cloudflare.url;

      var interceptors = [LogInterceptor(), cookieManager];

      var clientSettings = ClientSettings(
        userAgent: _userAgent,
        throwOnStatusCode: false,
        tlsSettings: const TlsSettings(
          rootCertSource: RootCertSource.webpki,
          verifyCertificates: false,
        ),
        timeoutSettings: const TimeoutSettings(
          connectTimeout: Duration(seconds: 15),
          timeout: Duration(seconds: 30),
        ),
        dnsSettings: useDoh
            ? DnsSettings.dynamic(
                resolver: (host) async {
                  try {
                    return await DnsManager.resolveWithDoh(host, dns);
                  } catch (e) {
                    debugPrint('DoH failed for $host → fallback');

                    try {
                      final res = await InternetAddress.lookup(host);

                      return res.map((e) => e.address).toList();
                    } catch (e) {
                      debugPrint('Fallback DNS failed for $host');
                      return [];
                    }
                  }
                },
              )
            : null,
      );

      _clientDisposed = false;
      _client = RhttpClient.createSync(
        interceptors: interceptors,
        settings: clientSettings,
      );

      return _client!;
    } catch (_) {
      rethrow;
    }
  }

  /// Performs a GET request.
  /// [url]: The URL to send the GET request to.
  /// [query]: Optional query parameters to include in the request.
  /// [headers]: Optional headers to include in the request.
  /// [cancelToken]: Optional token to cancel the request.
  /// Returns a [NetworkResponse] containing the response data.
  Future<NetworkResponse<dynamic>> get(
    String url, {
    Map<String, String>? query,
    Map<String, String>? headers,
    CancelToken? cancelToken,
  }) async {
    final res = await client.get(
      url,
      query: query,
      headers: _mapHeaders(headers),
      cancelToken: cancelToken,
    );

    return _wrap(res);
  }

  /// Performs a POST request.
  /// [url]: The URL to send the POST request to.
  /// [data]: Optional data to include in the request body.
  /// [query]: Optional query parameters to include in the request.
  /// [headers]: Optional headers to include in the request.
  /// [cancelToken]: Optional token to cancel the request.
  /// Returns a [NetworkResponse] containing the response data.
  Future<NetworkResponse<dynamic>> post(
    String url, {
    Object? data,
    Map<String, String>? query,
    Map<String, String>? headers,
    CancelToken? cancelToken,
  }) async {
    final res = await client.post(
      url,
      query: query,
      headers: _mapHeaders(headers),
      body: _mapBody(data),
      cancelToken: cancelToken,
    );

    return _wrap(res);
  }

  /// Performs a HEAD request.
  /// [url]: The URL to send the HEAD request to.
  /// [query]: Optional query parameters to include in the request.
  /// [headers]: Optional headers to include in the request.
  /// [cancelToken]: Optional token to cancel the request.
  /// Returns a [NetworkResponse] containing the response data.
  Future<NetworkResponse<void>> head(
    String url, {
    Map<String, String>? query,
    Map<String, String>? headers,
    CancelToken? cancelToken,
  }) async {
    final res = await client.request(
      method: HttpMethod.head,
      url: url,
      query: query,
      headers: _mapHeaders(headers),
      cancelToken: cancelToken,
      expectBody: HttpExpectBody.text,
    );

    return NetworkResponse<void>(
      statusCode: res.statusCode,
      statusMessage: _statusMessages[res.statusCode],
      data: null,
      headers: res.headerMapList,
    );
  }

  /// Downloads a file from the specified URL and saves it to the given path.
  /// [url]: The URL of the file to download.
  /// [savePath]: The local path to save the downloaded file.
  /// [onProgress]: Optional callback to report download progress.
  /// [cancelToken]: Optional token to cancel the download.
  /// Returns a [Future] that completes when the download is finished.
  Future<void> download(
    String url,
    String savePath, {
    Map<String, String>? query,
    Map<String, String>? headers,
    CancelToken? cancelToken,
    void Function(int received, int total)? onProgress,
  }) async {
    final res = await client.getStream(
      url,
      cancelToken: cancelToken,
      headers: _mapHeaders(headers),
      query: query,
    );

    final file = File(savePath);
    final sink = file.openWrite();

    final total = int.tryParse(res.headerMap['content-length'] ?? '') ?? -1;

    int received = 0;

    try {
      await for (final chunk in res.body) {
        received += chunk.length;
        sink.add(chunk);
        onProgress?.call(received, total);
      }
    } finally {
      await sink.close();
    }
  }

  NetworkResponse<dynamic> _wrap(HttpTextResponse res) {
    final data = _decodeIfJson(res.body, res.headerMapList);

    return NetworkResponse(
      statusCode: res.statusCode,
      statusMessage: _statusMessages[res.statusCode],
      data: data,
      headers: res.headerMapList,
      rawBytes: utf8.encode(res.body),
    );
  }

  static dynamic _decodeIfJson(String body, Map<String, List<String>> headers) {
    final contentType = headers['content-type']?.first;
    if (contentType?.contains('application/json') == true) {
      return jsonDecode(body);
    }
    return body;
  }

  static HttpHeaders? _mapHeaders(Map<String, String>? headers) =>
      headers == null ? null : HttpHeaders.rawMap(headers);

  static HttpBody? _mapBody(Object? data) {
    if (data == null) return null;
    if (data is HttpBody) return data;
    if (data is String) return HttpBody.text(data);
    if (data is Map || data is List) return HttpBody.json(data);
    return HttpBody.text(data.toString());
  }

  CancelToken newCancelToken() => CancelToken();

  bool isCancelError(Object e) => e is RhttpCancelException;

  static const _statusMessages = {
    200: 'OK',
    201: 'Created',
    204: 'No Content',
    400: 'Bad Request',
    401: 'Unauthorized',
    403: 'Forbidden',
    404: 'Not Found',
    500: 'Internal Server Error',
  };

  static String _buildUserAgent() {
    return Platform.isAndroid
        ? "Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36"
        : "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36";
  }

  @override
  void onClose() {
    _clientDisposed = true;
    _delegatingClient.invalidate();
    try {
      _client?.dispose();
    } catch (_) {}
    _client = null;
    super.onClose();
  }
}

/// Non-closing delegating [http.Client] backed by [NetworkManager.client].
/// Ignores [close] calls from extension callers so the shared [RhttpClient] is
/// never disposed out from under concurrent requests, and transparently recreates
/// the underlying client if it was ever disposed.
class _DelegatingHttpClient extends http.BaseClient {
  final NetworkManager _manager;
  RhttpCompatibleClient? _inner;

  _DelegatingHttpClient(this._manager);

  RhttpCompatibleClient _getOrCreate() {
    if (_manager._clientDisposed) {
      _inner = null;
      _manager._initClient();
    }
    return _inner ??= RhttpCompatibleClient.of(_manager.client);
  }

  void invalidate() {
    _inner = null;
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    try {
      return await _getOrCreate().send(request);
    } catch (e) {
      final msg = e.toString();
      if (msg.contains('Disposed') || msg.contains('disposed')) {
        _inner = null;
        _manager._clientDisposed = true;
        _manager._initClient();
        final retryReq = _cloneRequestIfNeeded(request);
        return await _getOrCreate().send(retryReq);
      }
      rethrow;
    }
  }

  http.BaseRequest _cloneRequestIfNeeded(http.BaseRequest request) {
    if (!request.finalized) return request;
    if (request is http.Request) {
      final copy = http.Request(request.method, request.url)
        ..headers.addAll(request.headers)
        ..followRedirects = request.followRedirects
        ..maxRedirects = request.maxRedirects
        ..persistentConnection = request.persistentConnection
        ..bodyBytes = request.bodyBytes;
      return copy;
    }
    return request;
  }

  @override
  void close() {
    // Intentionally a no-op: shared NetworkManager client lifecycle is app-scoped.
  }
}

class NetworkResponse<T> {
  final int statusCode;
  final String? statusMessage;
  final T data;
  final Map<String, List<String>> headers;
  final Uint8List? rawBytes;

  NetworkResponse({
    required this.statusCode,
    required this.data,
    this.statusMessage,
    required this.headers,
    this.rawBytes,
  });

  bool get isOk => statusCode >= 200 && statusCode < 300;
}

class NetworkException implements Exception {
  final int statusCode;
  final String? message;
  final dynamic data;

  NetworkException({required this.statusCode, this.message, this.data});

  @override
  String toString() =>
      'NetworkException($statusCode): ${message ?? 'Unknown error'}';
}
