import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import '../Api/Anilist/Anilist.dart';
import '../Api/Anilist/Screen/AnilistHomeScreen.dart';
import '../Api/MyAnimeList/Mal.dart';
import '../Api/MyAnimeList/Screen/MalHomeScreen.dart';
import '../DataClass/Anime.dart';
import '../DataClass/Manga.dart';
import '../DataClass/Media.dart';
import '../Functions/Function.dart';
import '../Functions/string_extensions.dart';
import '../Preferences/PrefManager.dart';
import '../Screens/MediaList/MediaListViewModel.dart';
import 'ApiCacheManager.dart';

class TrackSyncManager {
  static final TrackSyncManager instance = TrackSyncManager._internal();
  TrackSyncManager._internal();

  static const String _prefMalToAnilistKey = 'track_sync_mal_to_anilist_ids';
  static const String _prefAnilistToMalKey = 'track_sync_anilist_to_mal_ids';
  static const int _maxPersistedIdMappings = 500;
  static const Duration _progressDedupWindow = Duration(seconds: 15);

  final Map<int, int> _malToAnilistIdMap = {};
  final Map<int, int> _anilistToMalIdMap = {};
  final Map<int, int> _recentProgressMap = {};
  final Map<int, Media> _userMediaCache = {};
  final Map<String, Future<void>> _inFlightProgressSyncs = {};
  final Map<int, ({int progress, DateTime timestamp})> _recentCompletedSyncs = {};
  bool _idMapsLoaded = false;

  void _ensureIdMapsLoaded() {
    if (_idMapsLoaded) return;
    _idMapsLoaded = true;
    _loadIdMap(_prefMalToAnilistKey, _malToAnilistIdMap);
    _loadIdMap(_prefAnilistToMalKey, _anilistToMalIdMap);
  }

  void _loadIdMap(String key, Map<int, int> target) {
    try {
      final raw = loadCustomData<String>(key);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        decoded.forEach((k, v) {
          final intKey = int.tryParse(k.toString());
          final intVal = v is int ? v : int.tryParse(v.toString());
          if (intKey != null && intKey > 0 && intVal != null && intVal > 0) {
            target[intKey] = intVal;
          }
        });
      }
    } catch (_) {}
  }

  void _saveIdMapping({required int anilistId, required int malId}) {
    if (anilistId <= 0 || malId <= 0) return;
    _ensureIdMapsLoaded();
    final changed = _malToAnilistIdMap[malId] != anilistId ||
        _anilistToMalIdMap[anilistId] != malId;
    if (!changed) return;

    _malToAnilistIdMap[malId] = anilistId;
    _anilistToMalIdMap[anilistId] = malId;

    while (_malToAnilistIdMap.length > _maxPersistedIdMappings) {
      _malToAnilistIdMap.remove(_malToAnilistIdMap.keys.first);
    }
    while (_anilistToMalIdMap.length > _maxPersistedIdMappings) {
      _anilistToMalIdMap.remove(_anilistToMalIdMap.keys.first);
    }

    try {
      saveCustomData(
        _prefMalToAnilistKey,
        jsonEncode(_malToAnilistIdMap.map((k, v) => MapEntry(k.toString(), v))),
      );
      saveCustomData(
        _prefAnilistToMalKey,
        jsonEncode(_anilistToMalIdMap.map((k, v) => MapEntry(k.toString(), v))),
      );
    } catch (_) {}
  }

  int? getRecentProgress(int mediaId) => _recentProgressMap[mediaId];

  Media? getUserMedia(int mediaId) => _userMediaCache[mediaId];

  void clearRecentOverrides() {
    _recentProgressMap.clear();
    _recentCompletedSyncs.clear();
    _inFlightProgressSyncs.clear();
  }

  void recordUserMedia(Media media) {
    if (media.userStatus != null) {
      _userMediaCache[media.id] = media;
      if (media.idMAL != null) _userMediaCache[media.idMAL!] = media;
      if (media.idAnilist != null) _userMediaCache[media.idAnilist!] = media;
    }
  }

  void recordProgress(int mediaId, int progress) {
    _recentProgressMap[mediaId] = progress;
    final cached = _userMediaCache[mediaId];
    if (cached != null) {
      cached.userProgress = progress;
    }
  }

  bool _matchesMedia(Media a, Media b) {
    if (a.id == b.id) return true;
    if (b.idMAL != null && a.idMAL != null && a.idMAL == b.idMAL) return true;
    if (b.idMAL != null && a.id == b.idMAL) return true;
    if (b.idAnilist != null && a.id == b.idAnilist) return true;
    if (a.idMAL != null && a.idMAL == b.id) return true;
    final mappedAnilistId =
        _malToAnilistIdMap[b.id] ?? (b.idMAL != null ? _malToAnilistIdMap[b.idMAL!] : null);
    if (mappedAnilistId != null && a.id == mappedAnilistId) return true;
    final mappedMalId =
        _anilistToMalIdMap[b.id] ?? (b.idAnilist != null ? _anilistToMalIdMap[b.idAnilist!] : null);
    if (mappedMalId != null && (a.id == mappedMalId || a.idMAL == mappedMalId)) return true;
    return false;
  }

  void _invalidateMediaCaches(Media media) {
    ApiCacheManager.instance.invalidate('anilist_home_page');
    ApiCacheManager.instance.invalidatePrefix('anilist_user_');
    ApiCacheManager.instance.invalidate('mal_home_page');
    ApiCacheManager.instance.invalidate('mal_user_anime_list');
    ApiCacheManager.instance.invalidate('mal_user_manga_list');
    ApiCacheManager.instance.invalidate('mal_animelist');
    ApiCacheManager.instance.invalidate('mal_mangalist');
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

  void _updateLiveCardProgress(
    Media media,
    int progress, {
    String? status,
    int? score,
  }) {
    // 1. Invalidate all associated caches instantly so stale data is never read
    _invalidateMediaCaches(media);

    final isAnime = _isMediaAnime(media);

    // 2. Optimistically update AnilistHomeScreen in memory
    try {
      if (Get.isRegistered<AnilistHomeScreen>(tag: "AnilistHomeScreen")) {
        final anilistHome = Get.find<AnilistHomeScreen>(tag: "AnilistHomeScreen");

        final anilistId = media.idAnilist ?? (!media.mal ? media.id : _malToAnilistIdMap[media.id]);
        final effectiveAnilistId = (anilistId != null && anilistId > 0) ? anilistId : (!media.mal ? media.id : null);

        Media createAnilistCard() => Media(
          id: effectiveAnilistId ?? media.id,
          idMAL: media.idMAL ?? (media.mal ? media.id : _anilistToMalIdMap[media.id]),
          idAnilist: effectiveAnilistId,
          mal: false,
          name: media.name,
          nameRomaji: media.nameRomaji,
          userPreferredName: media.userPreferredName,
          cover: media.cover,
          banner: media.banner,
          anime: isAnime ? (media.anime ?? Anime()) : null,
          manga: !isAnime ? (media.manga ?? Manga()) : null,
          format: media.format,
          status: media.status,
          userProgress: progress,
          userScore: score ?? media.userScore,
          userStatus: status ?? 'CURRENT',
          cameFromContinue: true,
          cameFromHome: true,
        );

        void updateAnilistList(Rx<List<Media>?> rxList, {
          required bool shouldContain,
          bool moveToTop = false,
        }) {
          final list = rxList.value ?? [];
          final updated = List<Media>.from(list);
          final existingIdx = updated.indexWhere((m) => _matchesMedia(m, media));

          if (shouldContain) {
            if (existingIdx >= 0) {
              final existing = updated[existingIdx]
                ..userProgress = progress
                ..userStatus = status ?? updated[existingIdx].userStatus
                ..userScore = score ?? updated[existingIdx].userScore;
              if (moveToTop && existingIdx > 0) {
                updated.removeAt(existingIdx);
                updated.insert(0, existing);
              }
            } else {
              updated.insert(0, createAnilistCard());
            }
          } else {
            if (existingIdx >= 0) {
              updated.removeAt(existingIdx);
            }
          }

          rxList.value = updated;
          rxList.refresh();
        }

        final normStatus = status?.toUpperCase() ?? 'CURRENT';
        final isContinue = normStatus == 'CURRENT' || normStatus == 'REPEATING' || normStatus == 'WATCHING' || normStatus == 'READING';
        final isPlanned = normStatus == 'PLANNING' || normStatus == 'PLAN TO WATCH' || normStatus == 'PLAN TO READ';

        if (isAnime) {
          updateAnilistList(anilistHome.animeContinue, shouldContain: isContinue, moveToTop: true);
          updateAnilistList(anilistHome.animePlanned, shouldContain: isPlanned, moveToTop: true);
          if (media.isFav == true) {
            updateAnilistList(anilistHome.animeFav, shouldContain: true);
          }
        } else {
          updateAnilistList(anilistHome.mangaContinue, shouldContain: isContinue, moveToTop: true);
          updateAnilistList(anilistHome.mangaPlanned, shouldContain: isPlanned, moveToTop: true);
          if (media.isFav == true) {
            updateAnilistList(anilistHome.mangaFav, shouldContain: true);
          }
        }
      }
    } catch (e) {
      debugPrint("Optimistic update error for AniList home: $e");
    }

    // 3. Optimistically update MalHomeScreen in memory
    try {
      if (Get.isRegistered<MalHomeScreen>(tag: "MalHomeScreen")) {
        final malHome = Get.find<MalHomeScreen>(tag: "MalHomeScreen");

        final malId = media.idMAL ?? (media.mal ? media.id : _anilistToMalIdMap[media.id]);
        final effectiveMalId = (malId != null && malId > 0) ? malId : (media.mal ? media.id : null);

        Media createMalCard() => Media(
          id: effectiveMalId ?? media.id,
          idMAL: effectiveMalId,
          idAnilist: media.idAnilist ?? (!media.mal ? media.id : _malToAnilistIdMap[media.id]),
          mal: true,
          name: media.name,
          nameRomaji: media.nameRomaji,
          userPreferredName: media.userPreferredName,
          cover: media.cover,
          banner: media.banner,
          anime: isAnime ? (media.anime ?? Anime()) : null,
          manga: !isAnime ? (media.manga ?? Manga()) : null,
          format: media.format,
          status: media.status,
          userProgress: progress,
          userScore: score ?? media.userScore,
          userStatus: status ?? (isAnime ? 'watching' : 'reading'),
          cameFromContinue: true,
          cameFromHome: true,
        );

        void updateMalList(Rx<List<Media>?> rxList, {
          required bool shouldContain,
          bool moveToTop = false,
        }) {
          final list = rxList.value ?? [];
          final updated = List<Media>.from(list);
          final existingIdx = updated.indexWhere((m) => _matchesMedia(m, media));

          if (shouldContain) {
            if (existingIdx >= 0) {
              final existing = updated[existingIdx]
                ..userProgress = progress
                ..userStatus = status ?? updated[existingIdx].userStatus
                ..userScore = score ?? updated[existingIdx].userScore;
              if (moveToTop && existingIdx > 0) {
                updated.removeAt(existingIdx);
                updated.insert(0, existing);
              }
            } else {
              updated.insert(0, createMalCard());
            }
          } else {
            if (existingIdx >= 0) {
              updated.removeAt(existingIdx);
            }
          }

          rxList.value = updated;
          rxList.refresh();
        }

        final normMalStatus = (status ?? '').toLowerCase().replaceAll(' ', '_');
        final isContinueMal = normMalStatus == 'watching' || normMalStatus == 'reading' || normMalStatus == 'current';
        final isPlannedMal = normMalStatus == 'plan_to_watch' || normMalStatus == 'plan_to_read' || normMalStatus == 'planning';
        final isOnHoldMal = normMalStatus == 'on_hold' || normMalStatus == 'onhold' || normMalStatus == 'paused';
        final isDroppedMal = normMalStatus == 'dropped';

        if (isAnime) {
          updateMalList(malHome.animeContinue, shouldContain: isContinueMal, moveToTop: true);
          updateMalList(malHome.animePlanned, shouldContain: isPlannedMal, moveToTop: true);
          updateMalList(malHome.animeOnHold, shouldContain: isOnHoldMal, moveToTop: true);
          updateMalList(malHome.animeDropped, shouldContain: isDroppedMal, moveToTop: true);
        } else {
          updateMalList(malHome.mangaContinue, shouldContain: isContinueMal, moveToTop: true);
          updateMalList(malHome.mangaPlanned, shouldContain: isPlannedMal, moveToTop: true);
          updateMalList(malHome.mangaOnHold, shouldContain: isOnHoldMal, moveToTop: true);
          updateMalList(malHome.mangaDropped, shouldContain: isDroppedMal, moveToTop: true);
        }
      }
    } catch (e) {
      debugPrint("Optimistic update error for MAL home: $e");
    }

    // 4. Optimistically update MediaListViewModel if active
    try {
      if (Get.isRegistered<MediaListViewModel>()) {
        final vm = Get.find<MediaListViewModel>();
        if (vm.mediaList.value != null) {
          final currentMap = vm.mediaList.value!;
          bool changed = false;
          for (final key in currentMap.keys) {
            final list = currentMap[key];
            if (list != null) {
              for (final m in list) {
                if (_matchesMedia(m, media)) {
                  m.userProgress = progress;
                  if (status != null) m.userStatus = status;
                  if (score != null) m.userScore = score;
                  changed = true;
                }
              }
            }
          }
          if (changed) {
            vm.mediaList.refresh();
          }
        }
      }
    } catch (e) {
      debugPrint("Optimistic update error for MediaListViewModel: $e");
    }

    // 5. Trigger reactive refresh signals for detail & player screens
    Refresh.trigger(media.id);
    if (media.idMAL != null) {
      Refresh.trigger(media.idMAL!);
    }
    if (media.idAnilist != null) {
      Refresh.trigger(media.idAnilist!);
    }
  }

  void _removeLiveCard(Media media) {
    _invalidateMediaCaches(media);

    try {
      if (Get.isRegistered<AnilistHomeScreen>(tag: "AnilistHomeScreen")) {
        final anilistHome = Get.find<AnilistHomeScreen>(tag: "AnilistHomeScreen");
        void removeFromList(Rx<List<Media>?> rxList) {
          final list = rxList.value;
          if (list == null) return;
          final updated = List<Media>.from(list)..removeWhere((m) => _matchesMedia(m, media));
          rxList.value = updated;
          rxList.refresh();
        }
        removeFromList(anilistHome.animeContinue);
        removeFromList(anilistHome.animeFav);
        removeFromList(anilistHome.animePlanned);
        removeFromList(anilistHome.mangaContinue);
        removeFromList(anilistHome.mangaFav);
        removeFromList(anilistHome.mangaPlanned);
      }
    } catch (_) {}

    try {
      if (Get.isRegistered<MalHomeScreen>(tag: "MalHomeScreen")) {
        final malHome = Get.find<MalHomeScreen>(tag: "MalHomeScreen");
        void removeFromList(Rx<List<Media>?> rxList) {
          final list = rxList.value;
          if (list == null) return;
          final updated = List<Media>.from(list)..removeWhere((m) => _matchesMedia(m, media));
          rxList.value = updated;
          rxList.refresh();
        }
        removeFromList(malHome.animeContinue);
        removeFromList(malHome.animePlanned);
        removeFromList(malHome.animeOnHold);
        removeFromList(malHome.animeDropped);
        removeFromList(malHome.mangaContinue);
        removeFromList(malHome.mangaPlanned);
        removeFromList(malHome.mangaOnHold);
        removeFromList(malHome.mangaDropped);
      }
    } catch (_) {}

    try {
      if (Get.isRegistered<MediaListViewModel>()) {
        final vm = Get.find<MediaListViewModel>();
        if (vm.mediaList.value != null) {
          for (final key in vm.mediaList.value!.keys) {
            vm.mediaList.value![key]?.removeWhere((m) => _matchesMedia(m, media));
          }
          vm.mediaList.refresh();
        }
      }
    } catch (_) {}

    Refresh.trigger(media.id);
    if (media.idMAL != null) {
      Refresh.trigger(media.idMAL!);
    }
    if (media.idAnilist != null) {
      Refresh.trigger(media.idAnilist!);
    }
  }

  /// Syncs episode / chapter progress according to the 3 scenarios:
  /// 1. MAL logged in, AniList isn't -> only MAL tracks, AniList ignored silently without errors
  /// 2. AniList logged in, MAL isn't -> AniList tracks, MAL ignored silently without errors
  /// 3. Both logged in -> Track BOTH AniList and MAL simultaneously
  Future<void> syncProgress({
    required Media media,
    required String episodeOrChapterNumber,
  }) async {
    _ensureIdMapsLoaded();
    if (media.idMAL != null && media.idAnilist != null) {
      _saveIdMapping(anilistId: media.idAnilist!, malId: media.idMAL!);
    } else if (!media.mal && media.idMAL != null) {
      _saveIdMapping(anilistId: media.id, malId: media.idMAL!);
    } else if (media.mal && media.idAnilist != null) {
      _saveIdMapping(anilistId: media.idAnilist!, malId: media.id);
    }

    final saveProgress =
        loadCustomData<bool>("${media.id}-saveProgress") ??
        loadCustomData<bool>("${media.id}-AniList-saveProgress") ??
        loadCustomData<bool>("${media.id}-MyAnimeList-saveProgress") ??
        true;

    if (!saveProgress) {
      debugPrint("TrackSyncManager: Progress saving disabled for ${media.name}");
      return;
    }

    final progress = episodeOrChapterNumber.toDouble().toInt();
    final dedupKey = '${media.id}:$progress';

    final inFlight = _inFlightProgressSyncs[dedupKey];
    if (inFlight != null) {
      return inFlight;
    }

    final recent = _recentCompletedSyncs[media.id];
    if (recent != null &&
        recent.progress == progress &&
        DateTime.now().difference(recent.timestamp) < _progressDedupWindow) {
      return;
    }

    final syncFuture = _performSyncProgress(
      media: media,
      episodeOrChapterNumber: episodeOrChapterNumber,
      progress: progress,
    );
    _inFlightProgressSyncs[dedupKey] = syncFuture;
    try {
      await syncFuture;
      _recentCompletedSyncs[media.id] = (
        progress: progress,
        timestamp: DateTime.now(),
      );
    } finally {
      _inFlightProgressSyncs.remove(dedupKey);
    }
  }

  Future<void> _performSyncProgress({
    required Media media,
    required String episodeOrChapterNumber,
    required int progress,
  }) async {
    final bool anilistLoggedIn =
        Anilist.token.value.isNotEmpty && Anilist.userid != null;
    final bool malLoggedIn = Mal.token.value.isNotEmpty;

    debugPrint(
      "TrackSyncManager: AniList logged in: $anilistLoggedIn | MAL logged in: $malLoggedIn | Title: ${media.name}",
    );

    media.userProgress = progress;
    _recentProgressMap[media.id] = progress;
    if (media.idMAL != null) _recentProgressMap[media.idMAL!] = progress;
    if (media.idAnilist != null) _recentProgressMap[media.idAnilist!] = progress;

    // Instantly update live cards in memory and invalidate home/list cache (0ms)
    _updateLiveCardProgress(
      media,
      progress,
      status: media.userStatus ?? 'CURRENT',
    );

    if (!anilistLoggedIn && !malLoggedIn) {
      debugPrint(
        "TrackSyncManager: Neither provider is logged in. Remote progress sync ignored silently.",
      );
      return;
    }

    final futures = <Future<void>>[];

    // Scenario 2 & 3: AniList logged in
    if (anilistLoggedIn) {
      futures.add(_syncAnilist(media, episodeOrChapterNumber));
    }

    // Scenario 1 & 3: MAL logged in
    if (malLoggedIn) {
      futures.add(_syncMal(media, episodeOrChapterNumber));
    }

    try {
      await Future.wait(futures);
    } catch (e) {
      debugPrint("TrackSyncManager sync error: $e");
    }
  }

  Future<void> _syncAnilist(Media media, String episodeOrChapterNumber) async {
    try {
      if (Anilist.mutations == null) return;

      if (!media.mal) {
        // Active media is native to AniList (media.id is AniList ID)
        await Anilist.mutations!.setProgress(media, episodeOrChapterNumber);
      } else {
        // Active media is from MAL (media.id is MAL ID).
        final malId = media.id;
        int? anilistId = media.idAnilist ?? _malToAnilistIdMap[malId];
        Media? anilistMedia;

        if (anilistId != null && anilistId > 0) {
          _saveIdMapping(anilistId: anilistId, malId: malId);
          anilistMedia = Media(
            id: anilistId,
            idMAL: malId,
            idAnilist: anilistId,
            mal: false,
            name: media.name,
            nameRomaji: media.nameRomaji,
            userPreferredName: media.userPreferredName,
            anime: media.anime,
            manga: media.manga,
            format: media.format,
            status: media.status,
            userProgress: media.userProgress,
            userStatus: media.userStatus,
          );
        } else {
          anilistMedia = await Anilist.query?.getMedia(malId, mal: true);
          if (anilistMedia != null && anilistMedia.id > 0) {
            media.idAnilist = anilistMedia.id;
            _saveIdMapping(anilistId: anilistMedia.id, malId: malId);
          }
        }

        if (anilistMedia != null) {
          await Anilist.mutations!.setProgress(
            anilistMedia,
            episodeOrChapterNumber,
          );
        } else {
          debugPrint(
            "TrackSyncManager: AniList entry not found for MAL ID $malId (ignored silently)",
          );
        }
      }
    } catch (e) {
      debugPrint("TrackSyncManager: AniList sync ignored silently on error: $e");
    }
  }

  Future<void> _syncMal(Media media, String episodeOrChapterNumber) async {
    try {
      if (Mal.mutations == null) return;

      if (media.mal) {
        // Active media is native to MAL (media.id is MAL ID)
        await Mal.mutations!.setProgress(media, episodeOrChapterNumber);
      } else {
        // Active media is from AniList.
        var malId = media.idMAL ?? _anilistToMalIdMap[media.id];
        if (malId == null || malId <= 0) {
          try {
            final fetched = await Anilist.query?.getMedia(media.id);
            if (fetched?.idMAL != null && fetched!.idMAL! > 0) {
              malId = fetched.idMAL;
              media.idMAL = malId;
              _saveIdMapping(anilistId: media.id, malId: malId!);
            }
          } catch (_) {}
        }
        if (malId == null || malId <= 0) {
          debugPrint(
            "TrackSyncManager: No MAL ID on AniList media ${media.name} (ignored silently)",
          );
          return;
        }

        _saveIdMapping(anilistId: media.id, malId: malId);
        final isAnime = _isMediaAnime(media);

        final malMedia = Media(
          id: malId,
          idMAL: malId,
          mal: true,
          name: media.name,
          nameRomaji: media.nameRomaji,
          userPreferredName: media.userPreferredName,
          anime: isAnime ? (media.anime ?? Anime()) : null,
          manga: !isAnime ? (media.manga ?? Manga()) : null,
          format: media.format,
          status: media.status,
          userProgress: media.userProgress,
          userStatus: media.userStatus,
        );
        await Mal.mutations!.setProgress(malMedia, episodeOrChapterNumber);
      }
    } catch (e) {
      debugPrint("TrackSyncManager: MAL sync ignored silently on error: $e");
    }
  }

  Future<void> syncEditList({
    required Media media,
    bool fromMal = false,
    List<String>? customList,
  }) async {
    final bool anilistLoggedIn =
        Anilist.token.value.isNotEmpty && Anilist.userid != null;
    final bool malLoggedIn = Mal.token.value.isNotEmpty;

    recordUserMedia(media);

    if (media.userProgress != null) {
      _recentProgressMap[media.id] = media.userProgress!;
      if (media.idMAL != null) _recentProgressMap[media.idMAL!] = media.userProgress!;
    }

    // Instantly update live cards in memory and invalidate cache (0ms)
    _updateLiveCardProgress(
      media,
      media.userProgress ?? 0,
      status: media.userStatus,
      score: media.userScore,
    );

    if (fromMal) {
      await Mal.mutations?.editList(media);

      if (anilistLoggedIn) {
        try {
          final malId = media.idMAL ?? (media.mal ? media.id : null);
          if (malId != null) {
            int? anilistId = media.idAnilist ?? _malToAnilistIdMap[malId];
            Media? anilistMedia;
            if (anilistId != null && anilistId > 0) {
              _saveIdMapping(anilistId: anilistId, malId: malId);
              anilistMedia = Media(
                id: anilistId,
                idMAL: malId,
                idAnilist: anilistId,
                mal: false,
                name: media.name,
                nameRomaji: media.nameRomaji,
                userPreferredName: media.userPreferredName,
                anime: media.anime,
                manga: media.manga,
                format: media.format,
                status: media.status,
              );
            } else {
              anilistMedia = await Anilist.query?.getMedia(malId, mal: true);
              if (anilistMedia != null && anilistMedia.id > 0) {
                media.idAnilist = anilistMedia.id;
                _saveIdMapping(anilistId: anilistMedia.id, malId: malId);
              }
            }

            if (anilistMedia != null) {
              anilistMedia
                ..userStatus = _mapMalStatusToAnilist(media.userStatus)
                ..userProgress = media.userProgress
                ..userScore = media.userScore
                ..notes = media.notes
                ..userStartedAt = media.userStartedAt
                ..userCompletedAt = media.userCompletedAt
                ..userRepeat = media.userRepeat;
              await Anilist.mutations?.editList(anilistMedia);
            }
          }
        } catch (e) {
          debugPrint("TrackSyncManager: Sync edit to AniList error: $e");
        }
      }
    } else {
      await Anilist.mutations?.editList(media, customList: customList);

      if (malLoggedIn) {
        try {
          var malId = media.idMAL ?? _anilistToMalIdMap[media.id];
          if (malId == null || malId <= 0) {
            final fetched = await Anilist.query?.getMedia(media.id);
            if (fetched?.idMAL != null) {
              malId = fetched!.idMAL;
            }
          }
          if (malId != null && malId > 0) {
            _saveIdMapping(anilistId: media.id, malId: malId);
            final isAnime = _isMediaAnime(media);
            final malMedia = Media(
              id: malId,
              idMAL: malId,
              mal: true,
              name: media.name,
              nameRomaji: media.nameRomaji,
              userPreferredName: media.userPreferredName,
              anime: isAnime ? (media.anime ?? Anime()) : null,
              manga: !isAnime ? (media.manga ?? Manga()) : null,
              format: media.format,
              status: media.status,
            )
              ..userStatus = _mapAnilistStatusToMal(media.userStatus, isAnime)
              ..userProgress = media.userProgress
              ..userScore = media.userScore
              ..notes = media.notes
              ..userStartedAt = media.userStartedAt
              ..userCompletedAt = media.userCompletedAt
              ..userRepeat = media.userRepeat;
            await Mal.mutations?.editList(malMedia);
          }
        } catch (e) {
          debugPrint("TrackSyncManager: Sync edit to MAL error: $e");
        }
      }
    }

    ApiCacheManager.instance.invalidate('anilist_home_page');
    ApiCacheManager.instance.invalidate('mal_home_page');
    if (anilistLoggedIn) {
      Refresh.trigger(RefreshId.Anilist.homePage);
    }
    if (malLoggedIn) {
      Refresh.trigger(RefreshId.Mal.homePage);
    }

    Refresh.trigger(media.id);
    if (media.idMAL != null) {
      Refresh.trigger(media.idMAL!);
    }
    if (media.idAnilist != null) {
      Refresh.trigger(media.idAnilist!);
    }
  }

  Future<void> syncDeleteFromList({
    required Media media,
    bool fromMal = false,
  }) async {
    _ensureIdMapsLoaded();
    final bool anilistLoggedIn =
        Anilist.token.value.isNotEmpty && Anilist.userid != null;
    final bool malLoggedIn = Mal.token.value.isNotEmpty;

    // Instantly remove live card from memory and invalidate cache (0ms)
    _removeLiveCard(media);

    if (fromMal) {
      await Mal.mutations?.deleteFromList(media);
      if (anilistLoggedIn) {
        try {
          final malId = media.idMAL ?? (media.mal ? media.id : null);
          if (malId != null) {
            int? anilistId = media.idAnilist ?? _malToAnilistIdMap[malId];
            Media? fetchedAnilistMedia;
            if (anilistId == null || anilistId <= 0) {
              fetchedAnilistMedia = await Anilist.query?.getMedia(malId, mal: true);
              anilistId = fetchedAnilistMedia?.id;
              if (anilistId != null && anilistId > 0) {
                _saveIdMapping(anilistId: anilistId, malId: malId);
              }
            }
            if (anilistId != null && anilistId > 0) {
              await Anilist.mutations?.deleteFromList(Media(
                id: anilistId,
                idMAL: malId,
                idAnilist: anilistId,
                mal: false,
                userListId: fetchedAnilistMedia?.userListId ?? media.userListId,
                nameRomaji: media.nameRomaji,
                userPreferredName: media.userPreferredName,
              ));
            }
          }
        } catch (e) {
          debugPrint("TrackSyncManager: Sync delete to AniList error: $e");
        }
      }
    } else {
      await Anilist.mutations?.deleteFromList(media);
      if (malLoggedIn) {
        try {
          var malId = media.idMAL ?? _anilistToMalIdMap[media.id];
          if (malId != null && malId > 0) {
            await Mal.mutations?.deleteFromList(Media(
              id: malId,
              idMAL: malId,
              mal: true,
              nameRomaji: media.nameRomaji,
              userPreferredName: media.userPreferredName,
            ));
          }
        } catch (e) {
          debugPrint("TrackSyncManager: Sync delete to MAL error: $e");
        }
      }
    }

    ApiCacheManager.instance.invalidate('anilist_home_page');
    ApiCacheManager.instance.invalidate('mal_home_page');
    if (anilistLoggedIn) {
      Refresh.trigger(RefreshId.Anilist.homePage);
    }
    if (malLoggedIn) {
      Refresh.trigger(RefreshId.Mal.homePage);
    }

    _userMediaCache.remove(media.id);
    if (media.idMAL != null) _userMediaCache.remove(media.idMAL!);
    if (media.idAnilist != null) _userMediaCache.remove(media.idAnilist!);

    Refresh.trigger(media.id);
    if (media.idMAL != null) {
      Refresh.trigger(media.idMAL!);
    }
    if (media.idAnilist != null) {
      Refresh.trigger(media.idAnilist!);
    }
  }

  static String _mapMalStatusToAnilist(String? malStatus) {
    if (malStatus == null || malStatus.isEmpty) return "PLANNING";
    final s = malStatus.toLowerCase().replaceAll(' ', '_');
    if (s == 'watching' || s == 'reading' || s == 'current') return 'CURRENT';
    if (s == 'completed') return 'COMPLETED';
    if (s == 'on_hold' || s == 'paused' || s == 'onhold') return 'PAUSED';
    if (s == 'dropped') return 'DROPPED';
    if (s == 'plan_to_watch' || s == 'plan_to_read' || s == 'planning') return 'PLANNING';
    if (s == 'rewatching' || s == 'rereading' || s == 'repeating') return 'REPEATING';
    return 'CURRENT';
  }

  static String _mapAnilistStatusToMal(String? anilistStatus, bool isAnime) {
    if (anilistStatus == null || anilistStatus.isEmpty) {
      return isAnime ? 'plan_to_watch' : 'plan_to_read';
    }
    final s = anilistStatus.toUpperCase();
    if (s == 'CURRENT' || s == 'WATCHING' || s == 'READING') {
      return isAnime ? 'watching' : 'reading';
    }
    if (s == 'PLANNING' || s == 'PLAN TO WATCH' || s == 'PLAN TO READ') {
      return isAnime ? 'plan_to_watch' : 'plan_to_read';
    }
    if (s == 'COMPLETED') return 'completed';
    if (s == 'PAUSED' || s == 'ON HOLD') return 'on_hold';
    if (s == 'DROPPED') return 'dropped';
    if (s == 'REPEATING' || s == 'REWATCHING' || s == 'REREADING') {
      return isAnime ? 'watching' : 'reading';
    }
    return isAnime ? 'watching' : 'reading';
  }
}
