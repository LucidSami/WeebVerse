class Video {
  String? title;
  String url;
  String quality;
  Map<String, String>? headers;
  List<Track>? subtitles;
  List<Track>? audios;
  List<TimeStamp>? timeStamps;
  Map<String, dynamic>? extraData;
  Video(
    this.title,
    this.url,
    this.quality, {
    this.headers,
    this.subtitles,
    this.audios,
    this.timeStamps,
    this.extraData,
  });

  factory Video.fromJson(Map<String, dynamic> json) {
    // A video without a url is unusable - fail clearly here rather than
    // letting `null.toString()` silently produce the 4-character string
    // "null" as the url, which then fails much later (an HTTP request to a
    // bogus path) instead of at the point the bad data was actually seen.
    // Callers building a list from several of these (parseVideos) catch
    // this and skip just the one malformed entry.
    final url = json['url'];
    if (url == null) {
      throw FormatException('Video JSON is missing a "url" field: $json');
    }

    final title = json['title']?.toString().trim();
    final rawQuality = json['quality']?.toString().trim();
    final validTitle =
        (title != null && title != 'null' && title.isNotEmpty) ? title : null;
    final validQuality =
        (rawQuality != null && rawQuality != 'null' && rawQuality.isNotEmpty)
            ? rawQuality
            : null;

    var quality = validQuality ?? validTitle ?? 'Default';
    final videoTitle = validTitle ?? validQuality ?? 'Default';

    if (validTitle != null) {
      final titleLower = validTitle.toLowerCase();
      final qualityLower = quality.toLowerCase();
      if ((titleLower.contains('dub') && !qualityLower.contains('dub')) ||
          (titleLower.contains('sub') && !qualityLower.contains('sub'))) {
        quality = validTitle;
      }
    }

    return Video(
      videoTitle,
      url.toString().trim(),
      quality,
      headers: normalizeHeaders(
        (json['headers'] as Map?)
            ?.map((k, v) => MapEntry(k.toString(), v.toString())),
      ),
      subtitles: _parseTracks(json['subtitles']),
      audios: _parseTracks(json['audios'] ?? json['audioTracks']),
      timeStamps: _parseTimeStamps(json['timeStamps'] ?? json['timestamps']),
      extraData: json,
    );
  }

  /// Parses CloudStream video payloads whose headers often reside under
  /// `extraData['allHeaders']`.
  factory Video.fromCs(Map<String, dynamic> json) {
    final url = json['url'];
    if (url == null || url.toString().trim().isEmpty) {
      throw FormatException('CloudStream Video JSON is missing "url": $json');
    }

    final title = json['title']?.toString().trim();
    final rawQuality = json['quality']?.toString().trim();
    final validTitle =
        (title != null && title != 'null' && title.isNotEmpty) ? title : null;
    final validQuality =
        (rawQuality != null && rawQuality != 'null' && rawQuality.isNotEmpty)
            ? rawQuality
            : null;

    var quality = validQuality ?? validTitle ?? 'Default';
    final videoTitle = validTitle ?? validQuality ?? 'Default';

    if (validTitle != null) {
      final titleLower = validTitle.toLowerCase();
      final qualityLower = quality.toLowerCase();
      if ((titleLower.contains('dub') && !qualityLower.contains('dub')) ||
          (titleLower.contains('sub') && !qualityLower.contains('sub'))) {
        quality = validTitle;
      }
    }

    final extraAllHeaders = (json['extraData'] is Map)
        ? (json['extraData'] as Map)['allHeaders']
        : null;
    final mergedHeaders = <String, String>{};
    void putHeader(dynamic rawKey, dynamic rawVal) {
      if (rawKey == null || rawVal == null) return;
      final key = rawKey.toString().trim();
      final val = rawVal.toString().trim();
      if (key.isEmpty || val.isEmpty) return;
      final existingKey = mergedHeaders.keys.firstWhere(
        (k) => k.toLowerCase() == key.toLowerCase(),
        orElse: () => '',
      );
      if (existingKey.isNotEmpty) {
        mergedHeaders.remove(existingKey);
      }
      mergedHeaders[key] = val;
    }

    if (json['headers'] is Map) {
      (json['headers'] as Map).forEach(putHeader);
    }
    if (extraAllHeaders is Map) {
      extraAllHeaders.forEach(putHeader);
    }
    if (!mergedHeaders.keys.any((k) => k.toLowerCase() == 'referer')) {
      final topReferer = json['referer']?.toString().trim();
      if (topReferer != null && topReferer.isNotEmpty) {
        mergedHeaders['Referer'] = topReferer;
      }
    }

    return Video(
      videoTitle,
      url.toString().trim(),
      quality,
      headers: mergedHeaders.isEmpty ? null : normalizeHeaders(mergedHeaders),
      subtitles: _parseTracks(json['subtitles']),
      audios: _parseTracks(json['audios'] ?? json['audioTracks']),
      timeStamps: _parseTimeStamps(json['timeStamps'] ?? json['timestamps']),
      extraData: json,
    );
  }

  static List<Track> _parseTracks(dynamic value) {
    if (value is! List) return [];

    final tracks = <Track>[];
    for (final e in value) {
      if (e == null) continue;
      try {
        tracks.add(Track.fromJson(Map<String, dynamic>.from(e)));
      } catch (_) {
        // One malformed subtitle/audio track entry should not drop the
        // whole video.
      }
    }
    return deduplicateTracks(tracks);
  }

  static List<TimeStamp> _parseTimeStamps(dynamic value) {
    if (value is! List) return [];

    final stamps = <TimeStamp>[];
    for (final e in value) {
      if (e == null) continue;
      try {
        stamps.add(TimeStamp.fromJson(Map<String, dynamic>.from(e)));
      } catch (_) {
        // One malformed timestamp (e.g. a non-numeric startTime) should not
        // drop the whole video - this used to throw straight out of
        // Video.fromJson and take the entire video list down with it.
      }
    }
    return stamps;
  }

  Map<String, dynamic> toJson() => {
    'title': title,
    'url': url,
    'quality': quality,
    'headers': normalizeHeaders(headers),
    'subtitles': subtitles?.map((e) => e.toJson()).toList(),
    'audios': audios?.map((e) => e.toJson()).toList(),
    'timeStamps': timeStamps?.map((e) => e.toJson()).toList(),
    if (extraData != null) 'extraData': extraData,
  };
}

/// Ensures HTTP headers (notably `Referer`) follow standard trailing-slash rules.
Map<String, String>? normalizeHeaders(Map<String, String>? headers) {
  if (headers == null) return null;

  final updated = Map<String, String>.from(headers);

  final refererKey = updated.keys.firstWhere(
    (k) => k.toLowerCase() == 'referer',
    orElse: () => '',
  );

  if (refererKey.isNotEmpty) {
    final value = updated[refererKey];
    if (value != null && value.isNotEmpty && !value.endsWith('/')) {
      final uri = Uri.tryParse(value);
      if (uri != null && uri.path.isEmpty && !uri.hasQuery && !uri.hasFragment) {
        updated[refererKey] = '$value/';
      }
    }
  }

  return updated;
}

class TimeStamp {
  String? name;
  double startTime;
  double endTime;

  TimeStamp({this.name, required this.startTime, required this.endTime});

  factory TimeStamp.fromJson(Map<String, dynamic> json) {
    final start = json['startTime'] ?? json['start'];
    final end = json['endTime'] ?? json['end'];
    return TimeStamp(
      name: json['name']?.toString(),
      startTime: (start as num?)?.toDouble() ?? 0.0,
      endTime: (end as num?)?.toDouble() ?? 0.0,
    );
  }

  Map<String, dynamic> toJson() => {
    'name': name,
    'startTime': startTime,
    'endTime': endTime,
  };
}

class Track {
  String? file;
  String? label;
  String? originalName;
  String? nameSuffix;
  String? langTag;
  Map<String, String>? headers;

  Track({
    this.file,
    this.label,
    this.originalName,
    this.nameSuffix,
    this.langTag,
    this.headers,
  });

  Track.fromJson(Map<String, dynamic> json) {
    final rawFile = (json['file'] ?? json['url'])?.toString().trim();
    final rawLabel = (json['originalName'] ?? json['label'] ?? json['lang'] ?? json['language'])
        ?.toString()
        .trim();
    final rawLangTag = json['langTag']?.toString().trim();
    final rawSuffix = json['nameSuffix']?.toString().trim();
    file = (rawFile != null && rawFile.isNotEmpty && rawFile.toLowerCase() != 'null')
        ? rawFile
        : null;
    label = (rawLabel != null && rawLabel.isNotEmpty && rawLabel.toLowerCase() != 'null')
        ? rawLabel
        : null;
    originalName = label;
    nameSuffix = (rawSuffix != null && rawSuffix.isNotEmpty) ? rawSuffix : null;
    langTag = (rawLangTag != null && rawLangTag.isNotEmpty && rawLangTag.toLowerCase() != 'null')
        ? rawLangTag
        : null;
    final rawHeaders = json['headers'];
    if (rawHeaders is Map) {
      final parsedHeaders = <String, String>{};
      rawHeaders.forEach((k, v) {
        final key = k?.toString().trim() ?? '';
        final val = v?.toString().trim() ?? '';
        if (key.isNotEmpty && val.isNotEmpty) {
          parsedHeaders[key] = val;
        }
      });
      if (parsedHeaders.isNotEmpty) {
        headers = parsedHeaders;
      }
    }
  }

  Map<String, dynamic> toJson() => {
        'file': file,
        'label': label,
        if (originalName != null) 'originalName': originalName,
        if (nameSuffix != null) 'nameSuffix': nameSuffix,
        if (langTag != null) 'langTag': langTag,
        if (headers != null && headers!.isNotEmpty) 'headers': headers,
      };
}

final RegExp _nonSubtitleExtRegex = RegExp(
  r'\.(?:jpe?g|png|webp|gif|bmp|ico|avif|svg)(?:$|[?#])',
  caseSensitive: false,
);
final RegExp _trackingQueryParamRegex = RegExp(
  r'^(?:utm_.*|fbclid|gclid|yclid|mc_eid|_|cb|cachebust)$',
  caseSensitive: false,
);
const Map<String, String> _subtitleLangAliases = {
  'en': 'English',
  'eng': 'English',
  'english': 'English',
  'en-us': 'English (US)',
  'en-gb': 'English (UK)',
  'es': 'Spanish',
  'spa': 'Spanish',
  'spanish': 'Spanish',
  'es-419': 'Spanish (Latin America)',
  'es-es': 'Spanish (Spain)',
  'fr': 'French',
  'fra': 'French',
  'fre': 'French',
  'french': 'French',
  'de': 'German',
  'deu': 'German',
  'ger': 'German',
  'german': 'German',
  'it': 'Italian',
  'ita': 'Italian',
  'italian': 'Italian',
  'pt': 'Portuguese',
  'por': 'Portuguese',
  'portuguese': 'Portuguese',
  'pt-br': 'Portuguese (BR)',
  'pob': 'Portuguese (BR)',
  'ru': 'Russian',
  'rus': 'Russian',
  'russian': 'Russian',
  'ja': 'Japanese',
  'jpn': 'Japanese',
  'japanese': 'Japanese',
  'ko': 'Korean',
  'kor': 'Korean',
  'korean': 'Korean',
  'zh': 'Chinese',
  'zho': 'Chinese',
  'chi': 'Chinese',
  'chinese': 'Chinese',
  'zh-cn': 'Chinese (Simplified)',
  'zh-tw': 'Chinese (Traditional)',
  'ar': 'Arabic',
  'ara': 'Arabic',
  'arabic': 'Arabic',
  'hi': 'Hindi',
  'hin': 'Hindi',
  'hindi': 'Hindi',
  'bn': 'Bengali',
  'ben': 'Bengali',
  'bengali': 'Bengali',
  'id': 'Indonesian',
  'ind': 'Indonesian',
  'indonesian': 'Indonesian',
  'ms': 'Malay',
  'msa': 'Malay',
  'may': 'Malay',
  'tr': 'Turkish',
  'tur': 'Turkish',
  'turkish': 'Turkish',
  'vi': 'Vietnamese',
  'vie': 'Vietnamese',
  'vietnamese': 'Vietnamese',
  'th': 'Thai',
  'tha': 'Thai',
  'thai': 'Thai',
  'pl': 'Polish',
  'pol': 'Polish',
  'polish': 'Polish',
  'nl': 'Dutch',
  'nld': 'Dutch',
  'dut': 'Dutch',
  'dutch': 'Dutch',
  'sv': 'Swedish',
  'swe': 'Swedish',
  'swedish': 'Swedish',
  'uk': 'Ukrainian',
  'ukr': 'Ukrainian',
  'ukrainian': 'Ukrainian',
  'fil': 'Filipino',
  'tl': 'Tagalog',
};

/// Trims and rejects empty, literal `"null"`, and image/sprite thumbnail URLs.
String? normalizeSubtitleUrl(String? raw) {
  if (raw == null) return null;
  var s = raw.trim();
  if (s.isEmpty || s.toLowerCase() == 'null') return null;
  if (s.startsWith('//')) {
    s = 'https:$s';
  }
  if (_nonSubtitleExtRegex.hasMatch(s)) return null;
  return s;
}

/// Builds a canonical deduplication key for a subtitle/audio URL or track ID.
String canonicalSubtitleKey(String? raw) {
  final normalized = normalizeSubtitleUrl(raw);
  if (normalized == null) return '';
  if (int.tryParse(normalized) != null) return 'id:$normalized';
  final uri = Uri.tryParse(normalized);
  if (uri == null || (!uri.hasScheme && !normalized.startsWith('file:'))) {
    return normalized.toLowerCase();
  }
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') {
    return uri.toString().split('#').first.toLowerCase();
  }
  final host = uri.host.toLowerCase();
  final hasCustomPort =
      uri.hasPort && !((scheme == 'http' && uri.port == 80) || (scheme == 'https' && uri.port == 443));
  final portPart = hasCustomPort ? ':${uri.port}' : '';
  var path = uri.path.replaceAll(RegExp(r'/{2,}'), '/');
  if (path.length > 1 && path.endsWith('/')) {
    path = path.substring(0, path.length - 1);
  }
  final decodedPath = Uri.decodeFull(path);
  final queryPairs = <String>[];
  if (uri.hasQuery) {
    final entries = uri.queryParametersAll.entries
        .where((e) => !_trackingQueryParamRegex.hasMatch(e.key))
        .toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    for (final entry in entries) {
      final vals = List<String>.from(entry.value)..sort();
      for (final val in vals) {
        queryPairs.add('${Uri.decodeQueryComponent(entry.key)}=${Uri.decodeQueryComponent(val)}');
      }
    }
  }
  final queryPart = queryPairs.isNotEmpty ? '?${queryPairs.join('&')}' : '';
  return '$host$portPart$decodedPath$queryPart';
}

/// Normalizes raw language codes/names while preserving qualifiers like CC, SDH,
/// Forced, or Signs & Songs so legitimate variants remain distinct.
String canonicalSubtitleLabel(String? raw) {
  final trimmed = raw?.trim() ?? '';
  if (trimmed.isEmpty || trimmed.toLowerCase() == 'null') return 'Subtitle';

  final lower = trimmed.toLowerCase();
  final directAlias = _subtitleLangAliases[lower] ??
      _subtitleLangAliases[lower.replaceAll('_', '-')];
  if (directAlias != null) return directAlias;

  final match = RegExp(
    r'^([a-z]{2,3}(?:[-_][a-z0-9]{2,4})?|[a-z]+)(?:\s*[-–(:\[]\s*|\s+)(.+)$',
    caseSensitive: false,
  ).firstMatch(trimmed);
  if (match != null) {
    final baseKey = match.group(1)!.toLowerCase().replaceAll('_', '-');
    final rest = match.group(2)!.replaceAll(RegExp(r'^[\s\-–(\[:]+|[\s\])]+$'), '').trim();
    final mapped = _subtitleLangAliases[baseKey];
    if (mapped != null) {
      if (rest.isEmpty) return mapped;
      // Avoid redundant "English (English)"
      if (rest.toLowerCase() == mapped.toLowerCase() || rest.toLowerCase() == baseKey) {
        return mapped;
      }
      return '$mapped ($rest)';
    }
  }
  return trimmed;
}

/// Deduplicates subtitle/audio tracks by canonical URL/ID while preserving the
/// real extension-provided track name (matching CloudStream's SubtitleData.originalName),
/// headers, and language tag.
List<Track> deduplicateTracks(Iterable<Track>? tracks) {
  if (tracks == null) return <Track>[];
  final result = <Track>[];
  final indexByKey = <String, int>{};

  for (final raw in tracks) {
    final cleanUrl = normalizeSubtitleUrl(raw.file);
    if (cleanUrl == null) continue;
    final key = canonicalSubtitleKey(cleanUrl);
    if (key.isEmpty) continue;
    final rawName = (raw.originalName ?? raw.label)?.trim() ?? '';
    final realLabel = (rawName.isNotEmpty && rawName.toLowerCase() != 'null')
        ? rawName
        : 'Subtitle';
    final existingIdx = indexByKey[key];
    if (existingIdx == null) {
      indexByKey[key] = result.length;
      result.add(
        Track(
          file: cleanUrl,
          label: realLabel,
          originalName: realLabel,
          nameSuffix: raw.nameSuffix,
          langTag: raw.langTag,
          headers: raw.headers == null ? null : Map<String, String>.from(raw.headers!),
        ),
      );
    } else {
      final existing = result[existingIdx];
      final oldLabel = existing.label ?? 'Subtitle';
      if ((oldLabel == 'Subtitle' && realLabel != 'Subtitle') ||
          (realLabel.length > oldLabel.length &&
              !oldLabel.toLowerCase().contains(realLabel.toLowerCase()))) {
        existing.label = realLabel;
        existing.originalName = realLabel;
      }
      existing.langTag ??= raw.langTag;
      if ((existing.headers == null || existing.headers!.isEmpty) &&
          raw.headers != null &&
          raw.headers!.isNotEmpty) {
        existing.headers = Map<String, String>.from(raw.headers!);
      }
    }
  }
  return result;
}
