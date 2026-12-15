import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:http_interceptor/http_interceptor.dart';

import 'WeebVerseBridge.dart';
import 'ExtensionBridge.dart';

class MClient {
  static IOClient? _fallbackClient;

  static IOClient _sharedFallbackClient() {
    final existing = _fallbackClient;
    if (existing != null) return existing;

    final httpClient = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15)
      ..findProxy = _findProxy
      ..connectionFactory = _dnsAwareConnect;
    return _fallbackClient = IOClient(httpClient);
  }

  static String _findProxy(Uri uri) {
    final proxy = WeebVerseExtensionBridge.context.network?.proxy;
    return (proxy == null || proxy.isEmpty) ? 'DIRECT' : 'PROXY $proxy; DIRECT';
  }

  static Future<ConnectionTask<Socket>> _dnsAwareConnect(
    Uri uri,
    String? proxyHost,
    int? proxyPort,
  ) async {
    final host = proxyHost ?? uri.host;
    final port = proxyPort ?? uri.port;

    // A proxy resolves the target host itself - only override DNS for the
    // direct-connection case.
    if (proxyHost == null) {
      final dohUrl = WeebVerseExtensionBridge.context.network?.dns;
      if (dohUrl != null && dohUrl.isNotEmpty) {
        final resolved = await _resolveViaDoh(dohUrl, host);
        if (resolved != null) {
          return Socket.startConnect(resolved, port);
        }
      }
    }

    return Socket.startConnect(host, port);
  }

  static InterceptedClient init({Map<String, dynamic>? reqcopyWith}) {
    Client? appHttpClient;
    try {
      appHttpClient = WeebVerseExtensionBridge.context.http;
    } catch (_) {}
    var client =
        reqcopyWith?["useDartHttpClient"] == true || appHttpClient == null
        ? _sharedFallbackClient()
        : _SafeNonClosingClient(appHttpClient);
    return InterceptedClient.build(
      client: client,
      interceptors: [_NetworkContextInterceptor(reqcopyWith)],
    );
  }
}

class _SafeNonClosingClient extends http.BaseClient {
  final http.Client _inner;
  _SafeNonClosingClient(this._inner);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      _inner.send(request);

  @override
  void close() {
    // Do not close the host application's shared HTTP client.
  }
}

/// The default `User-Agent` MClient sends when neither the caller nor
/// [BridgeNetwork.userAgent] supplies one. Exposed so backends that need the
/// same UA outside of an MClient request (e.g. headers handed to a native
/// video player) can stay in sync with it instead of hardcoding their own copy.
final defaultUserAgent = Platform.isAndroid
    ? 'Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36'
    : 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36';

/// Bridges every [MClient] request through [BridgeContext.network]: fills in
/// a default `User-Agent` and `Cookie` header when the caller hasn't already
/// set their own (some extractors manage a source-specific session cookie or
/// need a specific UA to pass anti-bot checks, and must not be overridden),
/// and feeds observed `Set-Cookie` responses back into the host app's shared
/// cookie jar so every backend reads/writes the same cookie store.
class _NetworkContextInterceptor implements HttpInterceptor {
  final Map<String, dynamic>? reqcopyWith;
  const _NetworkContextInterceptor([this.reqcopyWith]);

  @override
  bool shouldInterceptRequest({required BaseRequest request}) => true;

  @override
  bool shouldInterceptResponse({required BaseResponse response}) => true;

  @override
  Future<BaseRequest> interceptRequest({required BaseRequest request}) async {
    final opts = reqcopyWith;
    if (opts != null) {
      if (opts['followRedirects'] is bool) {
        request.followRedirects = opts['followRedirects'] as bool;
      }
      if (opts['maxRedirects'] is int) {
        request.maxRedirects = opts['maxRedirects'] as int;
      }
      if (opts['persistentConnection'] is bool) {
        request.persistentConnection = opts['persistentConnection'] as bool;
      }
      if (opts['contentLength'] is int) {
        request.contentLength = opts['contentLength'] as int;
      }
    }

    final network = WeebVerseExtensionBridge.context.network;
    final headerNames = request.headers.keys.map((k) => k.toLowerCase());
    final host = request.url.host.toLowerCase();

    if (!headerNames.contains('user-agent')) {
      final bridgeUa = _lookupHostMap(
        WeebVerseRuntimeBridge.userAgentMap,
        host,
        allowEmptyFallback: true,
      );
      final ua = (bridgeUa != null && bridgeUa.isNotEmpty)
          ? bridgeUa
          : network?.userAgent;
      request.headers['User-Agent'] = (ua != null && ua.isNotEmpty)
          ? ua
          : defaultUserAgent;
    }

    if (!headerNames.contains('cookie')) {
      final merged = <String, String>{};
      if (network != null) {
        final raw = await network.getCookies(request.url.toString());
        final header = cookieHeaderFromStoredCookies(raw);
        if (header != null && header.isNotEmpty) {
          for (final part in header.split(';')) {
            final idx = part.indexOf('=');
            if (idx > 0) {
              merged[part.substring(0, idx).trim()] =
                  part.substring(idx + 1).trim();
            }
          }
        }
      }
      final bridgeCookies = _lookupHostMap(
        WeebVerseRuntimeBridge.cookiesMap,
        host,
      );
      if (bridgeCookies != null && bridgeCookies.isNotEmpty) {
        for (final part in bridgeCookies.split(';')) {
          final idx = part.indexOf('=');
          if (idx > 0) {
            merged[part.substring(0, idx).trim()] =
                part.substring(idx + 1).trim();
          }
        }
      }
      if (merged.isNotEmpty) {
        request.headers['Cookie'] =
            merged.entries.map((e) => '${e.key}=${e.value}').join('; ');
      }
    }

    return request;
  }

  static String? _lookupHostMap(
    Map<String, String> map,
    String host, {
    bool allowEmptyFallback = false,
  }) {
    if (map.isEmpty) return null;
    var candidate = host;
    while (candidate.isNotEmpty) {
      final exact = map[candidate];
      if (exact != null && exact.isNotEmpty) return exact;
      final dot = candidate.indexOf('.');
      if (dot == -1) break;
      candidate = candidate.substring(dot + 1);
    }
    return allowEmptyFallback ? map[''] : null;
  }

  @override
  Future<BaseResponse> interceptResponse({
    required BaseResponse response,
  }) async {
    final network = WeebVerseExtensionBridge.context.network;
    final setCookie = response.headers['set-cookie'];
    final url = response.request?.url;

    if (network != null && url != null && setCookie != null) {
      final cookies = splitSetCookieHeader(setCookie);
      if (cookies.isNotEmpty) {
        unawaited(network.setCookies(url.toString(), cookies));
      }
    }

    if (response.statusCode == 403 || response.statusCode == 503) {
      String? headerLookup(String target) {
        for (final entry in response.headers.entries) {
          if (entry.key.toLowerCase() == target) return entry.value;
        }
        return null;
      }

      final mitigated = headerLookup('cf-mitigated')?.toLowerCase() ?? '';
      final server = headerLookup('server')?.toLowerCase() ?? '';
      final cfRay = headerLookup('cf-ray');
      var isCloudflare = mitigated == 'challenge' ||
          (server.contains('cloudflare') && cfRay != null && cfRay.isNotEmpty);

      if (!isCloudflare && server.contains('cloudflare')) {
        if (response is http.Response) {
          final lowerBody = response.body.toLowerCase();
          isCloudflare = lowerBody.contains('challenges.cloudflare.com') ||
              lowerBody.contains('just a moment') ||
              lowerBody.contains('cf-browser-verification') ||
              lowerBody.contains('turnstile');
        } else if (response is http.StreamedResponse) {
          isCloudflare = true;
        }
      }

      if (isCloudflare) {
        final challengeUrl = url?.toString() ?? '';
        throw Exception('CLOUDFLARE_CHALLENGE:$challengeUrl');
      }
    }

    return response;
  }
}

/// Parses [BridgeNetwork.getCookies]'s JSON-encoded `[{name, value, ...}]`
/// array (the same shape the native `CookieInterceptor` in `runtimeManager`
/// decodes) into a `name=value; name2=value2` `Cookie` header value.
String? cookieHeaderFromStoredCookies(String? json) {
  if (json == null || json.isEmpty) return null;

  try {
    final decoded = jsonDecode(json);
    if (decoded is! List) return null;

    final pairs = <String>[];
    for (final entry in decoded) {
      if (entry is! Map) continue;
      final name = entry['name'];
      final value = entry['value'];
      if (name is String && value is String) {
        pairs.add('$name=$value');
      }
    }
    return pairs.isEmpty ? null : pairs.join('; ');
  } catch (_) {
    return null;
  }
}

/// Splits a raw `set-cookie` response header back into individual cookie
/// strings.
///
/// `package:http`'s `IOClient` joins multiple `Set-Cookie` response headers
/// with a plain `,` (see its `io_client.dart`), which is ambiguous with the
/// comma inside a cookie's own `Expires=Wed, 09 Jun 2021 10:18:14 GMT`
/// attribute. This only splits on a `,` followed by what looks like the start
/// of a new cookie (`token=`), which keeps date commas intact in the common
/// case - not a fully RFC-6265-correct parse, but good enough for a header
/// that was already lossily flattened before it reached here.
List<String> splitSetCookieHeader(String header) {
  final boundary = RegExp(r',(?=\s*[!#$%&\x27*+\-.^_`|~0-9A-Za-z]+=)');
  final matches = boundary.allMatches(header).toList();
  if (matches.isEmpty) return [header.trim()];

  final parts = <String>[];
  var start = 0;
  for (final m in matches) {
    parts.add(header.substring(start, m.start).trim());
    start = m.end;
  }
  parts.add(header.substring(start).trim());
  return parts;
}

/// Resolves [host] via DNS-over-HTTPS JSON API (the format Cloudflare/Google
/// public resolvers both support), caching successful lookups briefly so a
/// burst of requests to the same host doesn't re-resolve on every connection.
final _dohCache = <String, (InternetAddress address, DateTime expires)>{};
HttpClient? _dohClient;

Future<InternetAddress?> _resolveViaDoh(String dohUrl, String host) async {
  final literal = InternetAddress.tryParse(host);
  if (literal != null) return literal;

  final cached = _dohCache[host];
  if (cached != null && cached.$2.isAfter(DateTime.now())) {
    return cached.$1;
  }

  try {
    final client = _dohClient ??= HttpClient();
    final uri = Uri.parse(
      dohUrl,
    ).replace(queryParameters: {'name': host, 'type': 'A'});

    final request = await client.getUrl(uri);
    request.headers.set('accept', 'application/dns-json');

    final response = await request.close().timeout(const Duration(seconds: 5));
    if (response.statusCode != 200) return null;

    final body = await response.transform(utf8.decoder).join();
    final decoded = jsonDecode(body);
    if (decoded is! Map) return null;

    final answers = decoded['Answer'];
    if (answers is! List) return null;

    for (final answer in answers) {
      final data = answer is Map ? answer['data'] as String? : null;
      final address = data == null ? null : InternetAddress.tryParse(data);
      if (address != null) {
        _dohCache[host] = (
          address,
          DateTime.now().add(const Duration(seconds: 60)),
        );
        return address;
      }
    }
    return null;
  } catch (_) {
    // Any failure (network, malformed response, bad DoH URL) falls back to
    // the platform's normal DNS resolution - a broken custom resolver must
    // not take down every request.
    return null;
  }
}
