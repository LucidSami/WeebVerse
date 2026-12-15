import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import '../Api/Anilist/Anilist.dart';
import '../Api/MyAnimeList/Mal.dart';
import '../DataClass/Media.dart';
import '../Preferences/PrefManager.dart';

class MalScoreService {
  static final MalScoreService _instance = MalScoreService._internal();
  factory MalScoreService() => _instance;
  MalScoreService._internal();

  static const double scoreNotFound = -1.0;
  static const Duration positiveScoreTtl = Duration(hours: 24);
  static const Duration negativeScoreTtl = Duration(hours: 6);
  static const Duration notFoundTtl = Duration(hours: 24);
  static const Duration failureBackoffDuration = Duration(seconds: 60);

  // Shared pooled HTTP client with Keep-Alive connection reuse for AniList batching
  static final http.Client _client = http.Client();

  // MAL Score Cache & State (keyed by 'anime:<id>' / 'manga:<id>')
  final Map<String, double> _scoreCache = {};
  final Map<String, Completer<double?>> _pendingMalCompleters = {};
  final Map<String, ValueNotifier<double?>> _scoreNotifiers = {};
  final Map<String, DateTime> _malFailureBackoff = {};

  // Bounded background queue processed sequentially by 1 worker
  static const int _maxPendingBackground = 10;
  final List<({String key, int malId, bool isAnime, Completer<double?> completer})>
      _backgroundMalQueue = [];
  bool _isProcessingMalBackground = false;

  // AniList Score Cache & State (keyed by 'anime:<id>' / 'manga:<id>')
  final Map<String, double> _anilistScoreCache = {};
  final Map<String, Completer<double?>> _pendingAnilistCompleters = {};
  final Map<String, ValueNotifier<double?>> _anilistScoreNotifiers = {};
  final Map<String, DateTime> _anilistFailureBackoff = {};
  final Set<int> _anilistAnimeBatchSet = {};
  final Set<int> _anilistMangaBatchSet = {};
  final Map<String, int> _anilistRetryCounts = {};
  Timer? _anilistBatchTimer;
  bool _isFlushingAnilistBatch = false;
  bool _hasPrimaryAnilistPending = false;

  static const int _maxInMemoryEntries = 1500;

  void _putBounded<V>(Map<String, V> map, String key, V value) {
    map.remove(key);
    map[key] = value;
    while (map.length > _maxInMemoryEntries) {
      map.remove(map.keys.first);
    }
  }

  static String _typeName(bool isAnime) => isAnime ? 'anime' : 'manga';
  static String _typedKey(int malId, bool isAnime) => '${_typeName(isAnime)}:$malId';

  static bool _isInBackoff(Map<String, DateTime> backoffMap, String key) {
    final until = backoffMap[key];
    if (until == null) return false;
    if (until.isAfter(DateTime.now())) return true;
    backoffMap.remove(key);
    return false;
  }

  static double? _readFreshDiskScore(String diskKey) {
    final score = loadCustomData<double>(diskKey);
    if (score == null) return null;
    final ts = loadCustomData<int>('${diskKey}_ts');
    if (ts == null) {
      if (score <= 0) {
        // Legacy un-timestamped negative sentinel: expire immediately so scores can recover
        return null;
      }
      // Migrate legacy positive score with current timestamp
      saveCustomData('${diskKey}_ts', DateTime.now().millisecondsSinceEpoch);
      saveCustomData('${diskKey}_ttl', positiveScoreTtl.inMilliseconds);
      return score;
    }
    final ttlMs = loadCustomData<int>('${diskKey}_ttl') ??
        (score > 0 ? positiveScoreTtl.inMilliseconds : negativeScoreTtl.inMilliseconds);
    if (DateTime.now().millisecondsSinceEpoch - ts > ttlMs) {
      return null;
    }
    return score;
  }

  static void _writeDiskScore(String diskKey, double score, {Duration? ttl}) {
    final effectiveTtl = ttl ?? (score > 0 ? positiveScoreTtl : negativeScoreTtl);
    saveCustomData(diskKey, score);
    saveCustomData('${diskKey}_ts', DateTime.now().millisecondsSinceEpoch);
    saveCustomData('${diskKey}_ttl', effectiveTtl.inMilliseconds);
  }

  ValueNotifier<double?> getScoreNotifier(
    int malId, {
    bool isAnime = true,
    double? initialScore,
  }) {
    final key = _typedKey(malId, isAnime);
    final diskKey = 'mal_score_${_typeName(isAnime)}_$malId';
    if (!_scoreNotifiers.containsKey(key)) {
      final diskScore = _scoreCache[key] ?? _readFreshDiskScore(diskKey);
      if (diskScore != null) _putBounded(_scoreCache, key, diskScore);
      _putBounded(_scoreNotifiers, key, ValueNotifier<double?>(initialScore ?? diskScore));
    }
    if (initialScore != null && initialScore > 0 && (_scoreCache[key] == null || _scoreCache[key]! <= 0)) {
      _putBounded(_scoreCache, key, initialScore);
      _writeDiskScore(diskKey, initialScore, ttl: positiveScoreTtl);
      _scoreNotifiers[key]!.value = initialScore;
    }
    return _scoreNotifiers[key]!;
  }

  ValueNotifier<double?> getAnilistScoreNotifier(
    int malId, {
    bool isAnime = true,
    double? initialScore,
  }) {
    final key = _typedKey(malId, isAnime);
    final diskKey = 'anilist_score_${_typeName(isAnime)}_$malId';
    if (!_anilistScoreNotifiers.containsKey(key)) {
      final diskScore = _anilistScoreCache[key] ?? _readFreshDiskScore(diskKey);
      if (diskScore != null) _putBounded(_anilistScoreCache, key, diskScore);
      _putBounded(_anilistScoreNotifiers, key, ValueNotifier<double?>(initialScore ?? diskScore));
    }
    if (initialScore != null && initialScore > 0 && (_anilistScoreCache[key] == null || _anilistScoreCache[key]! <= 0)) {
      _putBounded(_anilistScoreCache, key, initialScore);
      _writeDiskScore(diskKey, initialScore, ttl: positiveScoreTtl);
      _anilistScoreNotifiers[key]!.value = initialScore;
    }
    return _anilistScoreNotifiers[key]!;
  }

  /// Prepopulates scores from local persistent disk cache only.
  /// Never makes network requests.
  void prefetch(List<Media>? list) {
    if (list == null || list.isEmpty) return;
    for (final media in list) {
      final malId = media.idMAL ?? (media.mal ? media.id : null);
      if (malId != null && malId > 0) {
        final fmt = media.format?.toLowerCase();
        final typeMal = media.typeMAL?.toLowerCase();
        final isAnime = media.anime != null ||
            (media.manga == null &&
                fmt != 'manga' &&
                fmt != 'novel' &&
                fmt != 'one_shot' &&
                typeMal != 'manga' &&
                typeMal != 'novel' &&
                typeMal != 'manhwa' &&
                typeMal != 'manhua');
        final key = _typedKey(malId, isAnime);
        if (media.mal) {
          if (!_anilistScoreCache.containsKey(key)) {
            final disk = _readFreshDiskScore('anilist_score_${_typeName(isAnime)}_$malId');
            if (disk != null) {
              _putBounded(_anilistScoreCache, key, disk);
              _anilistScoreNotifiers[key]?.value = disk;
            }
          }
        } else {
          if (media.malScore == null && !_scoreCache.containsKey(key)) {
            final disk = _readFreshDiskScore('mal_score_${_typeName(isAnime)}_$malId');
            if (disk != null) {
              _putBounded(_scoreCache, key, disk);
              _scoreNotifiers[key]?.value = disk;
            }
          }
        }
      }
    }
  }

  /// Fetches MAL score for a given MAL ID through Mal.instance.executeQueryWithStatus and RateLimiter.
  /// Primary requests (e.g. current Info screen) run immediately with MalPriority.high.
  /// Background requests (e.g. carousel cards) enter a bounded sequential worker queue (max 10).
  Future<double?> fetchMalScore(int malId, {bool isAnime = true, bool isPrimary = false}) async {
    final key = _typedKey(malId, isAnime);
    final diskKey = 'mal_score_${_typeName(isAnime)}_$malId';

    // 1. Check in-memory cache
    if (_scoreCache.containsKey(key)) {
      final val = _scoreCache[key]!;
      return (val > 0) ? val : null;
    }

    // 2. Check persistent disk cache (respecting TTL)
    final diskScore = _readFreshDiskScore(diskKey);
    if (diskScore != null) {
      _putBounded(_scoreCache, key, diskScore);
      _scoreNotifiers[key]?.value = diskScore;
      return (diskScore > 0) ? diskScore : null;
    }

    // 3. De-duplicate inflight/queued request (promote queued background item if now primary)
    if (_pendingMalCompleters.containsKey(key)) {
      final existing = _pendingMalCompleters[key]!;
      if (isPrimary) {
        final idx = _backgroundMalQueue.indexWhere((e) => e.key == key);
        if (idx >= 0) {
          _backgroundMalQueue.removeAt(idx);
          _executeMalScore(key, malId, isAnime, true, existing);
        }
      }
      return existing.future;
    }

    // 4. Respect failure backoff & global cooldown for background card fetches
    if (!isPrimary &&
        (_isInBackoff(_malFailureBackoff, key) || Mal.rateLimiter.isInCooldown)) {
      return null;
    }

    final completer = Completer<double?>();
    _pendingMalCompleters[key] = completer;

    if (isPrimary) {
      _executeMalScore(key, malId, isAnime, true, completer);
      return completer.future;
    }

    // 5. Cap queued background items BEFORE hitting the network
    while (_backgroundMalQueue.length >= _maxPendingBackground) {
      final oldest = _backgroundMalQueue.removeAt(0);
      _pendingMalCompleters.remove(oldest.key);
      if (!oldest.completer.isCompleted) {
        oldest.completer.complete(null);
      }
    }
    _backgroundMalQueue.add((
      key: key,
      malId: malId,
      isAnime: isAnime,
      completer: completer,
    ));
    _processMalBackgroundQueue();

    return completer.future;
  }

  void _processMalBackgroundQueue() async {
    if (_isProcessingMalBackground) return;
    _isProcessingMalBackground = true;
    try {
      while (_backgroundMalQueue.isNotEmpty) {
        final item = _backgroundMalQueue.removeAt(0);
        if (item.completer.isCompleted) continue;
        await _executeMalScore(
          item.key,
          item.malId,
          item.isAnime,
          false,
          item.completer,
        );
      }
    } finally {
      _isProcessingMalBackground = false;
    }
  }

  Future<void> _executeMalScore(
    String key,
    int malId,
    bool isAnime,
    bool isPrimary,
    Completer<double?> completer,
  ) async {
    try {
      final type = _typeName(isAnime);
      final diskKey = 'mal_score_${type}_$malId';
      final url = 'https://api.myanimelist.net/v2/$type/$malId?fields=mean';
      final priority = isPrimary ? MalPriority.high : MalPriority.normal;

      final res = await Mal.executeQueryWithStatus<Map<String, dynamic>>(
        url,
        priority: priority,
      );

      if (res.statusCode == 200 && res.data != null) {
        _malFailureBackoff.remove(key);
        if (res.data!['mean'] != null) {
          final score = (res.data!['mean'] as num).toDouble();
          _putBounded(_scoreCache, key, score);
          _writeDiskScore(diskKey, score, ttl: positiveScoreTtl);
          _scoreNotifiers[key]?.value = score;
          if (!completer.isCompleted) completer.complete(score);
        } else {
          // Entry exists without a score yet: cache for 6h so newly airing shows auto-refresh
          _putBounded(_scoreCache, key, scoreNotFound);
          _writeDiskScore(diskKey, scoreNotFound, ttl: negativeScoreTtl);
          _scoreNotifiers[key]?.value = scoreNotFound;
          if (!completer.isCompleted) completer.complete(null);
        }
      } else if (res.statusCode == 404) {
        _malFailureBackoff.remove(key);
        _putBounded(_scoreCache, key, scoreNotFound);
        _writeDiskScore(diskKey, scoreNotFound, ttl: notFoundTtl);
        _scoreNotifiers[key]?.value = scoreNotFound;
        if (!completer.isCompleted) completer.complete(null);
      } else {
        // Transient network / 429 / 5xx failure: short backoff to stop widget-rebuild storms
        _malFailureBackoff[key] = DateTime.now().add(failureBackoffDuration);
        if (!completer.isCompleted) completer.complete(null);
      }
    } catch (_) {
      _malFailureBackoff[key] = DateTime.now().add(failureBackoffDuration);
      if (!completer.isCompleted) completer.complete(null);
    } finally {
      _pendingMalCompleters.remove(key);
    }
  }

  /// Fetches AniList score for a given MAL ID using high-speed GraphQL batching.
  /// Separates anime and manga batches and collects up to 50 IDs per request.
  Future<double?> fetchAnilistScore(
    int malId, {
    bool isAnime = true,
    bool isPrimary = false,
  }) async {
    final key = _typedKey(malId, isAnime);
    final diskKey = 'anilist_score_${_typeName(isAnime)}_$malId';

    // 1. Check in-memory cache
    if (_anilistScoreCache.containsKey(key)) {
      final val = _anilistScoreCache[key]!;
      return (val > 0) ? val : null;
    }

    // 2. Check persistent disk cache (respecting TTL)
    final diskScore = _readFreshDiskScore(diskKey);
    if (diskScore != null) {
      _putBounded(_anilistScoreCache, key, diskScore);
      _anilistScoreNotifiers[key]?.value = diskScore;
      return (diskScore > 0) ? diskScore : null;
    }

    // 3. De-duplicate inflight request
    if (_pendingAnilistCompleters.containsKey(key)) {
      if (isPrimary) {
        _hasPrimaryAnilistPending = true;
        _scheduleAnilistBatch();
      }
      return _pendingAnilistCompleters[key]!.future;
    }

    // 4. Respect failure backoff & cooldown for background fetches
    if (!isPrimary &&
        (_isInBackoff(_anilistFailureBackoff, key) || Anilist.rateLimiter.isInCooldown)) {
      return null;
    }

    final completer = Completer<double?>();
    _pendingAnilistCompleters[key] = completer;

    if (isPrimary) {
      _hasPrimaryAnilistPending = true;
    }
    if (isAnime) {
      _anilistAnimeBatchSet.add(malId);
    } else {
      _anilistMangaBatchSet.add(malId);
    }
    _scheduleAnilistBatch();

    return completer.future;
  }

  void _scheduleAnilistBatch() {
    if (_anilistAnimeBatchSet.length >= 50 || _anilistMangaBatchSet.length >= 50) {
      _anilistBatchTimer?.cancel();
      _flushAnilistBatch();
    } else if (_anilistAnimeBatchSet.isNotEmpty || _anilistMangaBatchSet.isNotEmpty) {
      final debounce = _hasPrimaryAnilistPending
          ? const Duration(milliseconds: 50)
          : const Duration(milliseconds: 250);
      if (_hasPrimaryAnilistPending && (_anilistBatchTimer?.isActive ?? false)) {
        _anilistBatchTimer?.cancel();
        _anilistBatchTimer = Timer(debounce, () {
          _flushAnilistBatch();
        });
      } else if (_anilistBatchTimer == null || !_anilistBatchTimer!.isActive) {
        _anilistBatchTimer = Timer(debounce, () {
          _flushAnilistBatch();
        });
      }
    }
  }

  Future<void> _flushAnilistBatch() async {
    if (_isFlushingAnilistBatch) return;
    if (_anilistAnimeBatchSet.isEmpty && _anilistMangaBatchSet.isEmpty) return;
    _isFlushingAnilistBatch = true;

    final bool isAnime = _anilistAnimeBatchSet.isNotEmpty;
    final activeSet = isAnime ? _anilistAnimeBatchSet : _anilistMangaBatchSet;
    final batch = activeSet.take(50).toList();
    for (final id in batch) {
      activeSet.remove(id);
    }

    final mediaType = isAnime ? 'ANIME' : 'MANGA';
    final bool hasPrimary = _hasPrimaryAnilistPending;
    _hasPrimaryAnilistPending = false;

    try {
      // Coordinate with AniList rate limiter (normal for primary info page, low for background cards)
      await Anilist.rateLimiter.waitForSlot(
        priority: hasPrimary ? AnilistPriority.normal : AnilistPriority.low,
      );

      const query = '''
        query (\$ids: [Int], \$type: MediaType) {
          Page(page: 1, perPage: 50) {
            media(idMal_in: \$ids, type: \$type) {
              idMal
              meanScore
              averageScore
            }
          }
        }
      ''';
      final url = Uri.parse('https://graphql.anilist.co/');
      final headers = {
        'Content-Type': 'application/json; charset=UTF-8',
        'Accept': 'application/json',
        if (Anilist.token.value.isNotEmpty)
          'Authorization': 'Bearer ${Anilist.token.value}',
      };
      final body = jsonEncode({
        'query': query,
        'variables': {'ids': batch, 'type': mediaType},
      });

      final res = await _client.post(url, headers: headers, body: body).timeout(const Duration(seconds: 8));

      // Update AniList rate limiter spacing & ceiling from response headers
      final remainingHeader = res.headers['x-ratelimit-remaining'] ?? res.headers['X-RateLimit-Remaining'];
      final limitHeader = res.headers['x-ratelimit-limit'] ?? res.headers['X-RateLimit-Limit'];
      final remaining = int.tryParse(remainingHeader ?? '');
      final limit = int.tryParse(limitHeader ?? '');
      if (remaining != null || limit != null) {
        Anilist.rateLimiter.updateRemaining(remaining ?? 30, limit: limit);
      }
      if (remaining != null && remaining <= 1 && res.statusCode != 429) {
        final resetHeader = res.headers['x-ratelimit-reset'] ?? res.headers['X-RateLimit-Reset'];
        final resetTimestamp = int.tryParse(resetHeader ?? '');
        final currentEpochSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        if (resetTimestamp != null && resetTimestamp > currentEpochSec) {
          Anilist.rateLimiter.setCooldown(
            DateTime.fromMillisecondsSinceEpoch(resetTimestamp * 1000),
          );
        }
      }

      final foundIds = <int>{};
      if (res.statusCode == 200) {
        final data = jsonDecode(res.body);
        final mediaList = data?['data']?['Page']?['media'] as List<dynamic>?;
        if (mediaList != null) {
          for (final item in mediaList) {
            final idMal = item['idMal'] as int?;
            if (idMal != null) {
              foundIds.add(idMal);
              final key = _typedKey(idMal, isAnime);
              final diskKey = 'anilist_score_${_typeName(isAnime)}_$idMal';
              _anilistRetryCounts.remove(key);
              _anilistFailureBackoff.remove(key);
              final raw = (item['meanScore'] ?? item['averageScore']) as num?;
              final score = (raw != null && raw > 0) ? (raw.toDouble() / 10.0) : scoreNotFound;
              _putBounded(_anilistScoreCache, key, score);
              _writeDiskScore(
                diskKey,
                score,
                ttl: score > 0 ? positiveScoreTtl : negativeScoreTtl,
              );
              _anilistScoreNotifiers[key]?.value = score;
              final completer = _pendingAnilistCompleters.remove(key);
              if (completer != null && !completer.isCompleted) {
                completer.complete((score > 0) ? score : null);
              }
            }
          }
        }
      } else if (res.statusCode == 429) {
        final retryHeader = res.headers['retry-after'] ?? res.headers['Retry-After'];
        final resetHeader = res.headers['x-ratelimit-reset'] ?? res.headers['X-RateLimit-Reset'];
        final retrySec = int.tryParse(retryHeader ?? '') ?? 60;
        final currentEpoch = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        final resetTimestamp = int.tryParse(resetHeader ?? '');
        final waitSec = (resetTimestamp != null && resetTimestamp > currentEpoch)
            ? (resetTimestamp - currentEpoch).clamp(5, 65)
            : retrySec.clamp(5, 65);

        debugPrint("AniList batch 429 hit, setting rate limiter cooldown for ${waitSec}s...");
        Anilist.rateLimiter.setCooldown(DateTime.now().add(Duration(seconds: waitSec)));

        for (final id in batch) {
          final key = _typedKey(id, isAnime);
          final retries = (_anilistRetryCounts[key] ?? 0) + 1;
          if (retries <= 2) {
            _anilistRetryCounts[key] = retries;
            activeSet.add(id);
          } else {
            _anilistRetryCounts.remove(key);
            _anilistFailureBackoff[key] = DateTime.now().add(failureBackoffDuration);
            final completer = _pendingAnilistCompleters.remove(key);
            if (completer != null && !completer.isCompleted) {
              completer.complete(null);
            }
          }
        }
        return;
      }

      // Any ID not in a 200 GraphQL response has no score on AniList; apply failure backoff on 5xx
      final backoffUntil = DateTime.now().add(failureBackoffDuration);
      for (final id in batch) {
        if (!foundIds.contains(id)) {
          final key = _typedKey(id, isAnime);
          final diskKey = 'anilist_score_${_typeName(isAnime)}_$id';
          _anilistRetryCounts.remove(key);
          if (res.statusCode == 200) {
            _anilistFailureBackoff.remove(key);
            _putBounded(_anilistScoreCache, key, scoreNotFound);
            _writeDiskScore(diskKey, scoreNotFound, ttl: negativeScoreTtl);
            _anilistScoreNotifiers[key]?.value = scoreNotFound;
          } else {
            _anilistFailureBackoff[key] = backoffUntil;
          }
          final completer = _pendingAnilistCompleters.remove(key);
          if (completer != null && !completer.isCompleted) {
            completer.complete(null);
          }
        }
      }
    } catch (e) {
      debugPrint("AniList batch query exception: $e");
      final backoffUntil = DateTime.now().add(failureBackoffDuration);
      for (final id in batch) {
        final key = _typedKey(id, isAnime);
        _anilistRetryCounts.remove(key);
        _anilistFailureBackoff[key] = backoffUntil;
        final completer = _pendingAnilistCompleters.remove(key);
        if (completer != null && !completer.isCompleted) {
          completer.complete(null);
        }
      }
    } finally {
      _isFlushingAnilistBatch = false;
      if (_anilistAnimeBatchSet.isNotEmpty || _anilistMangaBatchSet.isNotEmpty) {
        Future.delayed(const Duration(milliseconds: 250), () => _scheduleAnilistBatch());
      }
    }
  }

  void clearCache() {
    _scoreCache.clear();
    _scoreNotifiers.clear();
    _malFailureBackoff.clear();
    _anilistScoreCache.clear();
    _anilistScoreNotifiers.clear();
    _anilistFailureBackoff.clear();
    _hasPrimaryAnilistPending = false;
    for (final item in _backgroundMalQueue) {
      if (!item.completer.isCompleted) item.completer.complete(null);
    }
    _backgroundMalQueue.clear();
    _pendingMalCompleters.clear();
    _anilistAnimeBatchSet.clear();
    _anilistMangaBatchSet.clear();
    _anilistRetryCounts.clear();
    _pendingAnilistCompleters.clear();
  }
}
