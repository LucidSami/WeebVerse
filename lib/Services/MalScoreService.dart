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

  // Shared pooled HTTP client with Keep-Alive connection reuse for AniList batching
  static final http.Client _client = http.Client();

  // MAL Score Cache & State (keyed by 'anime:<id>' / 'manga:<id>')
  final Map<String, double> _scoreCache = {};
  final Map<String, Completer<double?>> _pendingMalCompleters = {};
  final Map<String, ValueNotifier<double?>> _scoreNotifiers = {};

  // Bounded background queue processed sequentially by 1 worker
  static const int _maxPendingBackground = 10;
  final List<({String key, int malId, bool isAnime, Completer<double?> completer})>
      _backgroundMalQueue = [];
  bool _isProcessingMalBackground = false;

  // AniList Score Cache & State (keyed by 'anime:<id>' / 'manga:<id>')
  final Map<String, double> _anilistScoreCache = {};
  final Map<String, Completer<double?>> _pendingAnilistCompleters = {};
  final Map<String, ValueNotifier<double?>> _anilistScoreNotifiers = {};
  final Set<int> _anilistAnimeBatchSet = {};
  final Set<int> _anilistMangaBatchSet = {};
  final Map<String, int> _anilistRetryCounts = {};
  Timer? _anilistBatchTimer;
  bool _isFlushingAnilistBatch = false;

  static String _typeName(bool isAnime) => isAnime ? 'anime' : 'manga';
  static String _typedKey(int malId, bool isAnime) => '${_typeName(isAnime)}:$malId';

  ValueNotifier<double?> getScoreNotifier(
    int malId, {
    bool isAnime = true,
    double? initialScore,
  }) {
    final key = _typedKey(malId, isAnime);
    final diskKey = 'mal_score_${_typeName(isAnime)}_$malId';
    if (!_scoreNotifiers.containsKey(key)) {
      final diskScore = _scoreCache[key] ?? loadCustomData<double>(diskKey);
      if (diskScore != null) _scoreCache[key] = diskScore;
      _scoreNotifiers[key] = ValueNotifier<double?>(initialScore ?? diskScore);
    }
    if (initialScore != null && initialScore > 0 && (_scoreCache[key] == null || _scoreCache[key]! <= 0)) {
      _scoreCache[key] = initialScore;
      saveCustomData(diskKey, initialScore);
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
      final diskScore = _anilistScoreCache[key] ?? loadCustomData<double>(diskKey);
      if (diskScore != null) _anilistScoreCache[key] = diskScore;
      _anilistScoreNotifiers[key] = ValueNotifier<double?>(initialScore ?? diskScore);
    }
    if (initialScore != null && initialScore > 0 && (_anilistScoreCache[key] == null || _anilistScoreCache[key]! <= 0)) {
      _anilistScoreCache[key] = initialScore;
      saveCustomData(diskKey, initialScore);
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
        final isAnime = media.anime != null ||
            (media.manga == null &&
                media.format?.toLowerCase() != 'manga' &&
                media.format?.toLowerCase() != 'novel' &&
                media.format?.toLowerCase() != 'one_shot');
        final key = _typedKey(malId, isAnime);
        if (media.mal) {
          if (!_anilistScoreCache.containsKey(key)) {
            final disk = loadCustomData<double>('anilist_score_${_typeName(isAnime)}_$malId');
            if (disk != null) {
              _anilistScoreCache[key] = disk;
              _anilistScoreNotifiers[key]?.value = disk;
            }
          }
        } else {
          if (media.malScore == null && !_scoreCache.containsKey(key)) {
            final disk = loadCustomData<double>('mal_score_${_typeName(isAnime)}_$malId');
            if (disk != null) {
              _scoreCache[key] = disk;
              _scoreNotifiers[key]?.value = disk;
            }
          }
        }
      }
    }
  }

  /// Fetches MAL score for a given MAL ID through Mal.instance.executeQuery and RateLimiter.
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

    // 2. Check persistent disk cache
    final diskScore = loadCustomData<double>(diskKey);
    if (diskScore != null) {
      _scoreCache[key] = diskScore;
      _scoreNotifiers[key]?.value = diskScore;
      return (diskScore > 0) ? diskScore : null;
    }

    // 3. De-duplicate inflight/queued request
    if (_pendingMalCompleters.containsKey(key)) {
      return _pendingMalCompleters[key]!.future;
    }

    final completer = Completer<double?>();
    _pendingMalCompleters[key] = completer;

    if (isPrimary) {
      _executeMalScore(key, malId, isAnime, true, completer);
      return completer.future;
    }

    // 4. Cap queued background items BEFORE hitting the network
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

      final res = await Mal.executeQuery<Map<String, dynamic>>(
        url,
        priority: priority,
      );

      if (res != null) {
        if (res['mean'] != null) {
          final score = (res['mean'] as num).toDouble();
          _scoreCache[key] = score;
          saveCustomData(diskKey, score);
          _scoreNotifiers[key]?.value = score;
          if (!completer.isCompleted) completer.complete(score);
        } else {
          // Persistent negative caching only when MAL confirms entry exists without a score
          _scoreCache[key] = scoreNotFound;
          saveCustomData(diskKey, scoreNotFound);
          _scoreNotifiers[key]?.value = scoreNotFound;
          if (!completer.isCompleted) completer.complete(null);
        }
      } else {
        // Transient network / 429 failure: do not permanently cache scoreNotFound
        if (!completer.isCompleted) completer.complete(null);
      }
    } catch (_) {
      if (!completer.isCompleted) completer.complete(null);
    } finally {
      _pendingMalCompleters.remove(key);
    }
  }

  /// Fetches AniList score for a given MAL ID using high-speed GraphQL batching.
  /// Separates anime and manga batches and collects up to 50 IDs per request.
  Future<double?> fetchAnilistScore(int malId, {bool isAnime = true}) async {
    final key = _typedKey(malId, isAnime);
    final diskKey = 'anilist_score_${_typeName(isAnime)}_$malId';

    // 1. Check in-memory cache
    if (_anilistScoreCache.containsKey(key)) {
      final val = _anilistScoreCache[key]!;
      return (val > 0) ? val : null;
    }

    // 2. Check persistent disk cache
    final diskScore = loadCustomData<double>(diskKey);
    if (diskScore != null) {
      _anilistScoreCache[key] = diskScore;
      _anilistScoreNotifiers[key]?.value = diskScore;
      return (diskScore > 0) ? diskScore : null;
    }

    // 3. De-duplicate inflight request
    if (_pendingAnilistCompleters.containsKey(key)) {
      return _pendingAnilistCompleters[key]!.future;
    }

    final completer = Completer<double?>();
    _pendingAnilistCompleters[key] = completer;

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
    } else if ((_anilistAnimeBatchSet.isNotEmpty || _anilistMangaBatchSet.isNotEmpty) &&
        (_anilistBatchTimer == null || !_anilistBatchTimer!.isActive)) {
      _anilistBatchTimer = Timer(const Duration(milliseconds: 250), () {
        _flushAnilistBatch();
      });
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

    try {
      // Coordinate with AniList rate limiter at low priority so user actions win
      await Anilist.rateLimiter.waitForSlot(priority: AnilistPriority.low);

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
              final raw = (item['meanScore'] ?? item['averageScore']) as num?;
              final score = (raw != null && raw > 0) ? (raw.toDouble() / 10.0) : scoreNotFound;
              _anilistScoreCache[key] = score;
              saveCustomData(diskKey, score);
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
            final completer = _pendingAnilistCompleters.remove(key);
            if (completer != null && !completer.isCompleted) {
              completer.complete(null);
            }
          }
        }
        return;
      }

      // Any ID not in a 200 GraphQL response has no score on AniList; do not cache errors on 5xx
      for (final id in batch) {
        if (!foundIds.contains(id)) {
          final key = _typedKey(id, isAnime);
          final diskKey = 'anilist_score_${_typeName(isAnime)}_$id';
          _anilistRetryCounts.remove(key);
          if (res.statusCode == 200) {
            _anilistScoreCache[key] = scoreNotFound;
            saveCustomData(diskKey, scoreNotFound);
            _anilistScoreNotifiers[key]?.value = scoreNotFound;
          }
          final completer = _pendingAnilistCompleters.remove(key);
          if (completer != null && !completer.isCompleted) {
            completer.complete(null);
          }
        }
      }
    } catch (e) {
      debugPrint("AniList batch query exception: $e");
      for (final id in batch) {
        final key = _typedKey(id, isAnime);
        _anilistRetryCounts.remove(key);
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
    _anilistScoreCache.clear();
    _anilistScoreNotifiers.clear();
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
