import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

class ResolvedSubtitle {
  final String originalUri;
  final String localPath;
  final String format; // vtt, srt, ass, ssa, ttml
  final String mimeType;
  final String? language;
  final bool isLocalSource;

  const ResolvedSubtitle({
    required this.originalUri,
    required this.localPath,
    required this.format,
    required this.mimeType,
    this.language,
    this.isLocalSource = false,
  });
}

class _HttpFetchResult {
  final int statusCode;
  final Uint8List? bytes;
  final String? contentType;

  const _HttpFetchResult({
    required this.statusCode,
    this.bytes,
    this.contentType,
  });
}

/// Multiplatform subtitle fetcher, encoding decoder, format sniffer, normalizer,
/// and cue validator shared by both ExoPlayer and MPV so VTT, SRT, ASS, SSA,
/// TTML/DFXP, SBV, and extensionless endpoints work reliably everywhere.
class SubtitleFetcher {
  SubtitleFetcher._();

  static const int _maxSubtitleBytes = 12 * 1024 * 1024; // 12 MB safety cap
  static const int _maxRedirects = 8;
  static const Duration _defaultTimeout = Duration(seconds: 10);
  static const String _defaultUserAgent =
      'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Mobile Safari/537.36';

  static String? _baseDirPath;
  static int _fileCounter = 0;

  static Future<String> _getBaseDirPath() async {
    if (_baseDirPath != null) return _baseDirPath!;
    final tempDir = await getTemporaryDirectory();
    final dir = Directory('${tempDir.path}/weebverse_subs');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    _baseDirPath = dir.path;
    return _baseDirPath!;
  }

  static Future<String> getSessionDir(String sessionId) async {
    final base = await _getBaseDirPath();
    final safe = sessionId.replaceAll(RegExp(r'[^a-zA-Z0-9_\-]'), '_');
    final dir = Directory('$base/session_$safe');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir.path;
  }

  static Future<void> clearSessionDir(String? sessionId) async {
    if (sessionId == null || sessionId.isEmpty) return;
    try {
      final base = await _getBaseDirPath();
      final safe = sessionId.replaceAll(RegExp(r'[^a-zA-Z0-9_\-]'), '_');
      final dir = Directory('$base/session_$safe');
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    } catch (e) {
      debugPrint('SubtitleFetcher clearSessionDir error: $e');
    }
  }

  static Future<void> purgeAllOnStartup() async {
    try {
      final base = await _getBaseDirPath();
      final dir = Directory(base);
      if (await dir.exists()) {
        await for (final entity in dir.list(followLinks: false)) {
          try {
            await entity.delete(recursive: true);
          } catch (_) {}
        }
      }
    } catch (e) {
      debugPrint('SubtitleFetcher purgeAllOnStartup error: $e');
    }
  }

  /// Extracts a normalized BCP-47 short language code when obvious from label.
  static String? inferLanguageCode(String? label) {
    final l = (label ?? '').toLowerCase().trim();
    if (l.isEmpty) return null;
    if (RegExp(r'(?:^|[^a-z])(english|eng|en)(?:$|[^a-z])').hasMatch(l)) {
      return 'en';
    }
    if (RegExp(r'(?:^|[^a-z])(spanish|esp|es|español)(?:$|[^a-z])').hasMatch(l)) {
      return 'es';
    }
    if (RegExp(r'(?:^|[^a-z])(french|fra|fr|français)(?:$|[^a-z])').hasMatch(l)) {
      return 'fr';
    }
    if (RegExp(r'(?:^|[^a-z])(german|deu|ger|de|deutsch)(?:$|[^a-z])').hasMatch(l)) {
      return 'de';
    }
    if (RegExp(r'(?:^|[^a-z])(portuguese|por|pt)(?:$|[^a-z])').hasMatch(l)) {
      return 'pt';
    }
    if (RegExp(r'(?:^|[^a-z])(arabic|ara|ar)(?:$|[^a-z])').hasMatch(l)) {
      return 'ar';
    }
    if (RegExp(r'(?:^|[^a-z])(japanese|jpn|ja)(?:$|[^a-z])').hasMatch(l)) {
      return 'ja';
    }
    if (RegExp(r'(?:^|[^a-z])(italian|ita|it)(?:$|[^a-z])').hasMatch(l)) {
      return 'it';
    }
    if (RegExp(r'(?:^|[^a-z])(russian|rus|ru)(?:$|[^a-z])').hasMatch(l)) {
      return 'ru';
    }
    if (RegExp(r'(?:^|[^a-z])(indonesian|ind|id)(?:$|[^a-z])').hasMatch(l)) {
      return 'id';
    }
    if (RegExp(r'(?:^|[^a-z])(korean|kor|ko)(?:$|[^a-z])').hasMatch(l)) {
      return 'ko';
    }
    if (RegExp(r'(?:^|[^a-z])(chinese|zho|chi|zh)(?:$|[^a-z])').hasMatch(l)) {
      return 'zh';
    }
    return null;
  }

  static String mimeTypeForFormat(String format) {
    return switch (format.toLowerCase()) {
      'vtt' || 'webvtt' => 'text/vtt',
      'ass' || 'ssa' => 'text/x-ssa',
      'ttml' || 'dfxp' || 'xml' => 'application/ttml+xml',
      _ => 'application/x-subrip',
    };
  }

  /// Decodes raw bytes with gzip, BOM, strict UTF-8, Latin-1 fallback, and NUL stripping.
  static String? decodeSubtitleBytes(Uint8List bytes) {
    if (bytes.isEmpty) return null;
    var effective = bytes;
    // Decompress raw gzip payloads even if CDN omitted Content-Encoding.
    if (effective.length >= 2 && effective[0] == 0x1F && effective[1] == 0x8B) {
      try {
        effective = Uint8List.fromList(gzip.decode(effective));
      } catch (_) {}
    }
    String decoded;
    if (effective.length >= 3 &&
        effective[0] == 0xEF &&
        effective[1] == 0xBB &&
        effective[2] == 0xBF) {
      decoded = _stripLeadingBom(utf8.decode(effective.sublist(3), allowMalformed: true));
    } else if (effective.length >= 2 && effective[0] == 0xFF && effective[1] == 0xFE) {
      decoded = _stripLeadingBom(_decodeUtf16(effective.sublist(2), littleEndian: true));
    } else if (effective.length >= 2 && effective[0] == 0xFE && effective[1] == 0xFF) {
      decoded = _stripLeadingBom(_decodeUtf16(effective.sublist(2), littleEndian: false));
    } else {
      try {
        decoded = _stripLeadingBom(utf8.decode(effective, allowMalformed: false));
      } catch (_) {
        try {
          decoded = _stripLeadingBom(latin1.decode(effective));
        } catch (_) {
          decoded = _stripLeadingBom(utf8.decode(effective, allowMalformed: true));
        }
      }
    }
    if (decoded.contains('\u0000')) {
      decoded = decoded.replaceAll('\u0000', '');
    }
    return decoded;
  }

  static String _decodeUtf16(Uint8List bytes, {required bool littleEndian}) {
    final len = bytes.length & ~1;
    final codeUnits = List<int>.generate(len ~/ 2, (i) {
      final b0 = bytes[i * 2];
      final b1 = bytes[i * 2 + 1];
      return littleEndian ? (b0 | (b1 << 8)) : ((b0 << 8) | b1);
    });
    return String.fromCharCodes(codeUnits);
  }

  static String _stripLeadingBom(String input) {
    if (input.isNotEmpty && input.codeUnitAt(0) == 0xFEFF) {
      return input.substring(1);
    }
    return input;
  }

  static final RegExp _arrowTimeRegex = RegExp(
    r'\d{1,2}:\d{2}(?::\d{2})?[.,]\d{1,3}\s*-->\s*\d{1,2}:\d{2}(?::\d{2})?[.,]\d{1,3}',
  );
  static final RegExp _arrowDotTimeRegex = RegExp(
    r'\d{1,2}:\d{2}(?::\d{2})?\.\d{1,3}\s*-->\s*\d{1,2}:\d{2}(?::\d{2})?\.\d{1,3}',
  );
  static final RegExp _arrowCommaTimeRegex = RegExp(
    r'\d{1,2}:\d{2}(?::\d{2})?,\d{1,3}\s*-->\s*\d{1,2}:\d{2}(?::\d{2})?,\d{1,3}',
  );
  static final RegExp _sbvTimeRegex = RegExp(
    r'^\d{1,2}:\d{2}:\d{2}\.\d{3},\d{1,2}:\d{2}:\d{2}\.\d{3}\s*$',
    multiLine: true,
  );
  static final RegExp _assDialogueRegex = RegExp(
    r'^\s*Dialogue\s*:',
    multiLine: true,
    caseSensitive: false,
  );
  static final RegExp _ttmlCueRegex = RegExp(
    r'<(?:tt:)?p\b[^>]*\bbegin\s*=',
    caseSensitive: false,
  );
  static final RegExp _htmlErrorRegex = RegExp(
    r'^\s*(?:<!doctype\s+html|<html\b|<head\b|<body\b)',
    caseSensitive: false,
  );
  static final RegExp _vttLineRegex = RegExp(
    r'^\s*(\d{1,2}:)?(\d{1,2}):(\d{2})[.,](\d{1,3})\s*-->\s*(\d{1,2}:)?(\d{1,2}):(\d{2})[.,](\d{1,3})(.*)$',
  );
  static final RegExp _sbvBlockTimeRegex = RegExp(
    r'^(\d{1,2}):(\d{2}):(\d{2})\.(\d{3}),(\d{1,2}):(\d{2}):(\d{2})\.(\d{3})\s*$',
  );

  static bool _isHtmlOrJsonError(String trimmed) {
    if (trimmed.isEmpty) return true;
    if (_htmlErrorRegex.hasMatch(trimmed)) return true;
    final lower = trimmed.toLowerCase();
    if (lower.contains('<title>404') ||
        lower.contains('just a moment...') ||
        lower.contains('cf-browser-verification') ||
        lower.contains('access denied')) {
      if (!_arrowTimeRegex.hasMatch(trimmed) &&
          !_assDialogueRegex.hasMatch(trimmed)) {
        return true;
      }
    }
    if ((trimmed.startsWith('{') && trimmed.endsWith('}')) ||
        (trimmed.startsWith('[') && trimmed.endsWith(']'))) {
      // Allow ASS only if it truly starts with [Script Info] / [Events], not JSON.
      if (!lower.startsWith('[script info]') &&
          !lower.startsWith('[events]') &&
          !lower.startsWith('[v4')) {
        return true;
      }
    }
    return false;
  }

  /// Detects subtitle format from content first, then Content-Type, then URL extension.
  static ({String format, String mimeType})? detectSubtitleFormat({
    required String text,
    String? contentType,
    String? uri,
  }) {
    final normalized = _stripLeadingBom(text)
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .trim();
    if (_isHtmlOrJsonError(normalized)) return null;

    final upperHead = normalized.length > 512
        ? normalized.substring(0, 512).toUpperCase()
        : normalized.toUpperCase();
    final lowerHead = upperHead.toLowerCase();

    // 1. Content-based sniffing (most reliable, handles extensionless endpoints)
    if (upperHead.contains('[SCRIPT INFO]') ||
        upperHead.contains('[V4+ STYLES]') ||
        upperHead.contains('[V4 STYLES]') ||
        _assDialogueRegex.hasMatch(normalized)) {
      final isSsa = upperHead.contains('[V4 STYLES]') &&
          !upperHead.contains('[V4+ STYLES]');
      final fmt = isSsa ? 'ssa' : 'ass';
      return (format: fmt, mimeType: mimeTypeForFormat(fmt));
    }

    if (lowerHead.contains('<tt') &&
        (lowerHead.contains('ttml') || _ttmlCueRegex.hasMatch(normalized))) {
      return (format: 'ttml', mimeType: mimeTypeForFormat('ttml'));
    }
    if (_ttmlCueRegex.hasMatch(normalized) && lowerHead.contains('<body')) {
      return (format: 'ttml', mimeType: mimeTypeForFormat('ttml'));
    }

    final hasWebVttHeader = RegExp(
      r'(?:^|\n)\s*WEBVTT(?:\s|$)',
    ).hasMatch(normalized.length > 1024 ? normalized.substring(0, 1024) : normalized);
    if (hasWebVttHeader) {
      return (format: 'vtt', mimeType: mimeTypeForFormat('vtt'));
    }

    if (_sbvTimeRegex.hasMatch(normalized) && !_arrowTimeRegex.hasMatch(normalized)) {
      return (format: 'sbv', mimeType: mimeTypeForFormat('srt'));
    }

    if (_arrowTimeRegex.hasMatch(normalized)) {
      final hasDot = _arrowDotTimeRegex.hasMatch(normalized);
      final hasComma = _arrowCommaTimeRegex.hasMatch(normalized);
      if (hasDot && !hasComma) {
        return (format: 'vtt', mimeType: mimeTypeForFormat('vtt'));
      }
      if (hasComma && !hasDot) {
        return (format: 'srt', mimeType: mimeTypeForFormat('srt'));
      }
    }

    // 2. Content-Type header fallback
    final ct = (contentType ?? '').toLowerCase();
    if (ct.contains('text/vtt') || ct.contains('webvtt')) {
      return (format: 'vtt', mimeType: mimeTypeForFormat('vtt'));
    }
    if (ct.contains('x-ssa') || ct.contains('x-ass')) {
      return (format: 'ass', mimeType: mimeTypeForFormat('ass'));
    }
    if (ct.contains('ttml') || ct.contains('dfxp')) {
      return (format: 'ttml', mimeType: mimeTypeForFormat('ttml'));
    }
    if (ct.contains('subrip') || ct.contains('x-srt')) {
      return (format: 'srt', mimeType: mimeTypeForFormat('srt'));
    }

    // 3. URL path extension fallback (stripping #fragment and ?query)
    final cleanPath = (uri ?? '').toLowerCase().split('#').first.split('?').first;
    if (cleanPath.endsWith('.vtt') || cleanPath.endsWith('.webvtt')) {
      return (format: 'vtt', mimeType: mimeTypeForFormat('vtt'));
    }
    if (cleanPath.endsWith('.ass')) {
      return (format: 'ass', mimeType: mimeTypeForFormat('ass'));
    }
    if (cleanPath.endsWith('.ssa')) {
      return (format: 'ssa', mimeType: mimeTypeForFormat('ssa'));
    }
    if (cleanPath.endsWith('.ttml') ||
        cleanPath.endsWith('.dfxp') ||
        cleanPath.endsWith('.xml')) {
      return (format: 'ttml', mimeType: mimeTypeForFormat('ttml'));
    }
    if (cleanPath.endsWith('.sbv')) {
      return (format: 'sbv', mimeType: mimeTypeForFormat('srt'));
    }
    if (cleanPath.endsWith('.srt')) {
      return (format: 'srt', mimeType: mimeTypeForFormat('srt'));
    }

    if (_arrowTimeRegex.hasMatch(normalized)) {
      return (format: 'srt', mimeType: mimeTypeForFormat('srt'));
    }
    return null;
  }

  static String _formatTime({
    required String? hourPart,
    required String minPart,
    required String secPart,
    required String msPart,
    required String separator,
  }) {
    final h = (hourPart ?? '00:').replaceAll(':', '').padLeft(2, '0');
    final m = minPart.padLeft(2, '0');
    final s = secPart.padLeft(2, '0');
    final ms = msPart.padRight(3, '0').substring(0, 3);
    return '$h:$m:$s$separator$ms';
  }

  /// Repairs common real-world subtitle defects and verifies real cue markers exist.
  /// Returns `null` if empty, error HTML/JSON, or zero cues are present.
  static String? normalizeSubtitleContent(
    String rawText, {
    required String format,
  }) {
    final text = _stripLeadingBom(rawText)
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .trim();
    if (_isHtmlOrJsonError(text)) return null;

    switch (format.toLowerCase()) {
      case 'vtt':
      case 'webvtt':
        return _normalizeVtt(text);
      case 'srt':
        return _normalizeSrt(text);
      case 'sbv':
        return _convertSbvToSrt(text);
      case 'ass':
      case 'ssa':
        return _normalizeAss(text);
      case 'ttml':
      case 'dfxp':
      case 'xml':
        return _normalizeTtml(text);
      default:
        return null;
    }
  }

  static String? _normalizeVtt(String text) {
    final lines = text.split('\n');
    // Drop stray leading lines before WEBVTT if present
    final vttHeaderIdx = lines.indexWhere((l) => l.trim().startsWith('WEBVTT'));
    final working = vttHeaderIdx >= 0 ? lines.sublist(vttHeaderIdx) : ['WEBVTT', '', ...lines];

    var cueCount = 0;
    final out = <String>[];
    for (var i = 0; i < working.length; i++) {
      final line = working[i];
      if (i == 0) {
        final trimmedFirst = line.trim();
        out.add(trimmedFirst.isEmpty ? 'WEBVTT' : trimmedFirst);
        continue;
      }
      final match = _vttLineRegex.firstMatch(line);
      if (match != null) {
        cueCount++;
        final start = _formatTime(
          hourPart: match.group(1),
          minPart: match.group(2)!,
          secPart: match.group(3)!,
          msPart: match.group(4)!,
          separator: '.',
        );
        final end = _formatTime(
          hourPart: match.group(5),
          minPart: match.group(6)!,
          secPart: match.group(7)!,
          msPart: match.group(8)!,
          separator: '.',
        );
        final trailing = match.group(9) ?? '';
        out.add('$start --> $end$trailing');
      } else {
        out.add(line);
      }
    }
    if (cueCount == 0) return null;
    if (out.length > 1 && out[1].trim().isNotEmpty) {
      out.insert(1, '');
    }
    return '${out.join('\n')}\n';
  }

  static String? _normalizeSrt(String text) {
    final lines = text.split('\n');
    final out = <String>[];
    var cueIndex = 1;
    var cueCount = 0;
    var i = 0;
    while (i < lines.length) {
      final trimmed = lines[i].trim();
      if (trimmed.isEmpty) {
        i++;
        continue;
      }

      // Skip bare WEBVTT header if SRT content came wrapped with it
      if (trimmed.startsWith('WEBVTT') || trimmed.startsWith('NOTE ')) {
        i++;
        continue;
      }

      String? timingLine;
      if (_vttLineRegex.hasMatch(trimmed)) {
        timingLine = trimmed;
        i++;
      } else if (RegExp(r'^\d+$').hasMatch(trimmed) &&
          i + 1 < lines.length &&
          _vttLineRegex.hasMatch(lines[i + 1].trim())) {
        timingLine = lines[i + 1].trim();
        i += 2;
      } else {
        i++;
        continue;
      }

      final match = _vttLineRegex.firstMatch(timingLine)!;
      final start = _formatTime(
        hourPart: match.group(1),
        minPart: match.group(2)!,
        secPart: match.group(3)!,
        msPart: match.group(4)!,
        separator: ',',
      );
      final end = _formatTime(
        hourPart: match.group(5),
        minPart: match.group(6)!,
        secPart: match.group(7)!,
        msPart: match.group(8)!,
        separator: ',',
      );

      final textLines = <String>[];
      while (i < lines.length && lines[i].trim().isNotEmpty) {
        textLines.add(lines[i]);
        i++;
      }
      cueCount++;
      out.add('${cueIndex++}');
      out.add('$start --> $end');
      out.addAll(textLines);
      out.add('');
    }
    if (cueCount == 0) return null;
    return out.join('\n');
  }

  static String? _convertSbvToSrt(String text) {
    final lines = text.split('\n');
    final out = <String>[];
    var cueIndex = 1;
    var i = 0;
    while (i < lines.length) {
      final trimmed = lines[i].trim();
      final match = _sbvBlockTimeRegex.firstMatch(trimmed);
      if (match == null) {
        i++;
        continue;
      }
      i++;
      final start =
          '${match.group(1)!.padLeft(2, '0')}:${match.group(2)}:${match.group(3)},${match.group(4)}';
      final end =
          '${match.group(5)!.padLeft(2, '0')}:${match.group(6)}:${match.group(7)},${match.group(8)}';
      final textLines = <String>[];
      while (i < lines.length && lines[i].trim().isNotEmpty) {
        textLines.add(lines[i]);
        i++;
      }
      out.add('${cueIndex++}');
      out.add('$start --> $end');
      out.addAll(textLines);
      out.add('');
    }
    if (cueIndex == 1) return null;
    return out.join('\n');
  }

  static String? _normalizeAss(String text) {
    if (!_assDialogueRegex.hasMatch(text)) return null;
    final upper = text.toUpperCase();
    if (!upper.contains('[EVENTS]')) {
      return '[Script Info]\nScriptType: v4.00+\n\n[Events]\n'
          'Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\n'
          '$text\n';
    }
    if (!upper.contains('[SCRIPT INFO]')) {
      return '[Script Info]\nScriptType: v4.00+\n\n$text\n';
    }
    return '$text\n';
  }

  static String? _normalizeTtml(String text) {
    if (!_ttmlCueRegex.hasMatch(text)) return null;
    final xmlIdx = text.indexOf('<?xml');
    final ttIdx = text.toLowerCase().indexOf('<tt');
    final startIdx = xmlIdx >= 0
        ? xmlIdx
        : (ttIdx >= 0 ? ttIdx : 0);
    return '${text.substring(startIdx).trim()}\n';
  }

  static bool _isSameHost(String? a, String? b) {
    if (a == null || b == null || a.isEmpty || b.isEmpty) return false;
    final ha = Uri.tryParse(a)?.host.toLowerCase() ?? '';
    final hb = Uri.tryParse(b)?.host.toLowerCase() ?? '';
    return ha.isNotEmpty && hb.isNotEmpty && ha == hb;
  }

  static String? _extractRefererHost(Map<String, String>? headers) {
    if (headers == null || headers.isEmpty) return null;
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() == 'referer' && entry.value.trim().isNotEmpty) {
        return entry.value.trim();
      }
    }
    return null;
  }

  static Map<String, String> _sanitizeHeaders(
    Map<String, String>? headers, {
    bool dropCrossOriginAuth = false,
  }) {
    final result = <String, String>{};
    var hasUserAgent = false;
    var hasAccept = false;
    if (headers != null) {
      headers.forEach((k, v) {
        final key = k.trim();
        final val = v.trim();
        if (key.isEmpty || val.isEmpty) return;
        final lower = key.toLowerCase();
        if (lower == 'accept-encoding' || lower == 'host' || lower == 'content-length') {
          return;
        }
        if (dropCrossOriginAuth &&
            (lower == 'referer' || lower == 'origin' || lower == 'cookie')) {
          return;
        }
        if (lower == 'user-agent') hasUserAgent = true;
        if (lower == 'accept') hasAccept = true;
        result[key] = val;
      });
    }
    if (!hasUserAgent) {
      result['User-Agent'] = _defaultUserAgent;
    }
    if (!hasAccept) {
      result['Accept'] = 'text/vtt,text/srt,application/x-subrip,text/plain,*/*';
    }
    return result;
  }

  static Future<_HttpFetchResult> _httpGet(
    Uri initialUri,
    Map<String, String> headers,
    Duration timeout,
  ) async {
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      var currentUri = initialUri;
      for (var hop = 0; hop <= _maxRedirects; hop++) {
        final req = await client.getUrl(currentUri).timeout(timeout);
        req.followRedirects = false;
        headers.forEach((k, v) {
          try {
            req.headers.set(k, v);
          } catch (_) {}
        });
        final res = await req.close().timeout(timeout);
        if (res.statusCode >= 300 && res.statusCode < 400) {
          final location = res.headers.value(HttpHeaders.locationHeader);
          await res.drain<void>();
          if (location == null || location.isEmpty) {
            return _HttpFetchResult(statusCode: res.statusCode);
          }
          final nextUri = currentUri.resolve(location);
          // Drop foreign Referer/Origin/Cookie across redirect hosts automatically.
          if (nextUri.host.toLowerCase() != currentUri.host.toLowerCase()) {
            headers = _sanitizeHeaders(headers, dropCrossOriginAuth: true);
          }
          currentUri = nextUri;
          continue;
        }
        if (res.statusCode < 200 || res.statusCode >= 300) {
          await res.drain<void>();
          return _HttpFetchResult(statusCode: res.statusCode);
        }
        final builder = BytesBuilder(copy: false);
        await for (final chunk in res.timeout(timeout)) {
          builder.add(chunk);
          if (builder.length > _maxSubtitleBytes) {
            return const _HttpFetchResult(statusCode: 413);
          }
        }
        return _HttpFetchResult(
          statusCode: res.statusCode,
          bytes: builder.takeBytes(),
          contentType: res.headers.contentType?.toString(),
        );
      }
      return const _HttpFetchResult(statusCode: 310);
    } finally {
      client.close(force: true);
    }
  }

  /// Downloads (or reads local/data URI), decodes, detects true format, repairs
  /// malformed cues, verifies cue markers exist, and writes a clean local file
  /// inside the session directory for both ExoPlayer and MPV.
  static Future<ResolvedSubtitle?> fetchAndNormalize({
    required String uri,
    String? label,
    String? videoUrl,
    Map<String, String>? videoHeaders,
    Map<String, String>? trackHeaders,
    required String sessionId,
    Duration timeout = _defaultTimeout,
  }) async {
    var trimmed = uri.trim();
    if (trimmed.isEmpty) return null;
    if (trimmed.startsWith('//')) {
      trimmed = 'https:$trimmed';
    }

    Uint8List? rawBytes;
    String? contentType;
    var isLocalSource = false;

    final lower = trimmed.toLowerCase();
    try {
      if (lower.startsWith('data:')) {
        final parsed = UriData.parse(trimmed);
        rawBytes = parsed.contentAsBytes();
        contentType = parsed.mimeType;
        isLocalSource = true;
      } else if (lower.startsWith('file://') ||
          trimmed.startsWith('/') ||
          RegExp(r'^[a-zA-Z]:[\\/]').hasMatch(trimmed)) {
        final filePath = lower.startsWith('file://')
            ? Uri.parse(trimmed).toFilePath()
            : trimmed;
        final file = File(filePath);
        if (!await file.exists()) return null;
        final len = await file.length();
        if (len <= 0 || len > _maxSubtitleBytes) return null;
        rawBytes = await file.readAsBytes();
        isLocalSource = true;
      } else if (lower.startsWith('http://') || lower.startsWith('https://')) {
        final parsedUri = Uri.tryParse(trimmed);
        if (parsedUri == null) return null;

        final sameHost = _isSameHost(trimmed, videoUrl) ||
            _isSameHost(trimmed, _extractRefererHost(videoHeaders));

        final mergedWithVideo = _sanitizeHeaders({
          ...?videoHeaders,
          ...?trackHeaders,
        });
        final cleanOrTrack = _sanitizeHeaders(
          trackHeaders,
          dropCrossOriginAuth: trackHeaders == null,
        );

        final subOrigin = parsedUri.hasScheme && parsedUri.host.isNotEmpty
            ? '${parsedUri.scheme}://${parsedUri.host}${parsedUri.hasPort ? ':${parsedUri.port}' : ''}'
            : null;
        final selfRefererHeaders = subOrigin != null
            ? _sanitizeHeaders({
                ...?trackHeaders,
                'Referer': '$subOrigin/',
                'Origin': subOrigin,
              })
            : null;

        final attempts = sameHost
            ? [mergedWithVideo, cleanOrTrack, ?selfRefererHeaders]
            : [cleanOrTrack, mergedWithVideo, ?selfRefererHeaders];

        for (final headers in attempts) {
          try {
            final res = await _httpGet(parsedUri, headers, timeout);
            if (res.bytes != null && res.bytes!.isNotEmpty) {
              rawBytes = res.bytes;
              contentType = res.contentType;
              break;
            }
            // Retry alternate header strategy only on auth/rejection codes
            if (res.statusCode != 400 &&
                res.statusCode != 401 &&
                res.statusCode != 403 &&
                res.statusCode != 406) {
              break;
            }
          } catch (e) {
            debugPrint('SubtitleFetcher attempt failed for $trimmed: $e');
          }
        }
      } else {
        return null;
      }
    } catch (e) {
      debugPrint('SubtitleFetcher error reading $trimmed: $e');
      return null;
    }

    if (rawBytes == null || rawBytes.isEmpty) return null;
    final decoded = decodeSubtitleBytes(rawBytes);
    if (decoded == null || decoded.trim().isEmpty) return null;

    final detected = detectSubtitleFormat(
      text: decoded,
      contentType: contentType,
      uri: trimmed,
    );
    if (detected == null) return null;

    final normalized = normalizeSubtitleContent(
      decoded,
      format: detected.format,
    );
    if (normalized == null || normalized.trim().isEmpty) return null;

    // SBV is normalized into valid SRT so both ExoPlayer and MPV parse it cleanly.
    final outputExt = detected.format == 'sbv' ? 'srt' : detected.format;
    final sessionDir = await getSessionDir(sessionId);
    final hash = trimmed.hashCode.toUnsigned(32).toRadixString(16);
    final outFile = File('$sessionDir/sub_${hash}_${++_fileCounter}.$outputExt');
    await outFile.writeAsString(normalized, encoding: utf8, flush: true);

    return ResolvedSubtitle(
      originalUri: trimmed,
      localPath: outFile.path,
      format: outputExt,
      mimeType: mimeTypeForFormat(outputExt),
      language: inferLanguageCode(label),
      isLocalSource: isLocalSource,
    );
  }
}
