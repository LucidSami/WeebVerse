import 'DEpisode.dart';

class DMedia {
  String? title;
  String? url;
  String? cover;
  String? description;
  String? author;
  String? artist;
  List<String>? genre;
  List<DEpisode>? episodes;
  String? memo;
  String? tvType;
  int? year;
  bool? isMovie;
  List<dynamic>? seasonNames;

  DMedia({
    this.title,
    this.url,
    this.cover,
    this.description,
    this.author,
    this.artist,
    this.genre,
    this.episodes,
    this.memo,
    this.tvType,
    this.year,
    this.isMovie,
    this.seasonNames,
  });

  static String? _sanitizeCover(dynamic raw) {
    if (raw == null) return null;
    var s = raw.toString().trim();
    if (s.isEmpty) return null;
    if (s.startsWith('//')) {
      s = 'https:$s';
    }
    return s;
  }

  factory DMedia.fromJson(Map<String, dynamic> json) {
    final rawCover = json['cover'] ??
        json['thumbnail_url'] ??
        json['thumbnailUrl'] ??
        json['posterUrl'] ??
        json['poster'] ??
        json['thumbnail'] ??
        json['image'] ??
        json['imageUrl'] ??
        json['coverImage'];

    final rawYear = json['year'];
    final parsedYear = rawYear is num
        ? rawYear.toInt()
        : int.tryParse(rawYear?.toString() ?? '');
    final rawTvType = json['tvType']?.toString();
    final rawIsMovie = json['isMovie'] is bool ? json['isMovie'] as bool : null;

    return DMedia(
      title: json['title'] ?? json['name'],
      url: json['url'],
      cover: _sanitizeCover(rawCover),
      description: json['description'],
      artist: json['artist'],
      author: json['author'],
      genre: json['genre'] is List
          ? List<String>.from(json['genre'])
          : const [],
      episodes: _parseEpisodes(json['episodes']),
      memo: json['memo']?.toString(),
      tvType: (rawTvType != null && rawTvType.isNotEmpty) ? rawTvType : null,
      year: parsedYear,
      isMovie: rawIsMovie,
    );
  }

  factory DMedia.fromCs(Map<String, dynamic> json) {
    final String? mediaTitle = (json['title'] ?? json['name'])?.toString();
    final parsedEpisodes = <DEpisode>[];
    if (json['episodes'] is List) {
      for (final e in (json['episodes'] as List)) {
        if (e == null) continue;
        try {
          final epJson = Map<String, dynamic>.from(e as Map);
          parsedEpisodes.add(DEpisode.fromCs(epJson));
        } catch (_) {}
      }
    }

    var finalEpisodes = parsedEpisodes;
    if (finalEpisodes.length > 1) {
      final hasDistinctSeasons = finalEpisodes
              .map((e) => (e.season ?? '').trim())
              .where((s) => s.isNotEmpty)
              .toSet()
              .length >
          1;
      if (!hasDistinctSeasons) {
        final firstNum = double.tryParse(finalEpisodes.first.episodeNumber) ?? 0;
        final lastNum = double.tryParse(finalEpisodes.last.episodeNumber) ?? 0;
        if (firstNum > lastNum) {
          finalEpisodes = finalEpisodes.reversed.toList();
        }
      } else {
        // Order per season independently so S2E10..S2E1 or [S2, S1] stays clean.
        final bySeason = <String, List<DEpisode>>{};
        for (final ep in finalEpisodes) {
          final key = (ep.season ?? '').trim();
          bySeason.putIfAbsent(key, () => []).add(ep);
        }
        final orderedKeys = bySeason.keys.toList();
        final numericKeys = orderedKeys
            .where((k) => int.tryParse(k) != null)
            .toList();
        if (numericKeys.length == orderedKeys.length &&
            numericKeys.length > 1) {
          orderedKeys.sort((a, b) => int.parse(a).compareTo(int.parse(b)));
        }
        final rebuilt = <DEpisode>[];
        for (final key in orderedKeys) {
          var group = bySeason[key]!;
          if (group.length > 1) {
            final firstNum = double.tryParse(group.first.episodeNumber) ?? 0;
            final lastNum = double.tryParse(group.last.episodeNumber) ?? 0;
            if (firstNum > lastNum) {
              group = group.reversed.toList();
            }
          }
          rebuilt.addAll(group);
        }
        finalEpisodes = rebuilt;
      }
    }

    final rawCover = json['cover'] ??
        json['thumbnail_url'] ??
        json['thumbnailUrl'] ??
        json['posterUrl'] ??
        json['poster'];

    final rawYear = json['year'];
    final parsedYear = rawYear is num
        ? rawYear.toInt()
        : int.tryParse(rawYear?.toString() ?? '');

    return DMedia(
      title: mediaTitle,
      url: json['url']?.toString(),
      cover: _sanitizeCover(rawCover),
      description: json['description']?.toString(),
      artist: json['artist']?.toString(),
      author: json['author']?.toString(),
      genre: json['genre'] is List
          ? List<String>.from((json['genre'] as List).map((e) => e.toString()))
          : const [],
      episodes: finalEpisodes,
      tvType: json['tvType']?.toString(),
      year: parsedYear,
      isMovie: json['isMovie'] as bool?,
      seasonNames: json['seasonNames'] as List<dynamic>?,
    );
  }

  static List<DEpisode> _parseEpisodes(dynamic value) {
    if (value is! List) return [];

    final episodes = <DEpisode>[];
    for (final e in value) {
      if (e == null) continue;
      try {
        episodes.add(DEpisode.fromJson(Map<String, dynamic>.from(e)));
      } catch (_) {
        // One malformed chapter entry should not take down the whole
        // media's episode list.
      }
    }
    return episodes;
  }

  factory DMedia.withUrl(String url) {
    return DMedia(
      title: '',
      url: url,
      cover: '',
      description: '',
      artist: '',
      author: '',
      genre: [],
      episodes: [],
    );
  }

  Map<String, dynamic> toJson() => {
    'title': title,
    'url': url,
    'cover': cover,
    'thumbnail_url': cover,
    'description': description,
    'author': author,
    'artist': artist,
    'genre': genre,
    'episodes': episodes?.map((e) => e.toJson()).toList(),
    'memo': memo,
    if (tvType != null) 'tvType': tvType,
    if (year != null) 'year': year,
    if (isMovie != null) 'isMovie': isMovie,
    if (seasonNames != null) 'seasonNames': seasonNames,
  };
}
