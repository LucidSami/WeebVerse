import 'dart:convert';

import 'package:weebverse/DataClass/Media.dart';
import 'package:weebverse/Functions/Function.dart';
import 'package:weebverse/Functions/string_extensions.dart';
import 'package:weebverse/Services/Api/Mutations.dart';
import 'package:flutter/cupertino.dart';
import 'package:http/http.dart' as http;

import '../../Preferences/PrefManager.dart';
import '../../Services/ApiCacheManager.dart';
import 'Mal.dart';

class MalMutations extends Mutations {
  final Future<http.Response?> Function(
    String url, {
    String method,
    Map<String, String>? body,
  }) executeMutation;

  MalMutations(this.executeMutation);

  @override
  Future<bool> setProgress(
    Media media,
    String episodeNumber, {
    bool triggerRefresh = true,
  }) async {
    if (Mal.token.value.isEmpty) {
      debugPrint("MAL setProgress skipped: User is not logged into MAL");
      return false;
    }

    final malId = media.idMAL ?? (media.mal ? media.id : null);
    if (malId == null || malId <= 0) {
      debugPrint("MAL setProgress error: Invalid MAL ID for media ${media.name}");
      return false;
    }

    final progress = episodeNumber.toDouble().toInt();
    final isAnime = _isMediaAnime(media);
    final oldProgress = media.userProgress ?? 0;
    final upperStatus = media.userStatus?.toUpperCase();
    final isRewatch = upperStatus == 'REPEATING' ||
        upperStatus == 'REWATCHING' ||
        upperStatus == 'REREADING' ||
        (upperStatus == 'COMPLETED' && progress < oldProgress);

    final bool isCompleted;
    final String status;
    final String url;
    final Map<String, String> body;

    if (isAnime) {
      isCompleted = media.anime?.totalEpisodes != null &&
          media.anime!.totalEpisodes! > 0 &&
          progress >= media.anime!.totalEpisodes!;
      status = isCompleted ? "completed" : "watching";
      url = "https://api.myanimelist.net/v2/anime/$malId/my_list_status";
      body = {
        "status": status,
        "num_watched_episodes": progress.toString(),
        if (isRewatch && !isCompleted) "is_rewatching": "true",
        if (isRewatch && isCompleted) ...{
          "is_rewatching": "false",
          "num_times_rewatched": (media.userRepeat + 1).toString(),
        },
      };
    } else {
      isCompleted = media.manga?.totalChapters != null &&
          media.manga!.totalChapters! > 0 &&
          progress >= media.manga!.totalChapters!;
      status = isCompleted ? "completed" : "reading";
      url = "https://api.myanimelist.net/v2/manga/$malId/my_list_status";
      body = {
        "status": status,
        "num_chapters_read": progress.toString(),
        if (isRewatch && !isCompleted) "is_rereading": "true",
        if (isRewatch && isCompleted) ...{
          "is_rereading": "false",
          "num_times_reread": (media.userRepeat + 1).toString(),
        },
      };
    }

    try {
      final response = await executeMutation(url, method: 'PUT', body: body);
      if (response != null && response.statusCode >= 200 && response.statusCode < 300) {
        var resolvedProgress = progress;
        var resolvedStatus = status;
        var resolvedRepeat = (isRewatch && isCompleted)
            ? media.userRepeat + 1
            : media.userRepeat;
        if (response.body.trim().isNotEmpty) {
          try {
            final decoded = jsonDecode(response.body);
            if (decoded is Map) {
              final rawStatus = decoded['status']?.toString().trim();
              if (rawStatus != null && rawStatus.isNotEmpty) {
                resolvedStatus = rawStatus.toLowerCase();
              }
              final progressField = isAnime
                  ? decoded['num_watched_episodes']
                  : decoded['num_chapters_read'];
              if (progressField is num) {
                resolvedProgress = progressField.toInt();
              }
              final repeatField = isAnime
                  ? decoded['num_times_rewatched']
                  : decoded['num_times_reread'];
              if (repeatField is num) {
                resolvedRepeat = repeatField.toInt();
              }
            }
          } catch (_) {}
        }

        media.userProgress = resolvedProgress;
        media.userStatus = resolvedStatus;
        media.userRepeat = resolvedRepeat;

        if (progress > oldProgress) {
          final delta = progress - oldProgress;
          if (isAnime) {
            if (Mal.episodesWatched != null) {
              Mal.episodesWatched = Mal.episodesWatched! + delta;
              saveData(PrefName.malEpisodesWatched, Mal.episodesWatched!);
              Mal.notifyStatsChanged();
            }
          } else {
            if (Mal.chapterRead != null) {
              Mal.chapterRead = Mal.chapterRead! + delta;
              saveData(PrefName.malChaptersRead, Mal.chapterRead!);
              Mal.notifyStatsChanged();
            }
          }
        }

        if (triggerRefresh) {
          ApiCacheManager.instance.invalidate('mal_home_page');
          Refresh.trigger(RefreshId.Mal.homePage);
          Refresh.trigger(media.id);
        }
        ApiCacheManager.instance.invalidate(
          isAnime ? 'mal_user_anime_list' : 'mal_user_manga_list',
        );
        snackString("Setting progress to $progress");
        return true;
      } else {
        debugPrint("MAL setProgress failed with status ${response?.statusCode}: ${response?.body}");
        return false;
      }
    } catch (e) {
      debugPrint("MAL setProgress exception: $e");
      return false;
    }
  }

  @override
  Future<bool> editList(
    Media media, {
    List<String>? customList,
    bool triggerRefresh = true,
  }) async {
    if (Mal.token.value.isEmpty) {
      debugPrint("MAL editList skipped: User is not logged into MAL");
      snackString("Please login to MyAnimeList first");
      return false;
    }

    final malId = media.idMAL ?? (media.mal ? media.id : null);
    if (malId == null || malId <= 0) return false;

    final isAnime = _isMediaAnime(media);
    final url = isAnime
        ? "https://api.myanimelist.net/v2/anime/$malId/my_list_status"
        : "https://api.myanimelist.net/v2/manga/$malId/my_list_status";

    final body = <String, String>{};
    final normalizedStatus = _normalizeMalStatus(
      media.userStatus ?? (isAnime ? "plan_to_watch" : "plan_to_read"),
      isAnime,
    );
    body["status"] = normalizedStatus;

    if (media.userScore != null && media.userScore! > 0) {
      // MAL uses 0-10 integer rating; userScore in WeebVerse is 0-100
      body["score"] = ((media.userScore! / 10).round()).clamp(0, 10).toString();
    } else if (media.userScore == 0) {
      body["score"] = "0";
    }

    if (media.userProgress != null) {
      if (isAnime) {
        body["num_watched_episodes"] = media.userProgress.toString();
      } else {
        body["num_chapters_read"] = media.userProgress.toString();
      }
    }
    if (media.notes != null) {
      body["comments"] = media.notes!;
    }
    if (media.userStartedAt != null && media.userStartedAt!.year != null) {
      final y = media.userStartedAt!.year;
      final m = (media.userStartedAt!.month ?? 1).toString().padLeft(2, '0');
      final d = (media.userStartedAt!.day ?? 1).toString().padLeft(2, '0');
      body["start_date"] = "$y-$m-$d";
    }
    if (media.userCompletedAt != null && media.userCompletedAt!.year != null) {
      final y = media.userCompletedAt!.year;
      final m = (media.userCompletedAt!.month ?? 1).toString().padLeft(2, '0');
      final d = (media.userCompletedAt!.day ?? 1).toString().padLeft(2, '0');
      body["finish_date"] = "$y-$m-$d";
    }
    final isRewatch = media.userRepeat > 0 ||
        media.userStatus?.toUpperCase() == 'REPEATING' ||
        media.userStatus?.toUpperCase() == 'REWATCHING' ||
        media.userStatus?.toUpperCase() == 'REREADING';
    if (isAnime) {
      if (isRewatch) body["is_rewatching"] = "true";
      if (media.userRepeat > 0) body["num_times_rewatched"] = media.userRepeat.toString();
    } else {
      if (isRewatch) body["is_rereading"] = "true";
      if (media.userRepeat > 0) body["num_times_reread"] = media.userRepeat.toString();
    }

    try {
      final response = await executeMutation(url, method: 'PUT', body: body);
      if (response != null && response.statusCode >= 200 && response.statusCode < 300) {
        media.userStatus = body["status"];
        if (triggerRefresh) {
          ApiCacheManager.instance.invalidate('mal_home_page');
          Refresh.trigger(RefreshId.Mal.homePage);
          Refresh.trigger(media.id);
          if (media.idMAL != null) {
            Refresh.trigger(media.idMAL!);
          }
        }
        ApiCacheManager.instance.invalidate(
          isAnime ? 'mal_user_anime_list' : 'mal_user_manga_list',
        );
        snackString("Saved to your list");
        return true;
      } else {
        snackString("Failed to save to MAL: ${response?.statusCode ?? 'network error'}");
        return false;
      }
    } catch (e) {
      debugPrint("MAL editList exception: $e");
      snackString("Failed to save to MAL: $e");
      return false;
    }
  }

  @override
  Future<bool> deleteFromList(
    Media media, {
    bool triggerRefresh = true,
  }) async {
    if (Mal.token.value.isEmpty) {
      snackString("Please login to MyAnimeList first");
      return false;
    }

    final malId = media.idMAL ?? (media.mal ? media.id : null);
    if (malId == null || malId <= 0) return false;

    final isAnime = _isMediaAnime(media);
    final url = isAnime
        ? "https://api.myanimelist.net/v2/anime/$malId/my_list_status"
        : "https://api.myanimelist.net/v2/manga/$malId/my_list_status";

    try {
      final response = await executeMutation(url, method: 'DELETE');
      if (response != null && ((response.statusCode >= 200 && response.statusCode < 300) || response.statusCode == 404)) {
        media.userStatus = null;
        media.userProgress = null;
        media.userScore = 0;
        media.notes = null;
        media.userStartedAt = null;
        media.userCompletedAt = null;
        media.userRepeat = 0;

        if (triggerRefresh) {
          ApiCacheManager.instance.invalidate('mal_home_page');
          Refresh.trigger(RefreshId.Mal.homePage);
          Refresh.trigger(media.id);
          if (media.idMAL != null) {
            Refresh.trigger(media.idMAL!);
          }
        }
        ApiCacheManager.instance.invalidate(
          isAnime ? 'mal_user_anime_list' : 'mal_user_manga_list',
        );
        snackString("Removed ${media.mainName()} from your list");
        return true;
      } else {
        snackString("Failed to remove from MAL: ${response?.statusCode ?? 'network error'}");
        return false;
      }
    } catch (e) {
      debugPrint("MAL deleteFromList exception: $e");
      snackString("Failed to remove from MAL: $e");
      return false;
    }
  }

  String _normalizeMalStatus(String status, bool isAnime) {
    final lower = status.toLowerCase().replaceAll(' ', '_');
    if (lower == 'current' || lower == 'watching' || lower == 'reading') {
      return isAnime ? 'watching' : 'reading';
    }
    if (lower == 'completed') return 'completed';
    if (lower == 'paused' || lower == 'on_hold' || lower == 'onhold') return 'on_hold';
    if (lower == 'dropped') return 'dropped';
    if (lower == 'planning' || lower == 'plan_to_watch' || lower == 'plan_to_read') {
      return isAnime ? 'plan_to_watch' : 'plan_to_read';
    }
    return isAnime ? 'watching' : 'reading';
  }

  bool _isMediaAnime(Media media) {
    if (media.anime != null) return true;
    if (media.manga != null) return false;
    final fmt = media.format?.toLowerCase();
    if (fmt == 'manga' || fmt == 'novel' || fmt == 'one_shot') return false;
    final typeMal = media.typeMAL?.toLowerCase();
    if (typeMal == 'manga' || typeMal == 'novel' || typeMal == 'manhwa' || typeMal == 'manhua') return false;
    return true;
  }
}
