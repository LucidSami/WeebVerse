import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:weebverse_extension_bridge/weebverse_extension_bridge.dart';

import '../../DataClass/Anime.dart';
import '../../DataClass/Author.dart';
import '../../DataClass/Media.dart';
import '../../DataClass/SearchResults.dart';
import '../../Preferences/PrefManager.dart';
import '../../Services/Api/Queries.dart';
import '../../Services/ApiCacheManager.dart';
import '../Anilist/Data/fuzzyData.dart';
import '../Anilist/Data/media.dart' as anilist_api;
import 'Simkl.dart';
import 'SimklStrings.dart';
import 'SimklSyncManager.dart';

class SimklQueries implements Queries {
  static const String homePageCacheKey = 'simkl_home_page';
  static const String moviesPageCacheKey = 'simkl_movies_page';
  static const String seriesPageCacheKey = 'simkl_series_page';
  static const String calendarCacheKey = 'simkl_calendar';

  Map<String, String> _headers({bool includeAuth = true}) => {
        'Content-Type': 'application/json',
        'simkl-api-key': SimklStrings.clientId,
        if (includeAuth && Simkl.token.value.isNotEmpty)
          'Authorization': 'Bearer ${Simkl.token.value}',
      };

  Future<dynamic> _getJson(
    String path, {
    bool requireAuth = false,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final uri = Uri.parse('${SimklStrings.apiBase}$path');
    final res = await http
        .get(uri, headers: _headers(includeAuth: requireAuth || Simkl.token.value.isNotEmpty))
        .timeout(timeout);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception('Simkl GET $path failed (${res.statusCode})');
    }
    if (res.body.trim().isEmpty) return null;
    return jsonDecode(res.body);
  }

  Future<dynamic> _postJson(
    String path, {
    Map<String, dynamic>? body,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final uri = Uri.parse('${SimklStrings.apiBase}$path');
    final res = await http
        .post(
          uri,
          headers: _headers(includeAuth: true),
          body: body != null ? jsonEncode(body) : null,
        )
        .timeout(timeout);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception('Simkl POST $path failed (${res.statusCode})');
    }
    if (res.body.trim().isEmpty) return null;
    return jsonDecode(res.body);
  }

  static int? _toInt(dynamic v) {
    if (v == null) return null;
    if (v is int) return v;
    if (v is num) return v.toInt();
    return int.tryParse(v.toString().trim());
  }

  static double? _toDouble(dynamic v) {
    if (v == null) return null;
    if (v is double) return v;
    if (v is num) return v.toDouble();
    return double.tryParse(v.toString().trim());
  }

  static FuzzyDate? _parseDate(dynamic raw) {
    final s = raw?.toString().trim();
    if (s == null || s.isEmpty || s == 'null') return null;
    final parsed = DateTime.tryParse(s);
    if (parsed != null) {
      return FuzzyDate(
        year: parsed.year,
        month: parsed.month,
        day: parsed.day,
      );
    }
    final yearMatch = RegExp(r'\b(19|20)\d{2}\b').firstMatch(s);
    if (yearMatch != null) {
      return FuzzyDate(year: int.tryParse(yearMatch.group(0)!));
    }
    return null;
  }

  Media? parseSimklMedia(
    Map<String, dynamic> raw, {
    String? forceSimklType,
  }) {
    Map<String, dynamic> item = raw;
    String? resolvedType = forceSimklType;

    if (raw['movie'] is Map) {
      item = Map<String, dynamic>.from(raw['movie'] as Map);
      resolvedType ??= 'movies';
    } else if (raw['show'] is Map) {
      item = Map<String, dynamic>.from(raw['show'] as Map);
      resolvedType ??= 'shows';
    } else if (raw['anime'] is Map) {
      item = Map<String, dynamic>.from(raw['anime'] as Map);
      resolvedType ??= 'shows';
    }

    final ids = item['ids'] is Map
        ? Map<String, dynamic>.from(item['ids'] as Map)
        : <String, dynamic>{};

    final simklId = _toInt(ids['simkl_id'] ?? ids['simkl'] ?? item['id']);
    if (simklId == null || simklId <= 0) return null;

    final rawEndpointType =
        (resolvedType ?? item['endpoint_type'] ?? raw['endpoint_type'] ?? '')
            .toString()
            .toLowerCase();
    final isMovie = rawEndpointType == 'movie' ||
        rawEndpointType == 'movies' ||
        raw['type']?.toString().toLowerCase() == 'movie';
    final simklType = isMovie ? 'movies' : 'shows';

    final title =
        (item['title'] ?? item['en_title'] ?? item['name'] ?? 'Unknown Title')
            .toString()
            .trim();
    final year = _toInt(item['year']);
    final poster = SimklStrings.posterUrl(
      (item['poster'] ?? raw['poster'])?.toString(),
    );
    final fanart = SimklStrings.fanartUrl(
      (item['fanart'] ?? raw['fanart'])?.toString(),
    );

    final ratingsMap = item['ratings'] is Map
        ? Map<String, dynamic>.from(item['ratings'] as Map)
        : (raw['ratings'] is Map
            ? Map<String, dynamic>.from(raw['ratings'] as Map)
            : null);

    double? simklScore;
    int? simklVotes;
    double? imdbScore;
    int? imdbVotes;
    double? malScore;

    if (ratingsMap != null) {
      if (ratingsMap['simkl'] is Map) {
        final s = ratingsMap['simkl'] as Map;
        simklScore = _toDouble(s['rating']);
        simklVotes = _toInt(s['votes']);
      }
      if (ratingsMap['imdb'] is Map) {
        final im = ratingsMap['imdb'] as Map;
        imdbScore = _toDouble(im['rating']);
        imdbVotes = _toInt(im['votes']);
      }
      if (ratingsMap['mal'] is Map) {
        final m = ratingsMap['mal'] as Map;
        malScore = _toDouble(m['rating']);
      }
    }
    simklScore ??= _toDouble(item['rating'] ?? raw['rating']);
    imdbScore ??= _toDouble(item['imdb_rating'] ?? raw['imdb_rating']);

    final primaryRating = simklScore ?? imdbScore ?? malScore;
    final meanScore =
        primaryRating != null && primaryRating > 0 ? (primaryRating * 10).round() : null;

    final idImdb = ids['imdb']?.toString().trim();
    final idTmdb = _toInt(ids['tmdb']);
    final idMal = _toInt(ids['mal']);

    final runtimeMinutes = _toInt(item['runtime'] ?? raw['runtime']);
    final totalEpisodes = _toInt(
      item['total_episodes'] ?? raw['total_episodes_count'] ?? item['aired_episodes'],
    );
    final totalSeasons = _toInt(item['seasons_count'] ?? item['total_seasons']);

    final watchedEpisodes = <String>[];
    int? highestSeason;
    int? highestEpisodeInSeason;
    if (raw['seasons'] is List) {
      for (final sEntry in raw['seasons'] as List) {
        if (sEntry is! Map) continue;
        final sNum = _toInt(sEntry['number']);
        if (sNum == null || sNum <= 0) continue;
        if (sEntry['episodes'] is List) {
          for (final epEntry in sEntry['episodes'] as List) {
            if (epEntry is! Map) continue;
            final epNum = _toInt(epEntry['number']);
            if (epNum == null || epNum <= 0) continue;
            watchedEpisodes.add('S${sNum}E$epNum');
            if (highestSeason == null ||
                sNum > highestSeason ||
                (sNum == highestSeason &&
                    (highestEpisodeInSeason == null ||
                        epNum > highestEpisodeInSeason))) {
              highestSeason = sNum;
              highestEpisodeInSeason = epNum;
            }
          }
        }
      }
    }

    final rawListStatus = raw['status']?.toString();
    final userStatus = rawListStatus != null && rawListStatus.isNotEmpty
        ? SimklStrings.fromSimklStatus(rawListStatus)
        : null;
    final userScore = _toInt(raw['user_rating']) ?? 0;

    int? userProgress = highestEpisodeInSeason;
    if (isMovie && userStatus == 'COMPLETED') {
      userProgress = 1;
    } else if (!isMovie && userProgress == null) {
      final watchedCount = _toInt(raw['watched_episodes_count']);
      if (watchedCount != null && watchedCount > 0) {
        userProgress = watchedCount;
      }
      final nextToWatch = raw['next_to_watch']?.toString();
      if (nextToWatch != null) {
        final match = RegExp(r'S(\d+)E(\d+)', caseSensitive: false)
            .firstMatch(nextToWatch);
        if (match != null) {
          final nextSeason = int.tryParse(match.group(1)!);
          final nextEp = int.tryParse(match.group(2)!);
          if (nextSeason != null && nextEp != null) {
            highestSeason ??= nextSeason;
            if (nextEp > 1) {
              userProgress = nextEp - 1;
            } else if (nextSeason > 1 && nextEp == 1) {
              highestSeason = nextSeason;
              userProgress = 0;
            }
          }
        }
      }
    }

    final genresList = (item['genres'] is List)
        ? (item['genres'] as List).map((g) => g.toString()).toList()
        : <String>[];

    final externalLinks = <anilist_api.MediaExternalLink>[
      anilist_api.MediaExternalLink(
        site: 'Simkl',
        url: 'https://simkl.com/$simklType/$simklId',
      ),
      if (idImdb != null && idImdb.isNotEmpty)
        anilist_api.MediaExternalLink(
          site: 'IMDb',
          url: 'https://www.imdb.com/title/$idImdb/',
        ),
      if (idTmdb != null && idTmdb > 0)
        anilist_api.MediaExternalLink(
          site: 'TMDB',
          url: isMovie
              ? 'https://www.themoviedb.org/movie/$idTmdb'
              : 'https://www.themoviedb.org/tv/$idTmdb',
        ),
    ];

    String? trailerUrl;
    if (item['trailers'] is List && (item['trailers'] as List).isNotEmpty) {
      for (final tr in item['trailers'] as List) {
        if (tr is Map && tr['youtube'] != null) {
          final yt = tr['youtube'].toString().trim();
          if (yt.isNotEmpty) {
            trailerUrl = 'https://www.youtube.com/watch?v=$yt';
            break;
          }
        }
      }
    }

    final directorList = (item['director']?.toString().trim().isNotEmpty == true)
        ? item['director'].toString().trim()
        : null;
    final networkName = (item['network']?.toString().trim().isNotEmpty == true)
        ? item['network'].toString().trim()
        : null;
    final cert =
        (item['certification']?.toString().trim().isNotEmpty == true)
            ? item['certification'].toString().trim()
            : null;

    final startDate =
        _parseDate(item['first_aired'] ?? item['released']) ??
            (year != null ? FuzzyDate(year: year) : null);

    final airingStatus = switch (item['status']?.toString().toLowerCase()) {
      'ended' || 'released' => 'FINISHED',
      'airing' || 'returning series' || 'ongoing' => 'RELEASING',
      'tba' || 'upcoming' => 'NOT YET RELEASED',
      'canceled' || 'cancelled' => 'CANCELLED',
      _ => isMovie && year != null ? 'FINISHED' : item['status']?.toString().toUpperCase(),
    };

    final staffList = <author>[
      if (directorList != null)
        author(
          id: 0,
          name: directorList,
          role: 'Director',
        ),
    ];

    final recommendations = <Media>[];
    if (item['users_recommendations'] is List) {
      for (final rec in item['users_recommendations'] as List) {
        if (rec is! Map) continue;
        final parsedRec = parseSimklMedia(
          Map<String, dynamic>.from(rec),
          forceSimklType: simklType,
        );
        if (parsedRec != null) recommendations.add(parsedRec);
      }
    }

    final relations = <Media>[];
    if (item['relations'] is List) {
      for (final rel in item['relations'] as List) {
        if (rel is! Map) continue;
        final parsedRel = parseSimklMedia(Map<String, dynamic>.from(rel));
        if (parsedRel != null) {
          parsedRel.relation = rel['relation_type']?.toString().toUpperCase();
          relations.add(parsedRel);
        }
      }
    }

    return Media(
      id: simklId,
      simkl: true,
      simklType: simklType,
      name: title,
      nameRomaji: title,
      userPreferredName: title,
      nameNative: item['country']?.toString(),
      cover: poster ?? fanart,
      banner: fanart ?? poster,
      description: item['overview']?.toString(),
      format: isMovie ? 'MOVIE' : 'TV',
      status: airingStatus,
      countryOfOrigin: item['country']?.toString(),
      genres: genresList,
      meanScore: meanScore,
      simklScore: simklScore,
      simklVotes: simklVotes,
      imdbScore: imdbScore,
      imdbVotes: imdbVotes,
      malScore: malScore,
      idMAL: idMal,
      idImdb: idImdb,
      idTmdb: idTmdb,
      totalSeasons: totalSeasons,
      userSeason: highestSeason,
      userProgress: userProgress,
      userStatus: userStatus,
      userScore: userScore,
      simklWatchedEpisodes: watchedEpisodes.isEmpty ? null : watchedEpisodes,
      certification: cert,
      network: networkName,
      director: directorList,
      runtimeMinutes: runtimeMinutes,
      startDate: startDate,
      trailer: trailerUrl,
      externalLinks: externalLinks,
      staff: staffList.isEmpty ? null : staffList,
      recommendations: recommendations.isEmpty ? null : recommendations,
      relations: relations.isEmpty ? null : relations,
      shareLink: 'https://simkl.com/$simklType/$simklId',
      anime: Anime(
        totalEpisodes: isMovie ? 1 : totalEpisodes,
        episodeDuration: runtimeMinutes,
        seasonYear: year,
        season: year?.toString(),
      ),
    );
  }

  List<Media> _parseList(dynamic decoded, {String? forceSimklType}) {
    if (decoded is! List) return const [];
    final out = <Media>[];
    for (final e in decoded) {
      if (e is! Map) continue;
      final media = parseSimklMedia(
        Map<String, dynamic>.from(e),
        forceSimklType: forceSimklType,
      );
      if (media != null) out.add(media);
    }
    return out;
  }

  @visibleForTesting
  static ({int movies, int episodes}) parseStatsCounts(
    Map<String, dynamic> stats,
  ) {
    final moviesMap = stats['movies'] is Map ? stats['movies'] as Map : null;
    final movies =
        _toInt(
          (moviesMap?['completed'] as Map?)?['count'] ??
              moviesMap?['watched_count'],
        ) ??
        0;

    final tvMap = stats['tv'] is Map ? stats['tv'] as Map : null;
    int? episodes = _toInt(
      tvMap?['watched_episodes'] ?? tvMap?['episodes_watched'],
    );
    if ((episodes == null || episodes <= 0) && tvMap != null) {
      var sum = 0;
      for (final bucket in const ['watching', 'completed', 'hold', 'dropped']) {
        final b = tvMap[bucket];
        if (b is Map) {
          sum +=
              _toInt(b['watched_episodes_count'] ?? b['watched_episodes']) ??
              0;
        }
      }
      episodes = sum > 0
          ? sum
          : (_toInt((tvMap['completed'] as Map?)?['count']) ?? 0);
    }

    return (movies: movies, episodes: episodes ?? 0);
  }

  @override
  Future<bool>? getUserData({bool force = false}) async {
    if (Simkl.token.value.isEmpty) return false;
    try {
      final settings = await _postJson('/users/settings');
      if (settings is Map<String, dynamic>) {
        final user = settings['user'] is Map
            ? Map<String, dynamic>.from(settings['user'] as Map)
            : null;
        final account = settings['account'] is Map
            ? Map<String, dynamic>.from(settings['account'] as Map)
            : null;

        final name = user?['name']?.toString() ?? '';
        final avatar = user?['avatar']?.toString() ?? '';
        final id = _toInt(account?['id']) ?? -1;

        if (name.isNotEmpty) {
          Simkl.username.value = name;
          saveData(PrefName.simklUsername, name);
        }
        if (avatar.isNotEmpty) {
          Simkl.avatar.value = avatar;
          saveData(PrefName.simklAvatar, avatar);
        }
        if (id > 0) {
          Simkl.userid = id;
          saveData(PrefName.simklUserId, id);
          try {
            final stats = await _postJson('/users/$id/stats');
            if (stats is Map<String, dynamic>) {
              final counts = parseStatsCounts(stats);
              Simkl.moviesWatched.value = counts.movies;
              Simkl.chapterRead = counts.movies;
              Simkl.episodesWatched = counts.episodes;
              saveData(PrefName.simklMoviesWatched, counts.movies);
              saveData(PrefName.simklEpisodesWatched, counts.episodes);
              Simkl.notifyStatsChanged();
            }
          } catch (_) {}
        }
        Simkl.isInitialized.value = true;
        return true;
      }
    } catch (e) {
      debugPrint('Simkl getUserData error: $e');
    }
    return false;
  }

  @override
  Future<Media?>? getMedia(int id, {bool mal = false, bool? isAnime}) async {
    return mediaDetails(
      Media(
        id: id,
        simkl: true,
        simklType: isAnime == false ? 'shows' : 'movies',
        nameRomaji: '',
        userPreferredName: '',
      ),
    );
  }

  @override
  Future<Media?>? mediaDetails(Media media, {bool force = false}) async {
    final typePath = media.isSimklMovie ? 'movies' : 'tv';
    final cacheKey = 'simkl_detail_${typePath}_${media.id}';
    if (!force) {
      final cached = ApiCacheManager.instance.get<Map<String, dynamic>>(cacheKey);
      if (cached != null) {
        final decoded = Media.fromJson(cached);
        SimklSyncManager.instance.applyToMedia(decoded);
        return decoded;
      }
    }

    try {
      final data = await _getJson(
        '/$typePath/${media.id}?extended=full&client_id=${SimklStrings.clientId}',
      );
      if (data is Map<String, dynamic>) {
        final detailed = parseSimklMedia(
          data,
          forceSimklType: media.isSimklMovie ? 'movies' : 'shows',
        );
        if (detailed != null) {
          detailed.userStatus ??= media.userStatus;
          detailed.userScore = (detailed.userScore == null || detailed.userScore == 0)
              ? media.userScore
              : detailed.userScore;
          detailed.userProgress ??= media.userProgress;
          detailed.userSeason ??= media.userSeason;
          detailed.simklWatchedEpisodes ??= media.simklWatchedEpisodes;

          await _overlayUserListState(detailed);
          SimklSyncManager.instance.applyToMedia(detailed);
          ApiCacheManager.instance.set(
            cacheKey,
            detailed.toJson(),
            ttl: const Duration(minutes: 10),
          );
          return detailed;
        }
      }
    } catch (e) {
      debugPrint('Simkl mediaDetails error: $e');
    }
    SimklSyncManager.instance.applyToMedia(media);
    return media;
  }

  Future<void> _overlayUserListState(Media target) async {
    if (Simkl.token.value.isEmpty) return;
    try {
      final lists = await getMediaLists(
        anime: target.isSimklMovie,
        userId: Simkl.userid ?? 0,
      );
      for (final items in lists.values) {
        for (final entry in items) {
          if (entry.id == target.id) {
            target.userStatus = entry.userStatus ?? target.userStatus;
            target.userScore = entry.userScore ?? target.userScore;
            target.userProgress = entry.userProgress ?? target.userProgress;
            target.userSeason = entry.userSeason ?? target.userSeason;
            target.simklWatchedEpisodes =
                entry.simklWatchedEpisodes ?? target.simklWatchedEpisodes;
            return;
          }
        }
      }
    } catch (_) {}
  }

  /// Fetches full season + episode metadata from `/tv/episodes/{id}`.
  Future<Map<int, List<DEpisode>>> getEpisodesBySeason(
    Media media, {
    bool force = false,
  }) async {
    if (media.isSimklMovie) return const {};
    final cacheKey = 'simkl_episodes_${media.id}';
    dynamic data;
    if (!force) {
      data = ApiCacheManager.instance.get<List<dynamic>>(cacheKey);
    }
    if (data == null) {
      data = await _getJson(
        '/tv/episodes/${media.id}?extended=full&client_id=${SimklStrings.clientId}',
      );
      if (data is List) {
        ApiCacheManager.instance.set(
          cacheKey,
          data,
          ttl: const Duration(minutes: 30),
        );
      }
    }

    if (data is! List) return const {};
    final bySeason = <int, List<DEpisode>>{};
    for (final raw in data) {
      if (raw is! Map) continue;
      if (raw['type']?.toString().toLowerCase() == 'special') continue;
      final season = _toInt(raw['season']) ?? 1;
      final episodeNum = _toInt(raw['episode']);
      if (season <= 0 || episodeNum == null || episodeNum <= 0) continue;

      bySeason.putIfAbsent(season, () => []).add(
        DEpisode(
          episodeNumber: episodeNum.toString(),
          originalEpisodeNumber: episodeNum.toString(),
          name: raw['title']?.toString(),
          title: raw['title']?.toString(),
          season: season.toString(),
          description: raw['description']?.toString(),
          thumbnail: SimklStrings.episodeThumbUrl(raw['img']?.toString()),
          dateUpload: raw['date']?.toString(),
          rating: raw['rating']?.toString(),
        ),
      );
    }
    for (final eps in bySeason.values) {
      eps.sort(
        (a, b) => (int.tryParse(a.episodeNumber) ?? 0)
            .compareTo(int.tryParse(b.episodeNumber) ?? 0),
      );
    }
    return bySeason;
  }

  @override
  Future<Map<String, List<Media>>>? initHomePage({bool force = false}) async {
    if (!force) {
      final cached = ApiCacheManager.instance.get<Map<String, dynamic>>(homePageCacheKey);
      if (cached != null) {
        try {
          final decoded = MediaMapWrapper.fromJson(cached).mediaMap;
          for (final list in decoded.values) {
            for (final m in list) {
              SimklSyncManager.instance.applyToMedia(m);
            }
          }
          return decoded;
        } catch (_) {}
      }
    }

    final result = <String, List<Media>>{
      'watchingMovies': [],
      'watchingSeries': [],
      'plannedMovies': [],
      'plannedSeries': [],
      'trendingMovies': [],
      'trendingSeries': [],
    };

    var moviesListOk = Simkl.token.value.isEmpty;
    var showsListOk = Simkl.token.value.isEmpty;
    var trendingMoviesOk = false;
    var trendingSeriesOk = false;

    try {
      final futures = <Future<void>>[
        _getJson('/movies/trending/week?extended=overview&limit=20&client_id=${SimklStrings.clientId}')
            .then((d) {
              final list = _parseList(d, forceSimklType: 'movies');
              for (final m in list) {
                SimklSyncManager.instance.applyToMedia(m);
              }
              result['trendingMovies'] = list;
              trendingMoviesOk = list.isNotEmpty;
            })
            .catchError((_) {}),
        _getJson('/tv/trending/week?extended=overview&limit=20&client_id=${SimklStrings.clientId}')
            .then((d) {
              final list = _parseList(d, forceSimklType: 'shows');
              for (final m in list) {
                SimklSyncManager.instance.applyToMedia(m);
              }
              result['trendingSeries'] = list;
              trendingSeriesOk = list.isNotEmpty;
            })
            .catchError((_) {}),
        if (Simkl.token.value.isNotEmpty) ...[
          getMediaLists(anime: true, userId: Simkl.userid ?? 0, force: force).then((lists) {
            result['watchingMovies'] = lists['CURRENT'] ?? const [];
            result['plannedMovies'] = lists['PLANNING'] ?? const [];
            moviesListOk = true;
          }).catchError((_) {}),
          getMediaLists(anime: false, userId: Simkl.userid ?? 0, force: force).then((lists) {
            result['watchingSeries'] = lists['CURRENT'] ?? const [];
            result['plannedSeries'] = lists['PLANNING'] ?? const [];
            showsListOk = true;
          }).catchError((_) {}),
        ],
      ];
      await Future.wait(futures);
      if (moviesListOk && showsListOk && (trendingMoviesOk || trendingSeriesOk)) {
        ApiCacheManager.instance.set(
          homePageCacheKey,
          MediaMapWrapper(mediaMap: result).toJson(),
          ttl: const Duration(minutes: 5),
        );
      } else {
        final prevCached = ApiCacheManager.instance.get<Map<String, dynamic>>(homePageCacheKey);
        if (prevCached != null) {
          try {
            final prev = MediaMapWrapper.fromJson(prevCached).mediaMap;
            if (!moviesListOk) {
              result['watchingMovies'] = prev['watchingMovies'] ?? result['watchingMovies']!;
              result['plannedMovies'] = prev['plannedMovies'] ?? result['plannedMovies']!;
            }
            if (!showsListOk) {
              result['watchingSeries'] = prev['watchingSeries'] ?? result['watchingSeries']!;
              result['plannedSeries'] = prev['plannedSeries'] ?? result['plannedSeries']!;
            }
            if (!trendingMoviesOk) {
              result['trendingMovies'] = prev['trendingMovies'] ?? result['trendingMovies']!;
            }
            if (!trendingSeriesOk) {
              result['trendingSeries'] = prev['trendingSeries'] ?? result['trendingSeries']!;
            }
            for (final list in result.values) {
              for (final m in list) {
                SimklSyncManager.instance.applyToMedia(m);
              }
            }
          } catch (_) {}
        }
      }
    } catch (e) {
      debugPrint('Simkl initHomePage error: $e');
    }
    return result;
  }

  @override
  Future<Map<String, List<Media>>> getMediaLists({
    required bool anime,
    required int userId,
    String? sortOrder,
    bool force = false,
  }) async {
    final typeKey = anime ? 'movies' : 'shows';
    final cacheKey = 'simkl_list_$typeKey';
    if (!force) {
      final cached = ApiCacheManager.instance.get<Map<String, dynamic>>(cacheKey);
      if (cached != null) {
        try {
          final decoded = MediaMapWrapper.fromJson(cached).mediaMap;
          for (final list in decoded.values) {
            for (final m in list) {
              SimklSyncManager.instance.applyToMedia(m);
            }
          }
          return decoded;
        } catch (_) {}
      }
    }

    final grouped = <String, List<Media>>{
      'CURRENT': [],
      'PLANNING': [],
      'COMPLETED': [],
      'PAUSED': [],
      'DROPPED': [],
    };
    if (Simkl.token.value.isEmpty) return grouped;

    try {
      final res = await _getJson(
        '/sync/all-items/$typeKey?extended=full',
        requireAuth: true,
      );
      if (res is Map<String, dynamic>) {
        final rawList = res[typeKey] as List<dynamic>? ?? const [];
        for (final entry in rawList) {
          if (entry is! Map) continue;
          final parsed = parseSimklMedia(
            Map<String, dynamic>.from(entry),
            forceSimklType: typeKey,
          );
          if (parsed == null) continue;
          SimklSyncManager.instance.applyToMedia(parsed);
          if (parsed.userStatus == null) continue;
          final key = parsed.userStatus!;
          if (key == 'CURRENT') {
            parsed.cameFromContinue = true;
            parsed.cameFromHome = true;
          }
          grouped.putIfAbsent(key, () => []).add(parsed);
        }
        ApiCacheManager.instance.set(
          cacheKey,
          MediaMapWrapper(mediaMap: grouped).toJson(),
          ttl: const Duration(minutes: 5),
        );
      } else {
        throw StateError('Simkl getMediaLists returned empty/non-map response');
      }
    } catch (e) {
      debugPrint('Simkl getMediaLists ($typeKey) error: $e');
      rethrow;
    }
    return grouped;
  }

  @override
  Future<Map<String, List<Media>>> getAnimeList({bool force = false}) async {
    if (!force) {
      final cached =
          ApiCacheManager.instance.get<Map<String, dynamic>>(moviesPageCacheKey);
      if (cached != null) {
        try {
          final map = MediaMapWrapper.fromJson(cached).mediaMap;
          if ((map['trending']?.isNotEmpty ?? false) &&
              (map['popular']?.isNotEmpty ?? false) &&
              (map['topRated']?.isNotEmpty ?? false)) {
            return map;
          }
        } catch (_) {}
      }
    }

    final out = <String, List<Media>>{
      'trending': [],
      'popular': [],
      'topRated': [],
      'action': [],
    };

    try {
      await Future.wait([
        _getJson('/movies/trending/week?extended=overview&limit=25&client_id=${SimklStrings.clientId}')
            .then((d) => out['trending'] = _parseList(d, forceSimklType: 'movies'))
            .catchError((_) => <Media>[]),
        _getJson('/movies/genres/all/all-types/all-countries/all-years/popular-this-month?page=1&limit=25&client_id=${SimklStrings.clientId}')
            .then((d) => out['popular'] = _parseList(d, forceSimklType: 'movies'))
            .catchError((_) => <Media>[]),
        _getJson('/movies/genres/all/all-types/all-countries/all-years/rank?page=1&limit=25&client_id=${SimklStrings.clientId}')
            .then((d) => out['topRated'] = _parseList(d, forceSimklType: 'movies'))
            .catchError((_) => <Media>[]),
        _getJson('/movies/genres/action/all-types/all-countries/all-years/popular-this-week?page=1&limit=20&client_id=${SimklStrings.clientId}')
            .then((d) => out['action'] = _parseList(d, forceSimklType: 'movies'))
            .catchError((_) => <Media>[]),
      ]);
      if ((out['trending']?.isNotEmpty ?? false) &&
          (out['popular']?.isNotEmpty ?? false) &&
          (out['topRated']?.isNotEmpty ?? false)) {
        ApiCacheManager.instance.set(
          moviesPageCacheKey,
          MediaMapWrapper(mediaMap: out).toJson(),
          ttl: const Duration(minutes: 10),
        );
      }
    } catch (e) {
      debugPrint('Simkl getAnimeList (movies) error: $e');
    }
    return out;
  }

  Future<List<Media>> loadMoviesFilter(String filter, {int page = 1}) async {
    try {
      final path = switch (filter) {
        'POPULAR' =>
          '/movies/genres/all/all-types/all-countries/all-years/popular-this-month?page=$page&limit=25&client_id=${SimklStrings.clientId}',
        'TOP_RATED' =>
          '/movies/genres/all/all-types/all-countries/all-years/rank?page=$page&limit=25&client_id=${SimklStrings.clientId}',
        _ => page <= 1
            ? '/movies/trending/week?extended=overview&limit=25&client_id=${SimklStrings.clientId}'
            : '/movies/genres/all/all-types/all-countries/all-years/popular-this-week?page=$page&limit=25&client_id=${SimklStrings.clientId}',
      };
      final data = await _getJson(path);
      return _parseList(data, forceSimklType: 'movies');
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<Map<String, List<Media>>> getMangaList({bool force = false}) async {
    if (!force) {
      final cached =
          ApiCacheManager.instance.get<Map<String, dynamic>>(seriesPageCacheKey);
      if (cached != null) {
        try {
          final map = MediaMapWrapper.fromJson(cached).mediaMap;
          if ((map['trending']?.isNotEmpty ?? false) &&
              (map['popular']?.isNotEmpty ?? false) &&
              (map['topRated']?.isNotEmpty ?? false)) {
            return map;
          }
        } catch (_) {}
      }
    }

    final out = <String, List<Media>>{
      'trending': [],
      'popular': [],
      'topRated': [],
      'airing': [],
    };

    try {
      await Future.wait([
        _getJson('/tv/trending/week?extended=overview&limit=25&client_id=${SimklStrings.clientId}')
            .then((d) => out['trending'] = _parseList(d, forceSimklType: 'shows'))
            .catchError((_) => <Media>[]),
        _getJson('/tv/genres/all/all-types/all-countries/all-years/popular-this-month?page=1&limit=25&client_id=${SimklStrings.clientId}')
            .then((d) => out['popular'] = _parseList(d, forceSimklType: 'shows'))
            .catchError((_) => <Media>[]),
        _getJson('/tv/genres/all/all-types/all-countries/all-years/rank?page=1&limit=25&client_id=${SimklStrings.clientId}')
            .then((d) => out['topRated'] = _parseList(d, forceSimklType: 'shows'))
            .catchError((_) => <Media>[]),
        _getJson('/tv/airing?date=today&limit=25&client_id=${SimklStrings.clientId}')
            .then((d) => out['airing'] = _parseList(d, forceSimklType: 'shows'))
            .catchError((_) => <Media>[]),
      ]);
      if ((out['trending']?.isNotEmpty ?? false) &&
          (out['popular']?.isNotEmpty ?? false) &&
          (out['topRated']?.isNotEmpty ?? false)) {
        ApiCacheManager.instance.set(
          seriesPageCacheKey,
          MediaMapWrapper(mediaMap: out).toJson(),
          ttl: const Duration(minutes: 10),
        );
      }
    } catch (e) {
      debugPrint('Simkl getMangaList (series) error: $e');
    }
    return out;
  }

  Future<List<Media>> loadSeriesFilter(String filter, {int page = 1}) async {
    try {
      final path = switch (filter) {
        'POPULAR' =>
          '/tv/genres/all/all-types/all-countries/all-years/popular-this-month?page=$page&limit=25&client_id=${SimklStrings.clientId}',
        'AIRING' =>
          '/tv/airing?date=today&page=$page&limit=25&client_id=${SimklStrings.clientId}',
        'TOP_RATED' =>
          '/tv/genres/all/all-types/all-countries/all-years/rank?page=$page&limit=25&client_id=${SimklStrings.clientId}',
        _ => page <= 1
            ? '/tv/trending/week?extended=overview&limit=25&client_id=${SimklStrings.clientId}'
            : '/tv/genres/all/all-types/all-countries/all-years/popular-this-week?page=$page&limit=25&client_id=${SimklStrings.clientId}',
      };
      final data = await _getJson(path);
      return _parseList(data, forceSimklType: 'shows');
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<List<Media>> getCalendarData() async {
    final cached = ApiCacheManager.instance.get<List<dynamic>>(calendarCacheKey);
    if (cached != null) {
      try {
        return cached
            .map((e) => Media.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList();
      } catch (_) {}
    }
    try {
      final data = await _getJson(
        '/tv/airing?date=today&limit=40&client_id=${SimklStrings.clientId}',
      );
      final parsed = _parseList(data, forceSimklType: 'shows');
      ApiCacheManager.instance.set(
        calendarCacheKey,
        parsed.map((e) => e.toJson()).toList(),
        ttl: const Duration(minutes: 15),
      );
      return parsed;
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<bool>? getGenresAndTags() async => true;

  @override
  Future<List<String?>> getBannerImages() async => const [];

  @override
  Future<SearchResults?> search(SearchResults? searchResults) async {
    if (searchResults == null) return null;
    final page = searchResults.page ?? 1;
    final query = searchResults.search?.trim() ?? '';
    final isSeries = searchResults.type == SearchType.SERIES ||
        searchResults.type == SearchType.MANGA;
    final simklType = isSeries ? 'shows' : 'movies';
    final endpointType = isSeries ? 'tv' : 'movie';

    try {
      if (searchResults.onList == true && Simkl.token.value.isNotEmpty) {
        final lists = await getMediaLists(
          anime: !isSeries,
          userId: Simkl.userid ?? 0,
        );
        var items = lists.values.expand((e) => e).toList();
        if (query.isNotEmpty) {
          final q = query.toLowerCase();
          items = items
              .where((m) => m.mainName().toLowerCase().contains(q))
              .toList();
        }
        return SearchResults(
          type: searchResults.type,
          search: searchResults.search,
          genres: searchResults.genres,
          sort: searchResults.sort,
          onList: searchResults.onList,
          page: page,
          results: items,
          hasNextPage: false,
        );
      }

      List<Media> items;
      if (query.isNotEmpty) {
        final data = await _getJson(
          '/search/$endpointType?q=${Uri.encodeQueryComponent(query)}&page=$page&limit=25&extended=full&client_id=${SimklStrings.clientId}',
        );
        items = _parseList(data, forceSimklType: simklType);
      } else if (searchResults.genres != null &&
          searchResults.genres!.isNotEmpty) {
        final genreSlug = searchResults.genres!.first
            .toLowerCase()
            .replaceAll('&', '')
            .replaceAll(RegExp(r'\s+'), '-');
        final sort = switch (searchResults.sort) {
          'rank' => 'rank',
          'release-date' => 'newest',
          _ => 'popular-this-month',
        };
        final endpoint = isSeries ? 'tv' : 'movies';
        final data = await _getJson(
          '/$endpoint/genres/$genreSlug/all-types/all-countries/all-years/$sort?page=$page&limit=25&client_id=${SimklStrings.clientId}',
        );
        items = _parseList(data, forceSimklType: simklType);
      } else {
        final filter = switch (searchResults.sort) {
          'rank' => 'TOP_RATED',
          'trending' => 'TRENDING',
          _ => isSeries ? 'TRENDING' : 'POPULAR',
        };
        items = isSeries
            ? await loadSeriesFilter(filter, page: page)
            : await loadMoviesFilter(filter, page: page);
      }

      if (query.isNotEmpty &&
          searchResults.genres != null &&
          searchResults.genres!.isNotEmpty) {
        final wanted = searchResults.genres!.map((g) => g.toLowerCase()).toSet();
        items = items
            .where((m) => m.genres.any((g) => wanted.contains(g.toLowerCase())))
            .toList();
      }

      return SearchResults(
        type: searchResults.type,
        search: searchResults.search,
        genres: searchResults.genres,
        sort: searchResults.sort,
        onList: searchResults.onList,
        page: page,
        results: items,
        hasNextPage: items.length >= 20,
      );
    } catch (e) {
      debugPrint('Simkl search error: $e');
      return SearchResults(
        type: searchResults.type,
        search: searchResults.search,
        page: page,
        results: const [],
        hasNextPage: false,
      );
    }
  }
}
