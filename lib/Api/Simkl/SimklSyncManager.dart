import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import 'package:weebverse_extension_bridge/Models/DEpisode.dart';

import '../../DataClass/Anime.dart';
import '../../DataClass/Media.dart';
import '../../Functions/Function.dart';
import '../../Preferences/PrefManager.dart';
import '../../Screens/MediaList/MediaListViewModel.dart';
import '../../Services/ApiCacheManager.dart';
import 'Screen/SimklHomeScreen.dart';
import 'Simkl.dart';

class _SimklSnapshot {
  final String? userStatus;
  final int? userProgress;
  final int? userSeason;
  final int? userScore;
  final List<String>? watchedEpisodes;
  final bool deleted;

  const _SimklSnapshot({
    this.userStatus,
    this.userProgress,
    this.userSeason,
    this.userScore,
    this.watchedEpisodes,
    this.deleted = false,
  });

  factory _SimklSnapshot.fromMedia(Media m, {bool deleted = false}) =>
      _SimklSnapshot(
        userStatus: m.userStatus,
        userProgress: m.userProgress,
        userSeason: m.userSeason,
        userScore: m.userScore,
        watchedEpisodes: m.simklWatchedEpisodes == null
            ? null
            : List<String>.from(m.simklWatchedEpisodes!),
        deleted: deleted,
      );

  void applyTo(Media target) {
    if (deleted) {
      target.userStatus = null;
      target.userProgress = null;
      target.userSeason = null;
      target.simklWatchedEpisodes = null;
      target.userScore = 0;
      return;
    }
    target.userStatus = userStatus;
    target.userProgress = userProgress;
    target.userSeason = userSeason;
    target.userScore = userScore;
    if (watchedEpisodes != null) {
      target.simklWatchedEpisodes = List<String>.from(watchedEpisodes!);
    }
  }
}

/// Manages optimistic, live, and isolated progress/list synchronization for Simkl.
/// Strictly isolated from AniList/MAL (`TrackSyncManager`).
class SimklSyncManager {
  static final SimklSyncManager instance = SimklSyncManager._internal();
  SimklSyncManager._internal();

  static const Duration _progressDedupWindow = Duration(seconds: 15);

  final Map<String, _SimklSnapshot> _recentState = {};
  final Map<String, Future<bool>> _inFlightProgressSyncs = {};
  final Map<String, DateTime> _recentCompletedSyncs = {};

  static String _mediaKey(Media media) =>
      '${media.isSimklMovie ? 'movie' : 'show'}:${media.id}';

  void clear() {
    _recentState.clear();
    _inFlightProgressSyncs.clear();
    _recentCompletedSyncs.clear();
  }

  /// Overlays any recent local Simkl mutation onto [media] so stale cache/API
  /// responses never revert optimistic progress or list edits.
  void applyToMedia(Media media) {
    if (!media.simkl) return;
    final snap = _recentState[_mediaKey(media)];
    snap?.applyTo(media);
  }

  void _invalidateSimklCaches(Media media, {bool preserveHomeCaches = false}) {
    if (!preserveHomeCaches) {
      ApiCacheManager.instance.invalidatePrefix('simkl_home_page');
      ApiCacheManager.instance.invalidatePrefix('simkl_list_');
    }
    ApiCacheManager.instance.invalidatePrefix('simkl_detail_');
    ApiCacheManager.instance.invalidatePrefix('simkl_user_medialist_');
    final typePath = media.isSimklMovie ? 'movies' : 'tv';
    ApiCacheManager.instance.invalidate('simkl_detail_${typePath}_${media.id}');
  }

  void _writeThroughSimklCache(
    String cacheKey,
    Map<String, List<Media>> map, {
    Duration fallbackTtl = const Duration(minutes: 5),
  }) {
    try {
      final ttl = ApiCacheManager.instance.remainingTtl(cacheKey) ?? fallbackTtl;
      ApiCacheManager.instance.set(
        cacheKey,
        MediaMapWrapper(mediaMap: map).toJson(),
        ttl: ttl,
      );
    } catch (e) {
      debugPrint('SimklSyncManager write-through error for $cacheKey: $e');
    }
  }

  void _patchCachedSimklList(Media media, _SimklSnapshot snap) {
    final typeKey = media.isSimklMovie ? 'movies' : 'shows';
    final cacheKey = 'simkl_list_$typeKey';
    final cached = ApiCacheManager.instance.get<Map<String, dynamic>>(cacheKey);
    if (cached == null) return;
    try {
      final map = MediaMapWrapper.fromJson(cached).mediaMap;
      if (map.isEmpty) return;
      final normStatus = snap.userStatus?.toUpperCase();
      Media? matched;
      var changed = false;
      for (final entry in map.entries) {
        final list = entry.value;
        for (var i = list.length - 1; i >= 0; i--) {
          if (list[i].id == media.id) {
            matched = list[i];
            if (snap.deleted) {
              list.removeAt(i);
              changed = true;
            } else {
              snap.applyTo(list[i]);
              changed = true;
              if (normStatus != null && entry.key != normStatus) {
                list.removeAt(i);
              }
            }
          }
        }
      }
      if (!snap.deleted && normStatus != null) {
        final bucket = map.putIfAbsent(normStatus, () => []);
        if (!bucket.any((m) => m.id == media.id)) {
          bucket.insert(0, matched ?? _cloneCardFrom(media, snap));
          changed = true;
        }
      }
      if (changed) {
        _writeThroughSimklCache(cacheKey, map);
      }
    } catch (_) {}
  }

  static ({int season, int episode}) parseSeasonAndEpisode(
    Media media,
    String episodeKey,
  ) {
    var season = (media.userSeason != null && media.userSeason! > 0)
        ? media.userSeason!
        : 1;
    var episode = 1;
    final trimmed = episodeKey.trim();
    final seMatch = RegExp(
      r'^S(\d+)E(\d+(?:\.\d+)?)$',
      caseSensitive: false,
    ).firstMatch(trimmed);
    if (seMatch != null) {
      season = int.tryParse(seMatch.group(1)!) ?? season;
      episode = double.tryParse(seMatch.group(2)!)?.toInt() ?? 1;
    } else {
      final direct = double.tryParse(trimmed);
      if (direct != null && direct.isFinite) {
        episode = direct.toInt();
      } else {
        final numMatch = RegExp(r'(\d+(?:\.\d+)?)').firstMatch(trimmed);
        episode = numMatch != null
            ? (double.tryParse(numMatch.group(1)!)?.toInt() ?? 1)
            : 1;
      }
    }
    return (
      season: season > 0 ? season : 1,
      episode: episode > 0 ? episode : 1,
    );
  }

  Media _cloneCardFrom(Media source, _SimklSnapshot snap) {
    return Media(
      id: source.id,
      simkl: true,
      simklType: source.simklType ?? (source.isSimklMovie ? 'movies' : 'shows'),
      name: source.name,
      nameRomaji: source.nameRomaji,
      userPreferredName: source.userPreferredName,
      cover: source.cover,
      banner: source.banner,
      format: source.format ?? (source.isSimklMovie ? 'MOVIE' : 'TV'),
      status: source.status,
      meanScore: source.meanScore,
      simklScore: source.simklScore,
      imdbScore: source.imdbScore,
      idImdb: source.idImdb,
      idTmdb: source.idTmdb,
      totalSeasons: source.totalSeasons,
      runtimeMinutes: source.runtimeMinutes,
      anime: source.anime ?? Anime(totalEpisodes: source.isSimklMovie ? 1 : null),
      userStatus: snap.userStatus,
      userProgress: snap.userProgress,
      userSeason: snap.userSeason,
      userScore: snap.userScore,
      simklWatchedEpisodes: snap.watchedEpisodes == null
          ? null
          : List<String>.from(snap.watchedEpisodes!),
      cameFromContinue: snap.userStatus == 'CURRENT',
      cameFromHome: true,
    );
  }

  void _updateLiveUi(Media media, _SimklSnapshot snap, {bool moveToTop = true}) {
    _invalidateSimklCaches(media, preserveHomeCaches: true);
    _patchCachedSimklList(media, snap);

    final normStatus = snap.userStatus?.toUpperCase();
    final isCurrent = !snap.deleted && normStatus == 'CURRENT';
    final isPlanning = !snap.deleted && normStatus == 'PLANNING';
    bool wroteHomeCache = false;

    // 1. Update SimklHomeScreen Rx lists in-memory (0ms live update)
    try {
      if (Get.isRegistered<SimklHomeScreen>(tag: 'SimklHomeScreen')) {
        final home = Get.find<SimklHomeScreen>(tag: 'SimklHomeScreen');

        void updateHomeList(
          Rx<List<Media>?> rxList, {
          required bool shouldContain,
          bool moveTop = false,
          bool insertIfMissing = true,
        }) {
          final current = rxList.value;
          if (current == null && !shouldContain) return;
          final updated = List<Media>.from(current ?? const <Media>[]);
          final idx = updated.indexWhere((m) => m.id == media.id);

          if (shouldContain) {
            if (idx >= 0) {
              final existing = updated[idx];
              snap.applyTo(existing);
              existing.cameFromContinue = isCurrent;
              existing.cameFromHome = true;
              if (moveTop && idx > 0) {
                updated.removeAt(idx);
                updated.insert(0, existing);
              }
            } else if (insertIfMissing) {
              updated.insert(0, _cloneCardFrom(media, snap));
            }
          } else if (idx >= 0) {
            updated.removeWhere((m) => m.id == media.id);
          } else {
            return;
          }

          rxList.value = updated;
          rxList.refresh();
        }

        if (media.isSimklMovie) {
          updateHomeList(
            home.watchingMovies,
            shouldContain: isCurrent,
            moveTop: moveToTop,
          );
          updateHomeList(
            home.plannedMovies,
            shouldContain: isPlanning,
            moveTop: moveToTop,
          );
          updateHomeList(
            home.trendingMovies,
            shouldContain: true,
            insertIfMissing: false,
          );
        } else {
          updateHomeList(
            home.watchingSeries,
            shouldContain: isCurrent,
            moveTop: moveToTop,
          );
          updateHomeList(
            home.plannedSeries,
            shouldContain: isPlanning,
            moveTop: moveToTop,
          );
          updateHomeList(
            home.trendingSeries,
            shouldContain: true,
            insertIfMissing: false,
          );
        }
        if (home.watchingMovies.value != null || home.watchingSeries.value != null) {
          _writeThroughSimklCache('simkl_home_page', {
            'watchingMovies': home.watchingMovies.value ?? [],
            'watchingSeries': home.watchingSeries.value ?? [],
            'plannedMovies': home.plannedMovies.value ?? [],
            'plannedSeries': home.plannedSeries.value ?? [],
            'trendingMovies': home.trendingMovies.value ?? [],
            'trendingSeries': home.trendingSeries.value ?? [],
          });
          wroteHomeCache = true;
        }
      }
    } catch (e) {
      debugPrint('SimklSyncManager: home update error: $e');
    }

    if (!wroteHomeCache) {
      final cached = ApiCacheManager.instance.get<Map<String, dynamic>>('simkl_home_page');
      if (cached != null) {
        try {
          final map = MediaMapWrapper.fromJson(cached).mediaMap;
          final watchKey = media.isSimklMovie ? 'watchingMovies' : 'watchingSeries';
          final planKey = media.isSimklMovie ? 'plannedMovies' : 'plannedSeries';
          final trendKey = media.isSimklMovie ? 'trendingMovies' : 'trendingSeries';
          void patch(String key, bool shouldContain, bool insertIfMissing) {
            final list = map.putIfAbsent(key, () => []);
            final idx = list.indexWhere((m) => m.id == media.id);
            if (shouldContain) {
              if (idx >= 0) {
                snap.applyTo(list[idx]);
                if (moveToTop && idx > 0 && key == watchKey) {
                  final item = list.removeAt(idx);
                  list.insert(0, item);
                }
              } else if (insertIfMissing) {
                list.insert(0, _cloneCardFrom(media, snap));
              }
            } else if (idx >= 0) {
              list.removeWhere((m) => m.id == media.id);
            }
          }
          patch(watchKey, isCurrent, true);
          patch(planKey, isPlanning, true);
          patch(trendKey, true, false);
          _writeThroughSimklCache('simkl_home_page', map);
        } catch (_) {}
      }
    }

    // 2. Update active Simkl MediaListViewModels (Movies = Simkl_anime, Series = Simkl_manga)
    try {
      final vmTag = media.isSimklMovie ? 'Simkl_anime' : 'Simkl_manga';
      if (Get.isRegistered<MediaListViewModel>(tag: vmTag)) {
        final vm = Get.find<MediaListViewModel>(tag: vmTag);
        final map = vm.mediaList.value;
        if (map != null) {
          final updatedMap = <String, List<Media>>{};
          Media? matched;
          var changed = false;

          final targetBucket = !snap.deleted ? normStatus : null;

          for (final entry in map.entries) {
            final key = entry.key;
            final list = List<Media>.from(entry.value);
            final isAll = key.toLowerCase() == 'all';
            for (var i = list.length - 1; i >= 0; i--) {
              if (list[i].id == media.id) {
                matched = list[i];
                if (snap.deleted) {
                  list.removeAt(i);
                  changed = true;
                } else {
                  snap.applyTo(list[i]);
                  changed = true;
                  if (!isAll && targetBucket != null && key != targetBucket) {
                    list.removeAt(i);
                  }
                }
              }
            }
            updatedMap[key] = list;
          }

          if (!snap.deleted && targetBucket != null && updatedMap.containsKey(targetBucket)) {
            final targetList = updatedMap[targetBucket]!;
            if (!targetList.any((m) => m.id == media.id)) {
              targetList.insert(0, matched ?? _cloneCardFrom(media, snap));
              changed = true;
            }
          }

          if (changed) {
            vm.mediaList.value = updatedMap;
            vm.mediaList.refresh();
          }
        }
      }
    } catch (e) {
      debugPrint('SimklSyncManager: list VM update error: $e');
    }
  }

  /// Marks an episode (for TV shows) or movie as watched in Simkl with immediate
  /// optimistic UI updates across Home, List, and Detail views.
  Future<bool> syncProgress({
    required Media media,
    required DEpisode episode,
    bool force = false,
  }) async {
    if (!media.simkl || Simkl.token.value.isEmpty) return false;

    final saveProgress =
        loadCustomData<bool>('${media.id}-simkl-saveProgress') ??
        loadCustomData<bool>('${media.id}-saveProgress') ??
        true;
    if (!saveProgress) return false;

    final epKey = media.episodeProgressKey(episode);
    final dedupKey = '${_mediaKey(media)}:$epKey';

    final inFlight = _inFlightProgressSyncs[dedupKey];
    if (inFlight != null) return inFlight;

    if (!force) {
      final lastSync = _recentCompletedSyncs[dedupKey];
      if (lastSync != null &&
          DateTime.now().difference(lastSync) < _progressDedupWindow) {
        return true;
      }
    }

    final completer = Completer<bool>();
    _inFlightProgressSyncs[dedupKey] = completer.future;

    final prevSnap = _SimklSnapshot.fromMedia(media);
    final prevMoviesWatched = Simkl.moviesWatched.value;
    final prevChapterRead = Simkl.chapterRead;
    final prevEpisodesWatched = Simkl.episodesWatched;

    late final _SimklSnapshot targetSnap;
    var movieNewlyCompleted = false;
    var episodeNewlyWatched = false;

    if (media.isSimklMovie) {
      movieNewlyCompleted = media.userStatus != 'COMPLETED';
      targetSnap = _SimklSnapshot(
        userStatus: 'COMPLETED',
        userProgress: 1,
        userSeason: media.userSeason,
        userScore: media.userScore,
        watchedEpisodes: media.simklWatchedEpisodes == null
            ? null
            : List<String>.from(media.simklWatchedEpisodes!),
      );
    } else {
      final parsed = parseSeasonAndEpisode(media, epKey);
      final token = 'S${parsed.season}E${parsed.episode}';
      final watched = List<String>.from(media.simklWatchedEpisodes ?? const []);
      if (!watched.contains(token)) {
        watched.add(token);
        episodeNewlyWatched = true;
      }
      final totalEps = media.anime?.totalEpisodes ?? 0;
      final isFinishedShow = media.status?.toUpperCase() == 'FINISHED';
      final nextStatus = (isFinishedShow && totalEps > 0 && watched.length >= totalEps)
          ? 'COMPLETED'
          : (media.userStatus == null || media.userStatus == 'PLANNING')
              ? 'CURRENT'
              : media.userStatus!;

      targetSnap = _SimklSnapshot(
        userStatus: nextStatus,
        userProgress: parsed.episode,
        userSeason: parsed.season,
        userScore: media.userScore,
        watchedEpisodes: watched,
      );
    }

    // Apply optimistic state & live UI updates immediately (0ms)
    targetSnap.applyTo(media);
    _recentState[_mediaKey(media)] = targetSnap;

    if (movieNewlyCompleted) {
      final nextMovies = prevMoviesWatched + 1;
      Simkl.moviesWatched.value = nextMovies;
      Simkl.chapterRead = nextMovies;
      saveData(PrefName.simklMoviesWatched, nextMovies);
      Simkl.notifyStatsChanged();
    } else if (episodeNewlyWatched) {
      final nextEps = (prevEpisodesWatched ?? 0) + 1;
      Simkl.episodesWatched = nextEps;
      saveData(PrefName.simklEpisodesWatched, nextEps);
      Simkl.notifyStatsChanged();
    }

    _updateLiveUi(media, targetSnap, moveToTop: true);
    Refresh.trigger(media.id);

    try {
      final mutations = Simkl.mutations;
      bool ok = false;
      if (mutations != null) {
        ok = await mutations.setProgress(
          media,
          epKey,
          triggerRefresh: false,
        );
      }
      if (ok) {
        // Re-apply targetSnap in case setProgress computed slightly different fields
        targetSnap.applyTo(media);
        _recentCompletedSyncs[dedupKey] = DateTime.now();
        Refresh.trigger(media.id);
      } else {
        // Rollback optimistic mutation on remote failure
        prevSnap.applyTo(media);
        _recentState[_mediaKey(media)] = prevSnap;
        Simkl.moviesWatched.value = prevMoviesWatched;
        Simkl.chapterRead = prevChapterRead;
        Simkl.episodesWatched = prevEpisodesWatched;
        saveData(PrefName.simklMoviesWatched, prevMoviesWatched);
        saveData(PrefName.simklEpisodesWatched, prevEpisodesWatched ?? 0);
        Simkl.notifyStatsChanged();
        _updateLiveUi(media, prevSnap, moveToTop: false);
        Refresh.trigger(media.id);
      }
      if (!completer.isCompleted) completer.complete(ok);
      return ok;
    } catch (e) {
      prevSnap.applyTo(media);
      _recentState[_mediaKey(media)] = prevSnap;
      Simkl.moviesWatched.value = prevMoviesWatched;
      Simkl.chapterRead = prevChapterRead;
      Simkl.episodesWatched = prevEpisodesWatched;
      saveData(PrefName.simklMoviesWatched, prevMoviesWatched);
      saveData(PrefName.simklEpisodesWatched, prevEpisodesWatched ?? 0);
      Simkl.notifyStatsChanged();
      _updateLiveUi(media, prevSnap, moveToTop: false);
      Refresh.trigger(media.id);
      if (!completer.isCompleted) completer.complete(false);
      return false;
    } finally {
      _inFlightProgressSyncs.remove(dedupKey);
    }
  }

  /// Syncs manual status/season/episode/rating edits from the list editor dialog
  /// with immediate live updates and rollback on failure.
  Future<bool> syncEditList(
    Media media, {
    String? userStatus,
    int? userProgress,
    int? userSeason,
    int? userScore,
  }) async {
    if (!media.simkl || Simkl.token.value.isEmpty) return false;

    final prevSnap = _SimklSnapshot.fromMedia(media);
    final nextStatus = userStatus ?? media.userStatus ?? 'PLANNING';
    final nextProgress = userProgress ?? media.userProgress ?? 0;
    final nextSeason = media.isSimklMovie
        ? media.userSeason
        : ((userSeason ?? media.userSeason ?? 1) > 0
            ? (userSeason ?? media.userSeason ?? 1)
            : 1);
    final nextScore = userScore ?? media.userScore ?? 0;

    List<String>? nextWatched = media.simklWatchedEpisodes == null
        ? null
        : List<String>.from(media.simklWatchedEpisodes!);
    if (!media.isSimklMovie && nextProgress > 0 && nextStatus != 'PLANNING') {
      nextWatched ??= [];
      for (var ep = 1; ep <= nextProgress; ep++) {
        final token = 'S${nextSeason ?? 1}E$ep';
        if (!nextWatched.contains(token)) {
          nextWatched.add(token);
        }
      }
    }

    final targetSnap = _SimklSnapshot(
      userStatus: nextStatus,
      userProgress: nextProgress,
      userSeason: nextSeason,
      userScore: nextScore,
      watchedEpisodes: nextWatched,
    );

    targetSnap.applyTo(media);
    _recentState[_mediaKey(media)] = targetSnap;
    _updateLiveUi(media, targetSnap, moveToTop: true);
    Refresh.trigger(media.id);

    final ok = await (Simkl.mutations?.editList(media, triggerRefresh: false) ??
        Future.value(false));

    if (ok) {
      targetSnap.applyTo(media);
      _recentState[_mediaKey(media)] = targetSnap;
      Refresh.trigger(media.id);
    } else {
      prevSnap.applyTo(media);
      _recentState[_mediaKey(media)] = prevSnap;
      _updateLiveUi(media, prevSnap, moveToTop: false);
      Refresh.trigger(media.id);
    }
    return ok;
  }

  /// Removes a movie or show from Simkl history/lists with immediate live removal
  /// and rollback on failure.
  Future<bool> syncDeleteFromList(Media media) async {
    if (!media.simkl || Simkl.token.value.isEmpty) return false;

    final prevSnap = _SimklSnapshot.fromMedia(media);
    const deletedSnap = _SimklSnapshot(deleted: true);

    deletedSnap.applyTo(media);
    _recentState[_mediaKey(media)] = deletedSnap;
    _updateLiveUi(media, deletedSnap, moveToTop: false);
    Refresh.trigger(media.id);

    final ok = await (Simkl.mutations?.deleteFromList(
          media,
          triggerRefresh: false,
        ) ??
        Future.value(false));

    if (ok) {
      Refresh.trigger(media.id);
    } else {
      prevSnap.applyTo(media);
      _recentState[_mediaKey(media)] = prevSnap;
      _updateLiveUi(media, prevSnap, moveToTop: false);
      Refresh.trigger(media.id);
    }
    return ok;
  }
}
