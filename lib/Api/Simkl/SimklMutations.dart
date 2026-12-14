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
    try {
      final res = await http
          .post(
            Uri.parse('${SimklStrings.apiBase}$path'),
            headers: _headers,
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 15));
      if (res.statusCode >= 200 && res.statusCode < 300) {
        return true;
      }
      debugPrint('Simkl POST $path failed (${res.statusCode}): ${res.body}');
    } catch (e) {
      debugPrint('Simkl POST $path error: $e');
    }
    return false;
  }

  void _invalidateAndRefresh({bool refresh = true}) {
    ApiCacheManager.instance.invalidatePrefix('simkl_home_page');
    ApiCacheManager.instance.invalidatePrefix('simkl_list_');
    ApiCacheManager.instance.invalidatePrefix('simkl_detail_');
    if (refresh) {
      Refresh.refreshService(RefreshId.Simkl);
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

    if (media.isSimklShow &&
        (media.userProgress ?? 0) > 0 &&
        simklStatus != 'plantowatch') {
      await markSeasonEpisodeWatched(
        media,
        media.userSeason ?? 1,
        media.userProgress!,
        triggerRefresh: false,
      );
    } else if (media.isSimklMovie && simklStatus == 'completed') {
      await markMovieWatched(media, triggerRefresh: false);
    }

    if (statusOk || ratingOk) {
      _invalidateAndRefresh(refresh: triggerRefresh);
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
      _invalidateAndRefresh(refresh: triggerRefresh);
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
      _invalidateAndRefresh(refresh: triggerRefresh);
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
    final ok = await _post('/sync/history', {
      'shows': [
        {
          'ids': _idsMap(media),
          'seasons': [
            {
              'number': safeSeason,
              'episodes': [
                {'number': safeEpisode},
              ],
            }
          ],
        }
      ],
    });
    if (ok) {
      media.userSeason = safeSeason;
      media.userProgress = safeEpisode;
      if (media.userStatus == null || media.userStatus == 'PLANNING') {
        media.userStatus = 'CURRENT';
      }
      final list = List<String>.from(media.simklWatchedEpisodes ?? const []);
      final token = 'S${safeSeason}E$safeEpisode';
      if (!list.contains(token)) {
        list.add(token);
      }
      media.simklWatchedEpisodes = list;
      _invalidateAndRefresh(refresh: triggerRefresh);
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
