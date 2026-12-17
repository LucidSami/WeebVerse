import 'Video.dart';

class DEpisode {
  String? url;
  String? name;
  String? originalName;
  String? title;
  String? dateUpload;
  String? originalDateUpload;
  String? scanlator;
  String? season;
  String? thumbnail;
  String? description;
  bool? filler;
  String episodeNumber;
  String? originalEpisodeNumber;
  String? memo;
  String? rating;
  int? runTime;
  List<DEpisode>? siblings;
  List<Video>? servers;

  DEpisode({
    this.url,
    this.name,
    this.originalName,
    this.title,
    this.dateUpload,
    this.originalDateUpload,
    this.scanlator,
    this.season,
    this.thumbnail,
    this.description,
    this.filler,
    required this.episodeNumber,
    this.originalEpisodeNumber,
    this.memo,
    this.rating,
    this.runTime,
    this.siblings,
    this.servers,
  });

  static String? formatRating(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final lower = trimmed.toLowerCase();
    if (lower == 'null' || lower == 'nan' || lower == 'infinity') {
      return null;
    }
    final parsed = double.tryParse(trimmed);
    if (parsed != null) {
      if (!parsed.isFinite || parsed <= 0) return null;
      return parsed.toStringAsFixed(1);
    }
    return trimmed;
  }

  static String _formatEpisodeNumber(dynamic raw) {
    if (raw == null) return '';
    final parsed = double.tryParse(raw.toString().trim());
    if (parsed == null) return raw.toString().trim();
    if (parsed == parsed.toInt()) return parsed.toInt().toString();
    final str = parsed.toString();
    final decimalPart = str.contains('.') ? str.split('.').last : '';
    return decimalPart.length > 6 ? parsed.toStringAsFixed(4) : str;
  }

  factory DEpisode.fromJson(Map<String, dynamic> json) {
    double? episodeNum =
        double.tryParse(json['episodeNumber']?.toString() ?? '') ??
        double.tryParse(json['episode_number']?.toString() ?? '');

    String episodeStr;
    if (episodeNum != null) {
      if (episodeNum == episodeNum.toInt()) {
        episodeStr = episodeNum.toInt().toString();
      } else {
        // Limit decimal places to avoid floating-point noise
        // like "0.10000000149011612" which causes issues downstream
        final raw = episodeNum.toString();
        final decimalPart = raw.contains('.') ? raw.split('.').last : '';
        episodeStr = decimalPart.length > 6
            ? episodeNum.toStringAsFixed(4)
            : raw;
      }
    } else {
      episodeStr = '';
    }
    final rawName = json['name']?.toString();
    final rawOrigName = json['original_name']?.toString() ??
        json['originalName']?.toString() ??
        rawName;
    final rawDate =
        json['dateUpload']?.toString() ?? json['date_upload']?.toString();

    return DEpisode(
      url: json['url']?.toString(),
      name: rawName,
      originalName: rawOrigName,
      title: json['title']?.toString(),
      dateUpload: rawDate,
      originalDateUpload: rawDate,
      scanlator: json['scanlator']?.toString(),
      season: json['season']?.toString(),
      thumbnail: (json['thumbnail'] ?? json['preview_url'])?.toString(),
      description: json['description']?.toString(),
      filler: (json['filler'] ?? json['fillermark']) as bool?,
      episodeNumber: episodeStr,
      originalEpisodeNumber: json['episode_number']?.toString() ??
          json['episodeNumber']?.toString() ??
          episodeStr,
      memo: json['memo']?.toString(),
      rating: formatRating(json['rating']?.toString()),
      runTime: (json['runTime'] ?? json['runtime']) is num
          ? ((json['runTime'] ?? json['runtime']) as num).toInt()
          : int.tryParse((json['runTime'] ?? json['runtime'])?.toString() ?? ''),
    );
  }

  factory DEpisode.fromCs(Map<String, dynamic> json) {
    final extraData = json['extraData'] is Map
        ? Map<String, dynamic>.from(json['extraData'] as Map)
        : null;
    final episodeGroup = extraData?['episodeGroup']?.toString().trim();
    final rawSeason = (json['season'] ?? extraData?['season'])?.toString().trim();
    final validSeason =
        (rawSeason != null && rawSeason.isNotEmpty && rawSeason != 'null')
            ? rawSeason
            : null;
    final rawScanlator = json['scanlator']?.toString().trim();
    final resolvedScanlator = (rawScanlator != null && rawScanlator.isNotEmpty)
        ? rawScanlator
        : (episodeGroup != null && episodeGroup.isNotEmpty)
            ? episodeGroup
            : null;

    final rawNum = json['episodeNumber'] ?? json['episode'] ?? '1';
    final formattedNum = _formatEpisodeNumber(rawNum);
    final rawDate =
        json['dateUpload']?.toString() ?? json['date_upload']?.toString();
    final rawRunTime =
        json['runTime'] ?? json['runtime'] ?? extraData?['runTime'];
    final parsedRunTime = rawRunTime is num
        ? rawRunTime.toInt()
        : int.tryParse(rawRunTime?.toString() ?? '');

    return DEpisode(
      url: (json['dataUrl'] ?? json['url'])?.toString(),
      name: json['name']?.toString(),
      originalName: (json['original_name'] ?? json['name'])?.toString(),
      title: json['title']?.toString(),
      dateUpload: rawDate,
      originalDateUpload: rawDate,
      scanlator: resolvedScanlator,
      season: validSeason,
      thumbnail: (json['thumbnail'] ??
              json['posterUrl'] ??
              extraData?['thumbnail'])
          ?.toString(),
      description: json['description']?.toString(),
      memo: (json['memo'] ?? json['description'])?.toString(),
      filler: json['filler'] as bool?,
      episodeNumber: formattedNum.isNotEmpty ? formattedNum : '1',
      originalEpisodeNumber: rawNum.toString(),
      rating: formatRating(json['rating']?.toString()),
      runTime: parsedRunTime,
    );
  }

  Map<String, dynamic> toJson() => {
    'url': url,
    'name': name,
    'original_name': originalName ?? name,
    'title': title,
    'dateUpload': dateUpload,
    'date_upload': dateUpload,
    'scanlator': scanlator,
    'season': season,
    'thumbnail': thumbnail,
    'description': description,
    'filler': filler,
    'episodeNumber': episodeNumber,
    'episode_number': originalEpisodeNumber ?? episodeNumber,
    'memo': memo,
    'rating': rating,
    if (runTime != null) 'runTime': runTime,
  };
}
