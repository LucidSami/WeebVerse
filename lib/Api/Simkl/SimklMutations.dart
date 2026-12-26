import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../../DataClass/Media.dart';
import '../../Functions/Function.dart';
import '../../Services/Api/Mutations.dart';
import '../../Services/ApiCacheManager.dart';
import 'Simkl.dart';
import 'SimklStrings.dart';

class SimklMutations implements Mutations {
  final http.Client? _httpClient;

  SimklMutations({http.Client? client}) : _httpClient = client;

  Map<String, String> get _headers => {
        'Content-Type': 'application/json',
        'simkl-api-key': SimklStrings.clientId,
        if (Simkl.token.value.isNotEmpty)
          'Authorization': 'Bearer ${Simkl.token.value}',
      };

  Map<String, dynamic> _idsMap(Media media) => {
        'simkl': media.id,
        if (media.idImdb != null && media.idImdb!.isNotEmpty)
          'imdb': media.idImdb,
        if (media.idTmdb != null && media.idTmdb! > 0) 'tmdb': media.idTmdb,
      };

  Future<bool> _post(String path, Map<String, dynamic> payload) async {
    if (Simkl.token.value.isEmpty) return false;
    final uri = Uri.parse('${SimklStrings.apiBase}$path');
    final body = jsonEncode(payload);
    const maxAttempts = 3;

    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      try {
        final future = _httpClient != null
            ? _httpClient.post(uri, headers: _headers, body: body)
            : http.post(uri, headers: _headers, body: body);
        final res = await future.timeout(const Duration(seconds: 15));
        if (res.statusCode >= 200 && res.statusCode < 300) {
          return true;
        }
        debugPrint('Simkl POST $path failed (${res.statusCode}): ${res.body}');
        if (attempt < maxAttempts - 1 &&
            (res.statusCode == 429 || res.statusCode >= 500)) {
          final retryAfterSec =
              int.tryParse(res.headers['retry-after'] ?? '') ?? 0;
          final waitMs = retryAfterSec > 0
              ? retryAfterSec.clamp(1, 5) * 1000
              : (attempt == 0 ? 500 : 1500);
          await Future.delayed(Duration(milliseconds: waitMs));
          continue;
        }
        return false;
      } catch (e) {
        debugPrint('Simkl POST $path error (attempt ${attempt + 1}): $e');
        if (attempt < maxAttempts - 1) {
          await Future.delayed(
            Duration(milliseconds: attempt == 0 ? 500 : 1500),
          );
          continue;
        }
      }
    }
    return false;
  }

  void _invalidateAndRefresh({bool refresh = true, int? mediaId}) {
    if (refresh) {
      ApiCacheManager.instance.invalidatePrefix('simkl_home_page');
    }
    ApiCacheManager.instance.invalidatePrefix('simkl_list_');
    ApiCacheManager.instance.invalidatePrefix('simkl_detail_');
    ApiCacheManager.instance.invalidatePrefix('simkl_user_medialist_');
    if (refresh) {
      Refresh.refreshService(RefreshId.Simkl);
      if (mediaId != null) {
        Refresh.trigger(mediaId);
      }
    }
  }

  @override
  Future<bool> editList(
    Media media, {
    List<String>? customList,
    bool triggerRefresh = true,
  }) async {
    if (Simkl.token.value.isEmpty) return false;

    final simklStatus = SimklStrings.toSimklStatus(media.userStatus);
    final key = media.isSimklMovie ? 'movies' : 'shows';
    final statusOk = await _post('/sync/add-to-list', {
      key: [
        {
          'ids': _idsMap(media),
          'to': simklStatus,
        }
      ],
    });

    bool ratingOk = true;
    final score = media.userScore ?? 0;
    if (score > 0) {
      ratingOk = await _post('/sync/ratings', {
        key: [
          {
            'ids': _idsMap(media),
            'rating': score.clamp(1, 10),
          }
        ],
      });
    }

    var historyOk = true;
    if (media.isSimklShow &&
        (media.userProgress ?? 0) > 0 &&
        simklStatus != 'plantowatch') {
      final safeSeason =
          (media.userSeason != null && media.userSeason! > 0)
              ? media.userSeason!
              : 1;
      final progress = media.userProgress!;
      final nowIso = DateTime.now().toUtc().toIso8601String();
      historyOk = await _post('/sync/history', {
        'shows': [
          {
            'ids': _idsMap(media),
            'seasons': [
              {
                'number': safeSeason,
                'episodes': [
                  for (int i = 1; i <= progress; i++)
                    {
                      'number': i,
                      'watched_at': nowIso,
                    },
                ],
              }
            ],
          }
        ],
      });
      if (historyOk) {
        final watched = List<String>.from(media.simklWatchedEpisodes ?? const []);
        for (int i = 1; i <= progress; i++) {
          final token = 'S${safeSeason}E$i';
          if (!watched.contains(token)) watched.add(token);
        }
        media.simklWatchedEpisodes = watched;
      }
    } else if (media.isSimklMovie && simklStatus == 'completed') {
      historyOk = await markMovieWatched(media, triggerRefresh: false);
    }

    if (statusOk || ratingOk || historyOk) {
      _invalidateAndRefresh(refresh: triggerRefresh, mediaId: media.id);
    }
    return statusOk;
  }

  @override
  Future<bool> deleteFromList(
    Media media, {
    bool triggerRefresh = true,
  }) async {
    if (Simkl.token.value.isEmpty) return false;
    final key = media.isSimklMovie ? 'movies' : 'shows';
    final ok = await _post('/sync/history/remove', {
      key: [
        {'ids': _idsMap(media)},
      ],
    });
    if (ok) {
      media.userStatus = null;
      media.userProgress = null;
      media.userSeason = null;
      media.simklWatchedEpisodes = null;
      media.userScore = 0;
      _invalidateAndRefresh(refresh: triggerRefresh, mediaId: media.id);
    }
    return ok;
  }

  Future<bool> markMovieWatched(
    Media media, {
    bool triggerRefresh = true,
  }) async {
    if (Simkl.token.value.isEmpty) return false;
    final ok = await _post('/sync/history', {
      'movies': [
        {
          'ids': _idsMap(media),
          'watched_at': DateTime.now().toUtc().toIso8601String(),
        }
      ],
    });
    if (ok) {
      media.userStatus = 'COMPLETED';
      media.userProgress = 1;
      _invalidateAndRefresh(refresh: triggerRefresh, mediaId: media.id);
    }
    return ok;
  }

  Future<bool> markSeasonEpisodeWatched(
    Media media,
    int season,
    int episode, {
    bool triggerRefresh = true,
  }) async {
    if (Simkl.token.value.isEmpty) return false;
    final safeSeason = season > 0 ? season : 1;
    final safeEpisode = episode > 0 ? episode : 1;
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final ok = await _post('/sync/history', {
      'shows': [
        {
          'ids': _idsMap(media),
          'seasons': [
            {
              'number': safeSeason,
              'episodes': [
                {
                  'number': safeEpisode,
                  'watched_at': nowIso,
                },
              ],
            }
          ],
        }
      ],
    });
    if (ok) {
      media.userSeason = safeSeason;
      media.userProgress = safeEpisode;
      final list = List<String>.from(media.simklWatchedEpisodes ?? const []);
      final token = 'S${safeSeason}E$safeEpisode';
      if (!list.contains(token)) {
        list.add(token);
      }
      media.simklWatchedEpisodes = list;
      final totalEps = media.anime?.totalEpisodes ?? 0;
      if (media.status?.toUpperCase() == 'FINISHED' &&
          totalEps > 0 &&
          list.length >= totalEps) {
        media.userStatus = 'COMPLETED';
      } else if (media.userStatus == null || media.userStatus == 'PLANNING') {
        media.userStatus = 'CURRENT';
      }
      _invalidateAndRefresh(refresh: triggerRefresh, mediaId: media.id);
    }
    return ok;
  }

  @override
  Future<bool> setProgress(
    Media media,
    String episodeNumber, {
    bool triggerRefresh = true,
  }) async {
    if (Simkl.token.value.isEmpty) return false;
    if (media.isSimklMovie) {
      return markMovieWatched(media, triggerRefresh: triggerRefresh);
    }

    int season = media.userSeason ?? 1;
    int episode = 1;
    final seMatch = RegExp(r'^S(\d+)E(\d+(?:\.\d+)?)$', caseSensitive: false)
        .firstMatch(episodeNumber.trim());
    if (seMatch != null) {
      season = int.tryParse(seMatch.group(1)!) ?? season;
      episode = double.tryParse(seMatch.group(2)!)?.toInt() ?? 1;
    } else {
      episode = double.tryParse(episodeNumber.trim())?.toInt() ?? 1;
    }

    return markSeasonEpisodeWatched(
      media,
      season,
      episode,
      triggerRefresh: triggerRefresh,
    );
  }

  @override
  Future<bool> toggleFavourite(Media media) async => false;
}
