import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:get/get.dart';
import '../Api/Anilist/Anilist.dart';
import '../Api/Anilist/AnilistMutations.dart';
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
import '../Theme/LanguageSwitcher.dart';
import 'ApiCacheManager.dart';

class _TrackSnapshot {
  final int? progress;
  final String? status;
  final int? score;
  final bool deleted;
  final DateTime timestamp;

  _TrackSnapshot({
    this.progress,
    this.status,
    this.score,
    this.deleted = false,
    DateTime? timestamp,
  }) : timestamp = timestamp ?? DateTime.now();

  void applyTo(Media target) {
    if (deleted) {
      target.userStatus = null;
      target.userProgress = null;
      target.userScore = 0;
      return;
    }
    if (progress != null) target.userProgress = progress;
    if (status != null) {
      target.userStatus = target.mal
          ? TrackSyncManager._mapAnilistStatusToMal(status, target.anime != null)
          : TrackSyncManager._mapMalStatusToAnilist(status);
    }
    if (score != null) target.userScore = score;
  }
}

class TrackSyncManager {
  static final TrackSyncManager instance = TrackSyncManager._internal();
  TrackSyncManager._internal();

  static const String _prefMalToAnilistKey = 'track_sync_mal_to_anilist_ids';
  static const String _prefAnilistToMalKey = 'track_sync_anilist_to_mal_ids';
  static const int _maxPersistedIdMappings = 500;
  static const Duration _progressDedupWindow = Duration(seconds: 15);

  final Map<String, int> _malToAnilistIdMap = {};
  final Map<String, int> _anilistToMalIdMap = {};
  final Map<String, int> _recentProgressMap = {};
  final Map<String, DateTime> _recentProgressTimestamps = {};
  final Map<String, _TrackSnapshot> _recentSnapshots = {};
  final Map<String, Media> _userMediaCache = {};
  final Map<String, Future<bool>> _inFlightProgressSyncs = {};
  final Map<String, ({int progress, DateTime timestamp})> _recentCompletedSyncs = {};
  bool _idMapsLoaded = false;

  static String _typePrefix(bool isAnime) => isAnime ? 'anime' : 'manga';
  static String _typedKey(int id, bool isAnime) => '${_typePrefix(isAnime)}:$id';

  void _ensureIdMapsLoaded() {
    if (_idMapsLoaded) return;
    _idMapsLoaded = true;
    _loadIdMap(_prefMalToAnilistKey, _malToAnilistIdMap);
    _loadIdMap(_prefAnilistToMalKey, _anilistToMalIdMap);
  }

  void _loadIdMap(String key, Map<String, int> target) {
    try {
      final raw = loadCustomData<String>(key);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        decoded.forEach((k, v) {
          final rawKey = k.toString();
          final intVal = v is int ? v : int.tryParse(v.toString());
          if (intVal == null || intVal <= 0) return;

          if (rawKey.startsWith('anime:') || rawKey.startsWith('manga:')) {
            final suffix = int.tryParse(rawKey.split(':').last);
            if (suffix != null && suffix > 0) {
              target[rawKey] = intVal;
            }
          } else {
            final legacyId = int.tryParse(rawKey);
            if (legacyId != null && legacyId > 0) {
              target.putIfAbsent(_typedKey(legacyId, true), () => intVal);
            }
          }
        });
      }
    } catch (_) {}
  }

  void _saveIdMapping({
    required int anilistId,
    required int malId,
    required bool isAnime,
  }) {
    if (anilistId <= 0 || malId <= 0) return;
    _ensureIdMapsLoaded();
    final malKey = _typedKey(malId, isAnime);
    final alKey = _typedKey(anilistId, isAnime);
    final changed = _malToAnilistIdMap[malKey] != anilistId ||
        _anilistToMalIdMap[alKey] != malId;
    if (!changed) return;

    _malToAnilistIdMap[malKey] = anilistId;
    _anilistToMalIdMap[alKey] = malId;

    while (_malToAnilistIdMap.length > _maxPersistedIdMappings) {
      _malToAnilistIdMap.remove(_malToAnilistIdMap.keys.first);
    }
    while (_anilistToMalIdMap.length > _maxPersistedIdMappings) {
      _anilistToMalIdMap.remove(_anilistToMalIdMap.keys.first);
    }

    try {
      saveCustomData(_prefMalToAnilistKey, jsonEncode(_malToAnilistIdMap));
      saveCustomData(_prefAnilistToMalKey, jsonEncode(_anilistToMalIdMap));
    } catch (_) {}
  }

  int? getRecentProgress(int mediaId, {bool? isAnime}) {
    if (isAnime != null) {
      return _recentProgressMap[_typedKey(mediaId, isAnime)];
    }
    return _recentProgressMap[_typedKey(mediaId, true)] ??
        _recentProgressMap[_typedKey(mediaId, false)];
  }

  Media? getUserMedia(int mediaId, {bool? isAnime}) {
    if (isAnime != null) {
      return _userMediaCache[_typedKey(mediaId, isAnime)];
    }
    return _userMediaCache[_typedKey(mediaId, true)] ??
        _userMediaCache[_typedKey(mediaId, false)];
  }

  void clearRecentOverrides() {
    _recentProgressMap.clear();
    _recentProgressTimestamps.clear();
    _recentSnapshots.clear();
    _recentCompletedSyncs.clear();
    _inFlightProgressSyncs.clear();
  }

  /// Clears only local overrides recorded before [cutoff], preserving any
  /// progress syncs that started/completed while a remote refresh was in flight.
  void clearRecentOverridesBefore(DateTime cutoff) {
    _recentSnapshots.removeWhere((_, snap) => !snap.timestamp.isAfter(cutoff));
    _recentProgressTimestamps.removeWhere((key, ts) {
      if (!ts.isAfter(cutoff)) {
        _recentProgressMap.remove(key);
        return true;
      }
      return false;
    });
    _recentProgressMap.removeWhere((key, _) => !_recentProgressTimestamps.containsKey(key));
    _recentCompletedSyncs.removeWhere((_, entry) => !entry.timestamp.isAfter(cutoff));
  }

  /// Overlays a local snapshot only if it was recorded after [cutoff].
  void applyToMediaIfNewerThan(Media media, DateTime cutoff) {
    if (media.simkl) return;
    final isAnime = _isMediaAnime(media);
    final snap = _recentSnapshots[_typedKey(media.id, isAnime)] ??
        (media.idMAL != null
            ? _recentSnapshots[_typedKey(media.idMAL!, isAnime)]
            : null) ??
        (media.idAnilist != null
            ? _recentSnapshots[_typedKey(media.idAnilist!, isAnime)]
            : null);
    if (snap != null && snap.timestamp.isAfter(cutoff)) {
      snap.applyTo(media);
      return;
    }
    for (final id in [media.id, media.idMAL, media.idAnilist]) {
      if (id == null || id <= 0) continue;
      final key = _typedKey(id, isAnime);
      final ts = _recentProgressTimestamps[key];
      final recent = _recentProgressMap[key];
      if (ts != null && recent != null && ts.isAfter(cutoff)) {
        media.userProgress = recent;
        return;
      }
    }
  }

  _TrackSnapshot? _lookupSnapshot(Media media, {DateTime? newerThan}) {
    final isAnime = _isMediaAnime(media);
    final snap = _recentSnapshots[_typedKey(media.id, isAnime)] ??
        (media.idMAL != null
            ? _recentSnapshots[_typedKey(media.idMAL!, isAnime)]
            : null) ??
        (media.idAnilist != null
            ? _recentSnapshots[_typedKey(media.idAnilist!, isAnime)]
            : null);
    if (snap == null) return null;
    if (newerThan != null && !snap.timestamp.isAfter(newerThan)) return null;
    return snap;
  }

  /// Applies recent local tracking snapshots onto [map] and removes entries
  /// whose resolved status no longer belongs in status-scoped home buckets
  /// (for example, evicting COMPLETED shows from Continue Watching).
  void reconcileHomeMap(
    Map<String, List<Media>> map, {
    bool isMal = false,
    DateTime? newerThan,
  }) {
    if (map.isEmpty) return;

    bool isContinueStatus(String status) {
      final norm = status.toLowerCase().replaceAll(' ', '_');
      return norm == 'current' ||
          norm == 'watching' ||
          norm == 'reading' ||
          norm == 'repeating' ||
          norm == 'rewatching' ||
          norm == 'rereading';
    }

    bool isPlannedStatus(String status) {
      final norm = status.toLowerCase().replaceAll(' ', '_');
      return norm == 'planning' ||
          norm == 'plan_to_watch' ||
          norm == 'plan_to_read';
    }

    bool isOnHoldStatus(String status) {
      final norm = status.toLowerCase().replaceAll(' ', '_');
      return norm == 'on_hold' || norm == 'onhold' || norm == 'paused';
    }

    bool isDroppedStatus(String status) {
      final norm = status.toLowerCase().replaceAll(' ', '_');
      return norm == 'dropped';
    }

    for (final entry in map.entries) {
      final key = entry.key;
      final list = entry.value;
      if (list.isEmpty) continue;

      final isContinueBucket = isMal
          ? (key == 'Watching' || key == 'Reading')
          : (key == 'currentAnime' || key == 'currentManga');
      final isPlannedBucket = isMal
          ? (key == 'PlanToWatch' || key == 'PlanToRead')
          : (key == 'currentAnimePlanned' || key == 'currentMangaPlanned');
      final isOnHoldBucket = isMal &&
          (key == 'OnHold' || key == 'OnHoldReading');
      final isDroppedBucket = isMal &&
          (key == 'Dropped' || key == 'DroppedReading');
      final isStatusBucket = isContinueBucket ||
          isPlannedBucket ||
          isOnHoldBucket ||
          isDroppedBucket;

      for (var i = list.length - 1; i >= 0; i--) {
        final media = list[i];
        if (media.simkl) continue;
        final snap = _lookupSnapshot(media, newerThan: newerThan);
        if (newerThan != null) {
          applyToMediaIfNewerThan(media, newerThan);
        } else {
          applyToMedia(media);
        }

        if (!isStatusBucket) continue;

        if (snap != null && snap.deleted) {
          list.removeAt(i);
          continue;
        }

        final status = media.userStatus;
        if (status == null || status.trim().isEmpty) continue;

        if (isContinueBucket && !isContinueStatus(status)) {
          list.removeAt(i);
        } else if (isPlannedBucket && !isPlannedStatus(status)) {
          list.removeAt(i);
        } else if (isOnHoldBucket && !isOnHoldStatus(status)) {
          list.removeAt(i);
        } else if (isDroppedBucket && !isDroppedStatus(status)) {
          list.removeAt(i);
        }
      }
    }
  }

  /// Overlays the most recent local mutation snapshot (progress, status, score,
  /// or deletion) onto [media], supporting both increments and resets.
  void applyToMedia(Media media) {
    if (media.simkl) return;
    final isAnime = _isMediaAnime(media);
    final snap = _recentSnapshots[_typedKey(media.id, isAnime)] ??
        (media.idMAL != null
            ? _recentSnapshots[_typedKey(media.idMAL!, isAnime)]
            : null) ??
        (media.idAnilist != null
            ? _recentSnapshots[_typedKey(media.idAnilist!, isAnime)]
            : null);
    if (snap != null) {
      snap.applyTo(media);
      return;
    }
    final recent = getRecentProgress(media.id, isAnime: isAnime) ??
        (media.idMAL != null
            ? getRecentProgress(media.idMAL!, isAnime: isAnime)
            : null) ??
        (media.idAnilist != null
            ? getRecentProgress(media.idAnilist!, isAnime: isAnime)
            : null);
    if (recent != null) {
      media.userProgress = recent;
    }
  }

  static int _parseProgressNumber(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return 0;
    final direct = double.tryParse(trimmed);
    if (direct != null && direct.isFinite) return direct.toInt();
    final match = RegExp(r'(\d+(?:\.\d+)?)').firstMatch(trimmed);
    if (match != null) {
      return (double.tryParse(match.group(1)!) ?? 0).toInt();
    }
    return trimmed.toDouble().toInt();
  }

  void _recordSnapshotForMedia(Media media, _TrackSnapshot snap, bool isAnime) {
    final anilistId = media.idAnilist ??
        (!media.mal ? media.id : _malToAnilistIdMap[_typedKey(media.id, isAnime)]);
    final malId = media.idMAL ??
        (media.mal ? media.id : _anilistToMalIdMap[_typedKey(media.id, isAnime)]);
    _recentSnapshots[_typedKey(media.id, isAnime)] = snap;
    if (anilistId != null && anilistId > 0) {
      _recentSnapshots[_typedKey(anilistId, isAnime)] = snap;
    }
    if (malId != null && malId > 0) {
      _recentSnapshots[_typedKey(malId, isAnime)] = snap;
    }
  }

  void recordUserMedia(Media media) {
    if (media.userStatus != null) {
      final isAnime = _isMediaAnime(media);
      _userMediaCache[_typedKey(media.id, isAnime)] = media;
      if (media.idMAL != null) {
        _userMediaCache[_typedKey(media.idMAL!, isAnime)] = media;
      }
      if (media.idAnilist != null) {
        _userMediaCache[_typedKey(media.idAnilist!, isAnime)] = media;
      }
    }
  }

  void recordProgress(int mediaId, int progress, {bool isAnime = true}) {
    final key = _typedKey(mediaId, isAnime);
    _recentProgressMap[key] = progress;
    _recentProgressTimestamps[key] = DateTime.now();
    final cached = _userMediaCache[key];
    if (cached != null) {
      cached.userProgress = progress;
    }
  }

  bool _matchesMedia(Media a, Media b) {
    final isAnime = _isMediaAnime(a);
    if (isAnime != _isMediaAnime(b)) return false;

    if (a.mal == b.mal && a.id == b.id) return true;
    if (b.idMAL != null && a.idMAL != null && a.idMAL! > 0 && a.idMAL == b.idMAL) {
      return true;
    }
    if (b.idAnilist != null &&
        a.idAnilist != null &&
        a.idAnilist! > 0 &&
        a.idAnilist == b.idAnilist) {
      return true;
    }
    if (a.mal && b.idMAL != null && b.idMAL! > 0 && a.id == b.idMAL) return true;
    if (!a.mal && b.idAnilist != null && b.idAnilist! > 0 && a.id == b.idAnilist) {
      return true;
    }
    if (b.mal && a.idMAL != null && a.idMAL! > 0 && a.idMAL == b.id) return true;
    if (!b.mal && a.idAnilist != null && a.idAnilist! > 0 && a.idAnilist == b.id) {
      return true;
    }

    final mappedAnilistId = b.mal
        ? _malToAnilistIdMap[_typedKey(b.id, isAnime)]
        : (b.idMAL != null ? _malToAnilistIdMap[_typedKey(b.idMAL!, isAnime)] : null);
    if (mappedAnilistId != null &&
        ((!a.mal && a.id == mappedAnilistId) || a.idAnilist == mappedAnilistId)) {
      return true;
    }

    final mappedMalId = !b.mal
        ? _anilistToMalIdMap[_typedKey(b.id, isAnime)]
        : (b.idAnilist != null
            ? _anilistToMalIdMap[_typedKey(b.idAnilist!, isAnime)]
            : null);
    if (mappedMalId != null &&
        ((a.mal && a.id == mappedMalId) || a.idMAL == mappedMalId)) {
      return true;
    }
    return false;
  }

  void _writeThroughHomeCache(
    String cacheKey,
    Map<String, List<Media>> map, {
    Duration fallbackTtl = const Duration(minutes: 30),
  }) {
    if (map.isEmpty) return;
    final hasAnyData = map.values.any((list) => list.isNotEmpty);
    final existingTtl = ApiCacheManager.instance.remainingTtl(cacheKey);
    if (!hasAnyData && existingTtl == null) return;
    try {
      final ttl = existingTtl ?? fallbackTtl;
      ApiCacheManager.instance.set(
        cacheKey,
        MediaMapWrapper(mediaMap: map).toJson(),
        ttl: ttl,
      );
    } catch (e) {
      debugPrint('TrackSyncManager write-through error for $cacheKey: $e');
    }
  }

  bool _isInPersistentFrameCallbacks() {
    try {
      return SchedulerBinding.instance.schedulerPhase ==
          SchedulerPhase.persistentCallbacks;
    } catch (_) {
      return false;
    }
  }

  void _runOutsideBuildPhase(VoidCallback action) {
    if (_isInPersistentFrameCallbacks()) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        try {
          action();
        } catch (e) {
          debugPrint('TrackSyncManager deferred UI sync error: $e');
        }
      });
      return;
    }
    action();
  }

  void _patchCachedHomeMap(
    String cacheKey,
    Media media,
    _TrackSnapshot snap,
  ) {
    final cached = ApiCacheManager.instance.get<Map<String, dynamic>>(cacheKey);
    if (cached == null) return;
    try {
      final map = MediaMapWrapper.fromJson(cached).mediaMap;
      if (map.isEmpty) return;
      var changed = false;
      final isAnime = _isMediaAnime(media);
      final norm = (snap.status ?? '').toLowerCase().replaceAll(' ', '_');
      final isContinue = norm == 'current' ||
          norm == 'watching' ||
          norm == 'reading' ||
          norm == 'repeating' ||
          norm == 'rewatching' ||
          norm == 'rereading';
      final isPlanned =
          norm == 'planning' || norm == 'plan_to_watch' || norm == 'plan_to_read';
      final isOnHold = norm == 'on_hold' || norm == 'onhold' || norm == 'paused';
      final isDropped = norm == 'dropped';
      final isMalCache = cacheKey.startsWith('mal_');

      for (final entry in map.entries) {
        final key = entry.key;
        final list = entry.value;
        final idx = list.indexWhere((m) => _matchesMedia(m, media));
        final isContinueBucket = isMalCache
            ? (isAnime ? key == 'Watching' : key == 'Reading')
            : (isAnime ? key == 'currentAnime' : key == 'currentManga');
        final isPlannedBucket = isMalCache
            ? (isAnime ? key == 'PlanToWatch' : key == 'PlanToRead')
            : (isAnime ? key == 'currentAnimePlanned' : key == 'currentMangaPlanned');
        final isOnHoldBucket = isMalCache &&
            (isAnime ? key == 'OnHold' : key == 'OnHoldReading');
        final isDroppedBucket = isMalCache &&
            (isAnime ? key == 'Dropped' : key == 'DroppedReading');

        if (snap.deleted) {
          if (idx >= 0) {
            list.removeWhere((m) => _matchesMedia(m, media));
            changed = true;
          }
          continue;
        }
        if (isContinueBucket) {
          if (isContinue && idx >= 0) {
            snap.applyTo(list[idx]);
            final item = list.removeAt(idx);
            list.insert(0, item);
            changed = true;
          } else if (!isContinue && idx >= 0) {
            list.removeWhere((m) => _matchesMedia(m, media));
            changed = true;
          }
        } else if (isPlannedBucket) {
          if (isPlanned && idx >= 0) {
            snap.applyTo(list[idx]);
            changed = true;
          } else if (!isPlanned && idx >= 0) {
            list.removeWhere((m) => _matchesMedia(m, media));
            changed = true;
          }
        } else if (isOnHoldBucket) {
          if (isOnHold && idx >= 0) {
            snap.applyTo(list[idx]);
            changed = true;
          } else if (!isOnHold && idx >= 0) {
            list.removeWhere((m) => _matchesMedia(m, media));
            changed = true;
          }
        } else if (isDroppedBucket) {
          if (isDropped && idx >= 0) {
            snap.applyTo(list[idx]);
            changed = true;
          } else if (!isDropped && idx >= 0) {
            list.removeWhere((m) => _matchesMedia(m, media));
            changed = true;
          }
        } else if (idx >= 0) {
          snap.applyTo(list[idx]);
          changed = true;
        }
      }
      if (changed) {
        _writeThroughHomeCache(cacheKey, map);
      }
    } catch (e) {
      debugPrint('TrackSyncManager _patchCachedHomeMap error for $cacheKey: $e');
    }
  }

  void _invalidateMediaCaches(Media media, {bool preserveHomeCaches = false}) {
    final isAnime = _isMediaAnime(media);
    final malId = media.idMAL ?? (media.mal ? media.id : _anilistToMalIdMap[_typedKey(media.id, isAnime)]);
    final anilistId = media.idAnilist ?? (!media.mal ? media.id : _malToAnilistIdMap[_typedKey(media.id, isAnime)]);

    if (!preserveHomeCaches) {
      ApiCacheManager.instance.invalidate('anilist_home_page');
      ApiCacheManager.instance.invalidate('mal_home_page');
    }
    ApiCacheManager.instance.invalidatePrefix('anilist_user_');
    ApiCacheManager.instance.invalidatePrefix('anilist_anime_page_');
    ApiCacheManager.instance.invalidatePrefix('anilist_manga_page_');
    ApiCacheManager.instance.invalidate('mal_user_anime_list');
    ApiCacheManager.instance.invalidate('mal_user_manga_list');
    ApiCacheManager.instance.invalidate('mal_animelist');
    ApiCacheManager.instance.invalidate('mal_mangalist');
    ApiCacheManager.instance.invalidatePrefix('myanimelist_user_medialist_');
    ApiCacheManager.instance.invalidatePrefix('anilist_user_medialist_');
    ApiCacheManager.instance.invalidatePrefix('mal_anime_page_');
    ApiCacheManager.instance.invalidatePrefix('mal_manga_page');

    ApiCacheManager.instance.invalidate('anilist_details_${media.id}');
    if (anilistId != null && anilistId > 0) {
      ApiCacheManager.instance.invalidate('anilist_details_$anilistId');
    }
    if (malId != null && malId > 0) {
      ApiCacheManager.instance.invalidate(
        'mal_details_${isAnime ? 'anime' : 'manga'}_$malId',
      );
    }
  }

  String _computeExpectedProgressStatus(
    Media media,
    int progress,
    int? oldProgress,
    String? oldStatus,
    bool isAnime,
  ) {
    final total = isAnime ? media.anime?.totalEpisodes : media.manga?.totalChapters;
    if (total != null && total > 0 && progress >= total) {
      return 'COMPLETED';
    }
    final upper = oldStatus?.toUpperCase();
    final isRewatch = upper == 'REPEATING' ||
        upper == 'REWATCHING' ||
        upper == 'REREADING' ||
        (upper == 'COMPLETED' && oldProgress != null && progress < oldProgress);
    if (isRewatch) return 'REPEATING';
    return 'CURRENT';
  }

  void _recordResolvedIdsProgress(Media media, int progress, bool isAnime) {
    final now = DateTime.now();
    final k1 = _typedKey(media.id, isAnime);
    _recentProgressMap[k1] = progress;
    _recentProgressTimestamps[k1] = now;
    if (media.idMAL != null && media.idMAL! > 0) {
      final k2 = _typedKey(media.idMAL!, isAnime);
      _recentProgressMap[k2] = progress;
      _recentProgressTimestamps[k2] = now;
    }
    if (media.idAnilist != null && media.idAnilist! > 0) {
      final k3 = _typedKey(media.idAnilist!, isAnime);
      _recentProgressMap[k3] = progress;
      _recentProgressTimestamps[k3] = now;
    }
  }

  List<MediaListViewModel> _findActiveMediaListViewModels() {
    final tags = <String>{
      '${getString.anilist}_anime',
      '${getString.anilist}_manga',
      '${getString.mal}_anime',
      '${getString.mal}_manga',
      'AniList_anime',
      'AniList_manga',
      'MyAnimeList_anime',
      'MyAnimeList_manga',
    };
    final result = <MediaListViewModel>[];
    final seen = <MediaListViewModel>{};
    if (Get.isRegistered<MediaListViewModel>()) {
      final vm = Get.find<MediaListViewModel>();
      if (seen.add(vm)) result.add(vm);
    }
    for (final tag in tags) {
      if (Get.isRegistered<MediaListViewModel>(tag: tag)) {
        final vm = Get.find<MediaListViewModel>(tag: tag);
        if (seen.add(vm)) result.add(vm);
      }
    }
    return result;
  }

  String? _matchingBucketKey(Iterable<String> keys, String normStatus) {
    bool isAll(String k) => k.toLowerCase() == 'all';
    for (final k in keys) {
      if (isAll(k)) continue;
      final kl = k.toLowerCase();
      if (normStatus == 'completed' && kl == 'completed') return k;
      if ((normStatus == 'current' || normStatus == 'watching') &&
          (kl == 'watching' || kl == 'current')) {
        return k;
      }
      if ((normStatus == 'current' || normStatus == 'reading') &&
          (kl == 'reading' || kl == 'current')) {
        return k;
      }
      if ((normStatus == 'repeating' || normStatus == 'rewatching' || normStatus == 'rereading') &&
          (kl == 'repeating' || kl == 'rewatching' || kl == 'rereading' || kl == 'watching' || kl == 'reading')) {
        return k;
      }
      if ((normStatus == 'planning' || normStatus == 'plan_to_watch' || normStatus == 'plan_to_read') &&
          (kl.contains('plan'))) {
        return k;
      }
      if ((normStatus == 'paused' || normStatus == 'on_hold' || normStatus == 'onhold') &&
          (kl == 'paused' || kl.contains('hold'))) {
        return k;
      }
      if (normStatus == 'dropped' && kl == 'dropped') return k;
    }
    return null;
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
    final isAnime = _isMediaAnime(media);
    final snap = _TrackSnapshot(
      progress: progress,
      status: status ?? media.userStatus,
      score: score ?? media.userScore,
    );
    _recordSnapshotForMedia(media, snap, isAnime);

    // 1. Invalidate non-home derived caches; home caches are patched write-through below.
    _invalidateMediaCaches(media, preserveHomeCaches: true);

    void applyLiveUiUpdates() {
      bool wroteAnilistHome = false;
      bool wroteMalHome = false;

      // 2. Optimistically update AnilistHomeScreen in memory
      try {
        if (Get.isRegistered<AnilistHomeScreen>(tag: "AnilistHomeScreen")) {
          final anilistHome = Get.find<AnilistHomeScreen>(tag: "AnilistHomeScreen");

          final anilistId = media.idAnilist ??
              (!media.mal ? media.id : _malToAnilistIdMap[_typedKey(media.id, isAnime)]);
          final effectiveAnilistId = (anilistId != null && anilistId > 0) ? anilistId : (!media.mal ? media.id : null);

          Media createAnilistCard() => Media(
            id: effectiveAnilistId ?? media.id,
            idMAL: media.idMAL ?? (media.mal ? media.id : _anilistToMalIdMap[_typedKey(media.id, isAnime)]),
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
            typeMAL: media.typeMAL,
            status: media.status,
            meanScore: media.meanScore,
            genres: media.genres,
            airingAtTimestamp: media.airingAtTimestamp,
            timeUntilAiring: media.timeUntilAiring,
            userProgress: progress,
            userScore: score ?? media.userScore,
            userStatus: status ?? 'CURRENT',
            userRepeat: media.userRepeat,
            userStartedAt: media.userStartedAt,
            userCompletedAt: media.userCompletedAt,
            notes: media.notes,
            isListPrivate: media.isListPrivate,
            isFav: media.isFav,
            cameFromContinue: true,
            cameFromHome: true,
          );

          void updateAnilistList(Rx<List<Media>?> rxList, {
            required bool shouldContain,
            bool moveToTop = false,
            bool insertIfMissing = true,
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
                if (media.idMAL != null && media.idMAL! > 0) {
                  existing.idMAL ??= media.idMAL;
                }
                if (media.idAnilist != null && media.idAnilist! > 0) {
                  existing.idAnilist ??= media.idAnilist;
                }
                if (existing.anime != null && media.anime?.totalEpisodes != null && media.anime!.totalEpisodes! > 0) {
                  existing.anime!.totalEpisodes ??= media.anime!.totalEpisodes;
                }
                if (existing.manga != null && media.manga?.totalChapters != null && media.manga!.totalChapters! > 0) {
                  existing.manga!.totalChapters ??= media.manga!.totalChapters;
                }
                // Deduplicate any extra card added before cross-provider ID resolution
                for (int i = updated.length - 1; i >= 0; i--) {
                  if (i != existingIdx && _matchesMedia(updated[i], media)) {
                    updated.removeAt(i);
                  }
                }
                final currentIdx = updated.indexOf(existing);
                if (moveToTop && currentIdx > 0) {
                  updated.removeAt(currentIdx);
                  updated.insert(0, existing);
                }
              } else if (insertIfMissing) {
                updated.insert(0, createAnilistCard());
              }
            } else {
              updated.removeWhere((m) => _matchesMedia(m, media));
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
            updateAnilistList(anilistHome.animeFav, shouldContain: true, insertIfMissing: false);
          } else {
            updateAnilistList(anilistHome.mangaContinue, shouldContain: isContinue, moveToTop: true);
            updateAnilistList(anilistHome.mangaPlanned, shouldContain: isPlanned, moveToTop: true);
            updateAnilistList(anilistHome.mangaFav, shouldContain: true, insertIfMissing: false);
          }
          if (anilistHome.recommendation.value != null) {
            updateAnilistList(
              anilistHome.recommendation,
              shouldContain: true,
              insertIfMissing: false,
            );
          }
          if (anilistHome.hidden.value != null) {
            updateAnilistList(
              anilistHome.hidden,
              shouldContain: true,
              insertIfMissing: false,
            );
          }
          if (anilistHome.animeContinue.value != null) {
            _writeThroughHomeCache('anilist_home_page', {
              'currentAnime': anilistHome.animeContinue.value ?? [],
              'favoriteAnime': anilistHome.animeFav.value ?? [],
              'currentAnimePlanned': anilistHome.animePlanned.value ?? [],
              'currentManga': anilistHome.mangaContinue.value ?? [],
              'favoriteManga': anilistHome.mangaFav.value ?? [],
              'currentMangaPlanned': anilistHome.mangaPlanned.value ?? [],
              'recommendations': anilistHome.recommendation.value ?? [],
              'hidden': anilistHome.hidden.value ?? [],
            });
            wroteAnilistHome = true;
          }
        }
      } catch (e) {
        debugPrint("Optimistic update error for AniList home: $e");
      }

      // 3. Optimistically update MalHomeScreen in memory
      try {
        if (Get.isRegistered<MalHomeScreen>(tag: "MalHomeScreen")) {
          final malHome = Get.find<MalHomeScreen>(tag: "MalHomeScreen");

          final malId = media.idMAL ??
              (media.mal ? media.id : _anilistToMalIdMap[_typedKey(media.id, isAnime)]);
          final effectiveMalId = (malId != null && malId > 0) ? malId : (media.mal ? media.id : null);

          Media createMalCard() => Media(
            id: effectiveMalId ?? media.id,
            idMAL: effectiveMalId,
            idAnilist: media.idAnilist ?? (!media.mal ? media.id : _malToAnilistIdMap[_typedKey(media.id, isAnime)]),
            mal: true,
            name: media.name,
            nameRomaji: media.nameRomaji,
            userPreferredName: media.userPreferredName,
            cover: media.cover,
            banner: media.banner,
            anime: isAnime ? (media.anime ?? Anime()) : null,
            manga: !isAnime ? (media.manga ?? Manga()) : null,
            format: media.format,
            typeMAL: media.typeMAL,
            status: media.status,
            meanScore: media.meanScore,
            genres: media.genres,
            airingAtTimestamp: media.airingAtTimestamp,
            timeUntilAiring: media.timeUntilAiring,
            userProgress: progress,
            userScore: score ?? media.userScore,
            userStatus: status ?? (isAnime ? 'watching' : 'reading'),
            userRepeat: media.userRepeat,
            userStartedAt: media.userStartedAt,
            userCompletedAt: media.userCompletedAt,
            notes: media.notes,
            isListPrivate: media.isListPrivate,
            isFav: media.isFav,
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
                if (media.idMAL != null && media.idMAL! > 0) {
                  existing.idMAL ??= media.idMAL;
                }
                if (media.idAnilist != null && media.idAnilist! > 0) {
                  existing.idAnilist ??= media.idAnilist;
                }
                if (existing.anime != null && media.anime?.totalEpisodes != null && media.anime!.totalEpisodes! > 0) {
                  existing.anime!.totalEpisodes ??= media.anime!.totalEpisodes;
                }
                if (existing.manga != null && media.manga?.totalChapters != null && media.manga!.totalChapters! > 0) {
                  existing.manga!.totalChapters ??= media.manga!.totalChapters;
                }
                for (int i = updated.length - 1; i >= 0; i--) {
                  if (i != existingIdx && _matchesMedia(updated[i], media)) {
                    updated.removeAt(i);
                  }
                }
                final currentIdx = updated.indexOf(existing);
                if (moveToTop && currentIdx > 0) {
                  updated.removeAt(currentIdx);
                  updated.insert(0, existing);
                }
              } else {
                updated.insert(0, createMalCard());
              }
            } else {
              updated.removeWhere((m) => _matchesMedia(m, media));
            }

            rxList.value = updated;
            rxList.refresh();
          }

          final normMalStatus = (status ?? '').toLowerCase().replaceAll(' ', '_');
          final isContinueMal = normMalStatus == 'watching' ||
              normMalStatus == 'reading' ||
              normMalStatus == 'current' ||
              normMalStatus == 'repeating' ||
              normMalStatus == 'rewatching' ||
              normMalStatus == 'rereading';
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
          if (malHome.hidden.value != null) {
            final hList = List<Media>.from(malHome.hidden.value!);
            final hIdx = hList.indexWhere((m) => _matchesMedia(m, media));
            if (hIdx >= 0) {
              hList[hIdx]
                ..userProgress = progress
                ..userStatus = status ?? hList[hIdx].userStatus
                ..userScore = score ?? hList[hIdx].userScore;
              malHome.hidden.value = hList;
              malHome.hidden.refresh();
            }
          }
          if (malHome.animeContinue.value != null) {
            _writeThroughHomeCache('mal_home_page', {
              'Watching': malHome.animeContinue.value ?? [],
              'OnHold': malHome.animeOnHold.value ?? [],
              'Dropped': malHome.animeDropped.value ?? [],
              'PlanToWatch': malHome.animePlanned.value ?? [],
              'Reading': malHome.mangaContinue.value ?? [],
              'OnHoldReading': malHome.mangaOnHold.value ?? [],
              'DroppedReading': malHome.mangaDropped.value ?? [],
              'PlanToRead': malHome.mangaPlanned.value ?? [],
              'hidden': malHome.hidden.value ?? [],
            });
            wroteMalHome = true;
          }
        }
      } catch (e) {
        debugPrint("Optimistic update error for MAL home: $e");
      }

      if (!wroteAnilistHome) {
        _patchCachedHomeMap('anilist_home_page', media, snap);
      }
      if (!wroteMalHome) {
        _patchCachedHomeMap('mal_home_page', media, snap);
      }

      // 4. Optimistically update active MediaListViewModels (tagged per service & type)
      try {
        final normStatus = (status ?? 'CURRENT').toLowerCase().replaceAll(' ', '_');
        for (final vm in _findActiveMediaListViewModels()) {
          final currentMap = vm.mediaList.value;
          if (currentMap == null) continue;
          final updatedMap = <String, List<Media>>{};
          Media? matchedClone;
          bool changed = false;
          final targetKey = _matchingBucketKey(currentMap.keys, normStatus);

          for (final entry in currentMap.entries) {
            final key = entry.key;
            final list = List<Media>.from(entry.value);
            final isAllBucket = key.toLowerCase() == 'all';
            for (int i = list.length - 1; i >= 0; i--) {
              final m = list[i];
              if (_matchesMedia(m, media)) {
                m.userProgress = progress;
                if (status != null) m.userStatus = status;
                if (score != null) m.userScore = score;
                matchedClone ??= m;
                changed = true;
                if (!isAllBucket && targetKey != null && key != targetKey) {
                  list.removeAt(i);
                }
              }
            }
            updatedMap[key] = list;
          }

          if (targetKey != null && matchedClone != null) {
            final targetList = updatedMap[targetKey] ?? <Media>[];
            if (!targetList.any((m) => _matchesMedia(m, media))) {
              targetList.insert(0, matchedClone);
              updatedMap[targetKey] = targetList;
              changed = true;
            }
          }

          if (changed) {
            vm.mediaList.value = updatedMap;
            vm.mediaList.refresh();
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

    if (_isInPersistentFrameCallbacks()) {
      // Ensure disk caches reflect the new state immediately even if Rx updates wait for post-frame.
      _patchCachedHomeMap('anilist_home_page', media, snap);
      _patchCachedHomeMap('mal_home_page', media, snap);
      _runOutsideBuildPhase(applyLiveUiUpdates);
    } else {
      applyLiveUiUpdates();
    }
  }

  void _removeLiveCard(Media media) {
    final isAnime = _isMediaAnime(media);
    final deletedSnap = _TrackSnapshot(deleted: true);
    _recordSnapshotForMedia(media, deletedSnap, isAnime);
    _invalidateMediaCaches(media, preserveHomeCaches: true);
    bool wroteAnilistHome = false;
    bool wroteMalHome = false;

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
        if (anilistHome.animeContinue.value != null) {
          _writeThroughHomeCache('anilist_home_page', {
            'currentAnime': anilistHome.animeContinue.value ?? [],
            'favoriteAnime': anilistHome.animeFav.value ?? [],
            'currentAnimePlanned': anilistHome.animePlanned.value ?? [],
            'currentManga': anilistHome.mangaContinue.value ?? [],
            'favoriteManga': anilistHome.mangaFav.value ?? [],
            'currentMangaPlanned': anilistHome.mangaPlanned.value ?? [],
            'recommendations': anilistHome.recommendation.value ?? [],
            'hidden': anilistHome.hidden.value ?? [],
          });
          wroteAnilistHome = true;
        }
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
        if (malHome.animeContinue.value != null) {
          _writeThroughHomeCache('mal_home_page', {
            'Watching': malHome.animeContinue.value ?? [],
            'OnHold': malHome.animeOnHold.value ?? [],
            'Dropped': malHome.animeDropped.value ?? [],
            'PlanToWatch': malHome.animePlanned.value ?? [],
            'Reading': malHome.mangaContinue.value ?? [],
            'OnHoldReading': malHome.mangaOnHold.value ?? [],
            'DroppedReading': malHome.mangaDropped.value ?? [],
            'PlanToRead': malHome.mangaPlanned.value ?? [],
            'hidden': malHome.hidden.value ?? [],
          });
          wroteMalHome = true;
        }
      }
    } catch (_) {}

    if (!wroteAnilistHome) {
      _patchCachedHomeMap('anilist_home_page', media, deletedSnap);
    }
    if (!wroteMalHome) {
      _patchCachedHomeMap('mal_home_page', media, deletedSnap);
    }

    try {
      for (final vm in _findActiveMediaListViewModels()) {
        final currentMap = vm.mediaList.value;
        if (currentMap == null) continue;
        final updatedMap = <String, List<Media>>{};
        bool changed = false;
        for (final entry in currentMap.entries) {
          final updated = List<Media>.from(entry.value);
          final before = updated.length;
          updated.removeWhere((m) => _matchesMedia(m, media));
          if (updated.length != before) changed = true;
          updatedMap[entry.key] = updated;
        }
        if (changed) {
          vm.mediaList.value = updatedMap;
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
  Future<bool> syncProgress({
    required Media media,
    required String episodeOrChapterNumber,
  }) async {
    if (media.simkl) return true;
    _ensureIdMapsLoaded();
    final isAnime = _isMediaAnime(media);
    if (media.idMAL != null && media.idAnilist != null) {
      _saveIdMapping(anilistId: media.idAnilist!, malId: media.idMAL!, isAnime: isAnime);
    } else if (!media.mal && media.idMAL != null) {
      _saveIdMapping(anilistId: media.id, malId: media.idMAL!, isAnime: isAnime);
    } else if (media.mal && media.idAnilist != null) {
      _saveIdMapping(anilistId: media.idAnilist!, malId: media.id, isAnime: isAnime);
    }

    final saveProgress =
        loadCustomData<bool>("${media.id}-saveProgress") ??
        loadCustomData<bool>("${media.id}-AniList-saveProgress") ??
        loadCustomData<bool>("${media.id}-MyAnimeList-saveProgress") ??
        true;

    if (!saveProgress) {
      debugPrint("TrackSyncManager: Progress saving disabled for ${media.name}");
      return true;
    }

    final progress = _parseProgressNumber(episodeOrChapterNumber);
    final mediaTypedKey = _typedKey(media.id, isAnime);
    final dedupKey = '$mediaTypedKey:$progress';

    final inFlight = _inFlightProgressSyncs[dedupKey];
    if (inFlight != null) {
      return inFlight;
    }

    final recent = _recentCompletedSyncs[mediaTypedKey];
    if (recent != null &&
        recent.progress == progress &&
        DateTime.now().difference(recent.timestamp) < _progressDedupWindow) {
      return true;
    }

    final syncFuture = _performSyncProgress(
      media: media,
      episodeOrChapterNumber: episodeOrChapterNumber,
      progress: progress,
      isAnime: isAnime,
    );
    _inFlightProgressSyncs[dedupKey] = syncFuture;
    try {
      final allSucceeded = await syncFuture;
      if (allSucceeded) {
        _recentCompletedSyncs[mediaTypedKey] = (
          progress: progress,
          timestamp: DateTime.now(),
        );
      }
      return allSucceeded;
    } finally {
      _inFlightProgressSyncs.remove(dedupKey);
    }
  }

  Media _cloneMediaForProgressSync(
    Media source, {
    required int id,
    required int? idMAL,
    required int? idAnilist,
    required bool mal,
    required bool isAnime,
    required int? oldProgress,
    required String? oldStatus,
    required int oldRepeat,
  }) {
    return Media(
      id: id,
      idMAL: idMAL,
      idAnilist: idAnilist,
      mal: mal,
      name: source.name,
      nameRomaji: source.nameRomaji,
      userPreferredName: source.userPreferredName,
      anime: isAnime ? (source.anime ?? Anime()) : null,
      manga: !isAnime ? (source.manga ?? Manga()) : null,
      format: source.format,
      typeMAL: source.typeMAL,
      status: source.status,
      userProgress: oldProgress,
      userStatus: oldStatus,
      userRepeat: oldRepeat,
      userStartedAt: source.userStartedAt,
      userCompletedAt: source.userCompletedAt,
      userListId: source.userListId,
    );
  }

  Future<bool> _performSyncProgress({
    required Media media,
    required String episodeOrChapterNumber,
    required int progress,
    required bool isAnime,
  }) async {
    final bool anilistLoggedIn =
        Anilist.token.value.isNotEmpty && Anilist.userid != null;
    final bool malLoggedIn = Mal.token.value.isNotEmpty;

    debugPrint(
      "TrackSyncManager: AniList logged in: $anilistLoggedIn | MAL logged in: $malLoggedIn | Title: ${media.name}",
    );

    // Snapshot mutable user fields before parallel provider syncs run
    final oldProgress = media.userProgress;
    final oldStatus = media.userStatus;
    final oldRepeat = media.userRepeat;
    final expectedStatus = _computeExpectedProgressStatus(
      media,
      progress,
      oldProgress,
      oldStatus,
      isAnime,
    );

    media.userProgress = progress;
    media.userStatus = expectedStatus;
    _recordResolvedIdsProgress(media, progress, isAnime);
    recordUserMedia(media);

    // Instantly update live cards in memory and invalidate home/list cache (0ms)
    _updateLiveCardProgress(
      media,
      progress,
      status: expectedStatus,
    );

    if (!anilistLoggedIn && !malLoggedIn) {
      debugPrint(
        "TrackSyncManager: Neither provider is logged in. Remote progress sync ignored silently.",
      );
      return true;
    }

    final futures = <Future<bool>>[];
    Media? anilistResultMedia;
    Media? malResultMedia;

    // Scenario 2 & 3: AniList logged in
    if (anilistLoggedIn) {
      futures.add(() async {
        final res = await _syncAnilist(
          media,
          episodeOrChapterNumber,
          isAnime: isAnime,
          oldProgress: oldProgress,
          oldStatus: oldStatus,
          oldRepeat: oldRepeat,
        );
        anilistResultMedia = res.updatedMedia;
        return res.success;
      }());
    }

    // Scenario 1 & 3: MAL logged in
    if (malLoggedIn) {
      futures.add(() async {
        final res = await _syncMal(
          media,
          episodeOrChapterNumber,
          isAnime: isAnime,
          oldProgress: oldProgress,
          oldStatus: oldStatus,
          oldRepeat: oldRepeat,
        );
        malResultMedia = res.updatedMedia;
        return res.success;
      }());
    }

    try {
      final results = await Future.wait(futures);
      final primaryResult = media.mal ? malResultMedia : anilistResultMedia;
      final secondaryResult = media.mal ? anilistResultMedia : malResultMedia;
      final effective = primaryResult ?? secondaryResult;
      final isRewatchTransition = oldStatus?.toUpperCase() == 'COMPLETED' &&
          oldProgress != null &&
          progress < oldProgress;
      String? resolvedStatus;
      if (effective != null) {
        media.userProgress = effective.userProgress ?? media.userProgress;
        resolvedStatus = effective.userStatus ?? media.userStatus;
        if (!isRewatchTransition &&
            (anilistResultMedia?.userStatus?.toUpperCase() == 'COMPLETED' ||
                malResultMedia?.userStatus?.toUpperCase() == 'COMPLETED') &&
            (media.userProgress ?? progress) >= progress) {
          resolvedStatus = 'COMPLETED';
        }
        if (resolvedStatus != null) {
          media.userStatus = media.mal
              ? _mapAnilistStatusToMal(resolvedStatus, isAnime)
              : _mapMalStatusToAnilist(resolvedStatus);
        }
        media.userRepeat = effective.userRepeat;
        if (effective.userStartedAt?.year != null) {
          media.userStartedAt = effective.userStartedAt;
        }
        if (effective.userCompletedAt?.year != null) {
          media.userCompletedAt = effective.userCompletedAt;
        }
        if (!media.mal && anilistResultMedia?.userListId != null) {
          media.userListId = anilistResultMedia!.userListId;
        }
      }
      final confirmedProgress = media.userProgress ?? progress;
      final confirmedStatus = media.userStatus ?? expectedStatus;
      _recordResolvedIdsProgress(media, confirmedProgress, isAnime);
      recordUserMedia(media);
      // Reconciliation pass: cross-provider IDs and final status transitions are now resolved.
      _updateLiveCardProgress(
        media,
        confirmedProgress,
        status: confirmedStatus,
      );
      return results.every((ok) => ok);
    } catch (e) {
      debugPrint("TrackSyncManager sync error: $e");
      return false;
    }
  }

  Future<({bool success, Media? updatedMedia})> _syncAnilist(
    Media media,
    String episodeOrChapterNumber, {
    required bool isAnime,
    required int? oldProgress,
    required String? oldStatus,
    required int oldRepeat,
  }) async {
    try {
      if (Anilist.mutations == null) return (success: false, updatedMedia: null);

      Media? anilistMedia;
      if (!media.mal) {
        anilistMedia = _cloneMediaForProgressSync(
          media,
          id: media.id,
          idMAL: media.idMAL,
          idAnilist: media.id,
          mal: false,
          isAnime: isAnime,
          oldProgress: oldProgress,
          oldStatus: oldStatus,
          oldRepeat: oldRepeat,
        );
      } else {
        final malId = media.id;
        int? anilistId = media.idAnilist ?? _malToAnilistIdMap[_typedKey(malId, isAnime)];

        if (anilistId != null && anilistId > 0) {
          _saveIdMapping(anilistId: anilistId, malId: malId, isAnime: isAnime);
          anilistMedia = _cloneMediaForProgressSync(
            media,
            id: anilistId,
            idMAL: malId,
            idAnilist: anilistId,
            mal: false,
            isAnime: isAnime,
            oldProgress: oldProgress,
            oldStatus: oldStatus,
            oldRepeat: oldRepeat,
          );
        } else {
          final fetched = await Anilist.query?.getMedia(malId, mal: true, isAnime: isAnime);
          if (fetched != null && fetched.id > 0) {
            media.idAnilist = fetched.id;
            _saveIdMapping(anilistId: fetched.id, malId: malId, isAnime: isAnime);
            anilistMedia = _cloneMediaForProgressSync(
              fetched,
              id: fetched.id,
              idMAL: fetched.idMAL ?? malId,
              idAnilist: fetched.id,
              mal: false,
              isAnime: isAnime,
              oldProgress: fetched.userProgress ?? oldProgress,
              oldStatus: fetched.userStatus ?? oldStatus,
              oldRepeat: fetched.userRepeat,
            );
          }
        }
      }

      if (anilistMedia != null) {
        final ok = await Anilist.mutations!.setProgress(
          anilistMedia,
          episodeOrChapterNumber,
          triggerRefresh: false,
        );
        return (success: ok, updatedMedia: ok ? anilistMedia : null);
      }
      debugPrint(
        "TrackSyncManager: AniList entry not found for MAL ID ${media.id} (ignored silently)",
      );
      return (success: false, updatedMedia: null);
    } catch (e) {
      debugPrint("TrackSyncManager: AniList sync ignored silently on error: $e");
      return (success: false, updatedMedia: null);
    }
  }

  Future<({bool success, Media? updatedMedia})> _syncMal(
    Media media,
    String episodeOrChapterNumber, {
    required bool isAnime,
    required int? oldProgress,
    required String? oldStatus,
    required int oldRepeat,
  }) async {
    try {
      if (Mal.mutations == null) return (success: false, updatedMedia: null);

      final int? malId;
      if (media.mal) {
        malId = media.id;
      } else {
        var resolvedId = media.idMAL ?? _anilistToMalIdMap[_typedKey(media.id, isAnime)];
        if (resolvedId == null || resolvedId <= 0) {
          try {
            final fetched = await Anilist.query?.getMedia(media.id, isAnime: isAnime);
            if (fetched?.idMAL != null && fetched!.idMAL! > 0) {
              resolvedId = fetched.idMAL;
              media.idMAL = resolvedId;
              _saveIdMapping(anilistId: media.id, malId: resolvedId!, isAnime: isAnime);
            }
          } catch (_) {}
        } else {
          _saveIdMapping(anilistId: media.id, malId: resolvedId, isAnime: isAnime);
        }
        malId = resolvedId;
      }

      if (malId == null || malId <= 0) {
        debugPrint(
          "TrackSyncManager: No MAL ID on AniList media ${media.name} (ignored silently)",
        );
        return (success: false, updatedMedia: null);
      }

      final malMedia = _cloneMediaForProgressSync(
        media,
        id: malId,
        idMAL: malId,
        idAnilist: media.idAnilist ?? (!media.mal ? media.id : null),
        mal: true,
        isAnime: isAnime,
        oldProgress: oldProgress,
        oldStatus: oldStatus,
        oldRepeat: oldRepeat,
      );
      final ok = await Mal.mutations!.setProgress(
        malMedia,
        episodeOrChapterNumber,
        triggerRefresh: false,
      );
      return (success: ok, updatedMedia: ok ? malMedia : null);
    } catch (e) {
      debugPrint("TrackSyncManager: MAL sync ignored silently on error: $e");
      return (success: false, updatedMedia: null);
    }
  }

  Future<void> syncEditList({
    required Media media,
    bool fromMal = false,
    List<String>? customList,
  }) async {
    if (media.simkl) return;
    _ensureIdMapsLoaded();
    final isAnime = _isMediaAnime(media);
    if (media.idMAL != null && media.idAnilist != null) {
      _saveIdMapping(anilistId: media.idAnilist!, malId: media.idMAL!, isAnime: isAnime);
    } else if (!media.mal && media.idMAL != null) {
      _saveIdMapping(anilistId: media.id, malId: media.idMAL!, isAnime: isAnime);
    } else if (media.mal && media.idAnilist != null) {
      _saveIdMapping(anilistId: media.idAnilist!, malId: media.id, isAnime: isAnime);
    }

    final bool anilistLoggedIn =
        Anilist.token.value.isNotEmpty && Anilist.userid != null;
    final bool malLoggedIn = Mal.token.value.isNotEmpty;

    recordUserMedia(media);

    if (media.userProgress != null) {
      _recentProgressMap[_typedKey(media.id, isAnime)] = media.userProgress!;
      if (media.idMAL != null) {
        _recentProgressMap[_typedKey(media.idMAL!, isAnime)] = media.userProgress!;
      }
      if (media.idAnilist != null) {
        _recentProgressMap[_typedKey(media.idAnilist!, isAnime)] = media.userProgress!;
      }
    }

    // Instantly update live cards in memory and invalidate cache (0ms)
    _updateLiveCardProgress(
      media,
      media.userProgress ?? 0,
      status: media.userStatus,
      score: media.userScore,
    );

    if (fromMal) {
      await Mal.mutations?.editList(media, triggerRefresh: false);

      if (anilistLoggedIn) {
        try {
          final malId = media.idMAL ?? (media.mal ? media.id : null);
          if (malId != null) {
            int? anilistId = media.idAnilist ?? _malToAnilistIdMap[_typedKey(malId, isAnime)];
            Media? anilistMedia;
            if (anilistId != null && anilistId > 0) {
              _saveIdMapping(anilistId: anilistId, malId: malId, isAnime: isAnime);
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
                typeMAL: media.typeMAL,
                status: media.status,
              );
            } else {
              anilistMedia = await Anilist.query?.getMedia(malId, mal: true, isAnime: isAnime);
              if (anilistMedia != null && anilistMedia.id > 0) {
                media.idAnilist = anilistMedia.id;
                _saveIdMapping(anilistId: anilistMedia.id, malId: malId, isAnime: isAnime);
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
              final mutations = Anilist.mutations;
              if (mutations is AnilistMutations) {
                await mutations.editList(
                  anilistMedia,
                  includePrivate: false,
                  triggerRefresh: false,
                );
              } else {
                await mutations?.editList(
                  anilistMedia,
                  triggerRefresh: false,
                );
              }
            }
          }
        } catch (e) {
          debugPrint("TrackSyncManager: Sync edit to AniList error: $e");
        }
      }
    } else {
      await Anilist.mutations?.editList(
        media,
        customList: customList,
        triggerRefresh: false,
      );

      if (malLoggedIn) {
        try {
          var malId = media.idMAL ?? _anilistToMalIdMap[_typedKey(media.id, isAnime)];
          if (malId == null || malId <= 0) {
            final fetched = await Anilist.query?.getMedia(media.id, isAnime: isAnime);
            if (fetched?.idMAL != null) {
              malId = fetched!.idMAL;
            }
          }
          if (malId != null && malId > 0) {
            _saveIdMapping(anilistId: media.id, malId: malId, isAnime: isAnime);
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
              typeMAL: media.typeMAL,
              status: media.status,
            )
              ..userStatus = _mapAnilistStatusToMal(media.userStatus, isAnime)
              ..userProgress = media.userProgress
              ..userScore = media.userScore
              ..notes = media.notes
              ..userStartedAt = media.userStartedAt
              ..userCompletedAt = media.userCompletedAt
              ..userRepeat = media.userRepeat;
            await Mal.mutations?.editList(malMedia, triggerRefresh: false);
          }
        } catch (e) {
          debugPrint("TrackSyncManager: Sync edit to MAL error: $e");
        }
      }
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
    if (media.simkl) return;
    _ensureIdMapsLoaded();
    final isAnime = _isMediaAnime(media);
    final bool anilistLoggedIn =
        Anilist.token.value.isNotEmpty && Anilist.userid != null;
    final bool malLoggedIn = Mal.token.value.isNotEmpty;

    // Instantly remove live card from memory and invalidate cache (0ms)
    _removeLiveCard(media);

    if (fromMal) {
      await Mal.mutations?.deleteFromList(media, triggerRefresh: false);
      if (anilistLoggedIn) {
        try {
          final malId = media.idMAL ?? (media.mal ? media.id : null);
          if (malId != null) {
            int? anilistId = media.idAnilist ?? _malToAnilistIdMap[_typedKey(malId, isAnime)];
            Media? fetchedAnilistMedia;
            if (anilistId == null || anilistId <= 0) {
              fetchedAnilistMedia = await Anilist.query?.getMedia(malId, mal: true, isAnime: isAnime);
              anilistId = fetchedAnilistMedia?.id;
              if (anilistId != null && anilistId > 0) {
                _saveIdMapping(anilistId: anilistId, malId: malId, isAnime: isAnime);
              }
            }
            if (anilistId != null && anilistId > 0) {
              await Anilist.mutations?.deleteFromList(
                Media(
                  id: anilistId,
                  idMAL: malId,
                  idAnilist: anilistId,
                  mal: false,
                  anime: isAnime ? (media.anime ?? Anime()) : null,
                  manga: !isAnime ? (media.manga ?? Manga()) : null,
                  format: media.format,
                  typeMAL: media.typeMAL,
                  userListId: fetchedAnilistMedia?.userListId ?? media.userListId,
                  nameRomaji: media.nameRomaji,
                  userPreferredName: media.userPreferredName,
                ),
                triggerRefresh: false,
              );
            }
          }
        } catch (e) {
          debugPrint("TrackSyncManager: Sync delete to AniList error: $e");
        }
      }
    } else {
      await Anilist.mutations?.deleteFromList(media, triggerRefresh: false);
      if (malLoggedIn) {
        try {
          var malId = media.idMAL ?? _anilistToMalIdMap[_typedKey(media.id, isAnime)];
          if (malId == null || malId <= 0) {
            final fetched = await Anilist.query?.getMedia(media.id, isAnime: isAnime);
            malId = fetched?.idMAL;
            if (malId != null && malId > 0) {
              _saveIdMapping(anilistId: media.id, malId: malId, isAnime: isAnime);
            }
          }
          if (malId != null && malId > 0) {
            await Mal.mutations?.deleteFromList(
              Media(
                id: malId,
                idMAL: malId,
                mal: true,
                anime: isAnime ? (media.anime ?? Anime()) : null,
                manga: !isAnime ? (media.manga ?? Manga()) : null,
                format: media.format,
                typeMAL: media.typeMAL,
                nameRomaji: media.nameRomaji,
                userPreferredName: media.userPreferredName,
              ),
              triggerRefresh: false,
            );
          }
        } catch (e) {
          debugPrint("TrackSyncManager: Sync delete to MAL error: $e");
        }
      }
    }

    _userMediaCache.remove(_typedKey(media.id, isAnime));
    _recentProgressMap.remove(_typedKey(media.id, isAnime));
    if (media.idMAL != null) {
      _userMediaCache.remove(_typedKey(media.idMAL!, isAnime));
      _recentProgressMap.remove(_typedKey(media.idMAL!, isAnime));
    }
    if (media.idAnilist != null) {
      _userMediaCache.remove(_typedKey(media.idAnilist!, isAnime));
      _recentProgressMap.remove(_typedKey(media.idAnilist!, isAnime));
    }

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
