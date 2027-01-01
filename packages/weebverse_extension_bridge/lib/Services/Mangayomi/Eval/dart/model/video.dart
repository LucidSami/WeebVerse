import '../../javascript/http.dart';

import '../../../../../Models/Video.dart'
    show canonicalSubtitleKey, normalizeSubtitleUrl;

class Video {
  String url;
  String quality;
  String originalUrl;
  Map<String, String>? headers;
  List<Track>? subtitles;
  List<Track>? audios;

  Video(
    this.url,
    this.quality,
    this.originalUrl, {
    this.headers,
    this.subtitles,
    this.audios,
  });

  factory Video.fromJson(Map<String, dynamic> json) {
    final rawUrl = (json['url'] ?? json['videoUrl'] ?? json['file'] ?? json['link'])?.toString().trim() ?? '';
    final rawQuality = (json['quality'] != null && json['quality'].toString().trim().isNotEmpty)
        ? json['quality'].toString().trim()
        : 'Default';
    final rawOriginalUrl = (json['originalUrl'] != null && json['originalUrl'].toString().trim().isNotEmpty)
        ? json['originalUrl'].toString().trim()
        : rawUrl;
    return Video(
      rawUrl,
      rawQuality,
      rawOriginalUrl,
      headers: (json['headers'] as Map?)?.toMapStringString,
      subtitles: _parseTracks(json['subtitles']),
      audios: _parseTracks(json['audios']),
    );
  }

  static List<Track> _parseTracks(dynamic value) {
    if (value is! List) return [];
    final tracks = <Track>[];
    final seen = <String>{};
    for (final e in value) {
      if (e == null) continue;
      try {
        if (e is Map) {
          final t = Track.fromJson(Map<String, dynamic>.from(e));
          final clean = normalizeSubtitleUrl(t.file);
          final key = canonicalSubtitleKey(clean);
          if (clean != null && key.isNotEmpty && seen.add(key)) {
            final rawLabel = t.label?.trim();
            final realLabel = (rawLabel != null && rawLabel.isNotEmpty && rawLabel.toLowerCase() != 'null')
                ? rawLabel
                : 'Subtitle';
            tracks.add(Track(file: clean, label: realLabel));
          }
        }
      } catch (_) {}
    }
    return tracks;
  }

  Map<String, dynamic> toJson() => {
    'url': url,
    'quality': quality,
    'originalUrl': originalUrl,
    'headers': headers,
    'subtitles': subtitles?.map((e) => e.toJson()).toList(),
    'audios': audios?.map((e) => e.toJson()).toList(),
  };
}

class Track {
  String? file;
  String? label;

  Track({this.file, this.label});

  Track.fromJson(Map<String, dynamic> json) {
    final rawFile = (json['file'] ?? json['url'])?.toString().trim();
    final rawLabel = (json['label'] ?? json['lang'] ?? json['language'])
        ?.toString()
        .trim();
    file = (rawFile != null && rawFile.isNotEmpty && rawFile.toLowerCase() != 'null')
        ? rawFile
        : null;
    label = (rawLabel != null && rawLabel.isNotEmpty && rawLabel.toLowerCase() != 'null')
        ? rawLabel
        : null;
  }

  Map<String, dynamic> toJson() => {'file': file, 'label': label};
}
