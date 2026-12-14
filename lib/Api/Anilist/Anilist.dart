import 'dart:async';
import 'dart:convert';

import 'package:weebverse/Services/BaseServiceData.dart';
import 'package:flutter/cupertino.dart';
import 'package:get/get.dart';

import '../../Functions/Function.dart';
import '../../Functions/SeasonUtils.dart';
import '../../NetworkManager/NetworkManager.dart';
import '../../Preferences/PrefManager.dart';
import '../../Widgets/CustomBottomDialog.dart';
import '../TypeFactory.dart';
import 'AnilistMutations.dart';
import 'AnilistQueries.dart';
import 'Login.dart' as anilist_login;

var Anilist = Get.put(AnilistController());

class AnilistController extends BaseServiceData {
  static AnilistController get instance =>
      Get.isRegistered<AnilistController>() ? Get.find<AnilistController>() : Anilist;

  List<String>? genres;
  Map<bool, List<String>>? tags;
  int rateLimitReset = 0;
  String? titleLanguage;
  String? staffNameLanguage;
  bool airingNotifications = false;
  bool restrictMessagesToFollowing = false;
  String? scoreFormat;
  String? rowOrder;
  int? activityMergeTime;
  String? timezone;
  List<String>? animeCustomLists;
  List<String>? mangaCustomLists;

  final List<String> sortBy = [
    "SCORE_DESC",
    "POPULARITY_DESC",
    "TRENDING_DESC",
    "START_DATE_DESC",
    "TITLE_ENGLISH",
    "TITLE_ENGLISH_DESC",
    "SCORE",
  ];
  var source = [
    "ORIGINAL",
    "MANGA",
    "LIGHT NOVEL",
    "VISUAL NOVEL",
    "VIDEO GAME",
    "OTHER",
    "NOVEL",
    "DOUJINSHI",
    "ANIME",
    "WEB NOVEL",
    "LIVE ACTION",
    "GAME",
    "COMIC",
    "MULTIMEDIA PROJECT",
    "PICTURE BOOK",
  ];

  var animeStatus = ["FINISHED", "RELEASING", "NOT YET RELEASED", "CANCELLED"];

  var status = [
    "PLANNING",
    "CURRENT",
    "COMPLETED",
    "REPEATING",
    "PAUSED",
    "DROPPED",
  ];
  var mangaStatus = [
    "FINISHED",
    "RELEASING",
    "NOT YET RELEASED",
    "HIATUS",
    "CANCELLED",
  ];

  var animeFormats = [
    "TV",
    "TV SHORT",
    "MOVIE",
    "SPECIAL",
    "OVA",
    "ONA",
    "MUSIC",
  ];

  var mangaFormats = ["MANGA", "NOVEL", "ONE SHOT"];

  final List<String> authorRoles = ["Original Creator", "Story & Art", "Story"];
  final List<String> seasons = anilistSeasons;
  int get currentYear => DateTime.now().year;
  int get currentMonth => DateTime.now().month;

  AnilistController() {
    query = AnilistQueries(executeQuery);
    mutations = AnilistMutations(executeQuery);
  }

  int get currentSeason => seasonIndexForMonth(currentMonth);

  Map<String, int> getSeason(bool next) =>
      resolveSeasonOffset(DateTime.now(), next ? 1 : -1, seasons: seasons);

  List<Map<String, int>> get currentSeasons =>
      resolveCurrentSeasons(DateTime.now(), seasons: seasons);

  @override
  bool getSavedToken() {
    token.value = loadData(PrefName.anilistToken);

    final cachedUsername = loadData(PrefName.anilistUsername);
    if (cachedUsername.isNotEmpty) {
      username.value = cachedUsername;
    }
    final cachedAvatar = loadData(PrefName.anilistAvatar);
    if (cachedAvatar.isNotEmpty) {
      avatar.value = cachedAvatar;
    }
    final cachedBanner = loadData(PrefName.anilistBanner);
    if (cachedBanner.isNotEmpty) {
      bg.value = cachedBanner;
    }
    final cachedId = loadData(PrefName.anilistUserId);
    if (cachedId > 0) {
      userid = cachedId;
    }
    final cachedEpisodes = loadData(PrefName.anilistEpisodesWatched);
    if (cachedEpisodes >= 0) {
      episodesWatched = cachedEpisodes;
    }
    final cachedChapters = loadData(PrefName.anilistChaptersRead);
    if (cachedChapters >= 0) {
      chapterRead = cachedChapters;
    }
    if (cachedUsername.isNotEmpty && cachedId > 0) {
      isInitialized.value = true;
    }

    query?.getGenresAndTags();
    if (token.isNotEmpty &&
        (!isInitialized.value || episodesWatched == null)) {
      query?.getUserData(force: episodesWatched == null);
    }

    return token.isNotEmpty;
  }

  @override
  Future<void> saveToken(String token) async {
    saveData(PrefName.anilistToken, token);
    this.token.value = token;
    run.value = true;
    isInitialized.value = false;
    query?.getUserData();
    Refresh.refreshService(RefreshId.Anilist);
  }

  @override
  void login(BuildContext context) =>
      showCustomBottomDialog(context, anilist_login.login(context));

  @override
  void removeSavedToken() {
    token.value = '';
    username.value = '';
    adult = false;
    userid = null;
    avatar.value = '';
    bg.value = '';
    episodesWatched = null;
    chapterRead = null;
    unreadNotificationCount = 0;
    removeData(PrefName.anilistToken);
    removeData(PrefName.anilistUsername);
    removeData(PrefName.anilistAvatar);
    removeData(PrefName.anilistUserId);
    removeData(PrefName.anilistEpisodesWatched);
    removeData(PrefName.anilistChaptersRead);
    removeData(PrefName.anilistBanner);
    removeCustomData("banner_ANIME_url");
    removeCustomData("banner_MANGA_url");
    run.value = true;
    isInitialized.value = false;
    Refresh.refreshService(RefreshId.Anilist);
  }

  final AnilistRateLimiter rateLimiter = AnilistRateLimiter();
  final Map<String, Future<dynamic>> _inFlightQueries = {};
  static DateTime _lastToastTime = DateTime.fromMillisecondsSinceEpoch(0);

  static void _showThrottledToast(String message) {
    final now = DateTime.now();
    if (now.difference(_lastToastTime).inSeconds >= 5) {
      _lastToastTime = now;
      snackString(message);
    }
  }

  Future<T?> executeQuery<T>(
    String query, {
    String variables = "",
    bool force = false,
    bool useToken = true,
    bool show = true,
    AnilistPriority priority = AnilistPriority.normal,
  }) async {
    final trimmed = query.trim();
    final isMutation = trimmed.startsWith('mutation');
    final dedupKey = isMutation || force
        ? null
        : '$T|$useToken|$trimmed|$variables';

    if (dedupKey != null && _inFlightQueries.containsKey(dedupKey)) {
      return await (_inFlightQueries[dedupKey] as Future<T?>);
    }

    final future = _executeQueryInternal<T>(
      trimmed,
      variables: variables,
      useToken: useToken,
      show: show,
      priority: isMutation ? AnilistPriority.high : priority,
    );

    if (dedupKey != null) {
      _inFlightQueries[dedupKey] = future;
      try {
        return await future;
      } finally {
        _inFlightQueries.remove(dedupKey);
      }
    }
    return await future;
  }

  Future<T?> _executeQueryInternal<T>(
    String query, {
    required String variables,
    required bool useToken,
    required bool show,
    required AnilistPriority priority,
  }) async {
    for (int attempt = 1; attempt <= 3; attempt++) {
      try {
        await rateLimiter.waitForSlot(priority: priority);

        final headers = {
          'Content-Type': 'application/json; charset=UTF-8',
          'Accept': 'application/json',
          if (token.isNotEmpty && useToken)
            'Authorization': 'Bearer ${token.value}',
        };

        final payload = <String, dynamic>{'query': query};
        if (variables.trim().isNotEmpty) {
          try {
            payload['variables'] = jsonDecode(variables);
          } catch (_) {
            payload['variables'] = variables;
          }
        }

        final response = await Get.find<NetworkManager>()
            .compatibleClient
            .post(
              Uri.parse("https://graphql.anilist.co/"),
              headers: headers,
              body: jsonEncode(payload),
            )
            .timeout(const Duration(seconds: 20));

        // Update dynamic rate limit spacing based on response headers
        final remainingHeader = response.headers['x-ratelimit-remaining'] ?? response.headers['X-RateLimit-Remaining'];
        final limitHeader = response.headers['x-ratelimit-limit'] ?? response.headers['X-RateLimit-Limit'];
        final remaining = int.tryParse(remainingHeader ?? '');
        final limit = int.tryParse(limitHeader ?? '');
        if (remaining != null || limit != null) {
          rateLimiter.updateRemaining(remaining ?? 30, limit: limit);
        }
        if (remaining != null && remaining <= 1 && response.statusCode != 429) {
          final resetHeader = response.headers['x-ratelimit-reset'] ?? response.headers['X-RateLimit-Reset'];
          final resetTimestamp = int.tryParse(resetHeader ?? '');
          final currentEpochSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
          if (resetTimestamp != null && resetTimestamp > currentEpochSec) {
            rateLimiter.setCooldown(
              DateTime.fromMillisecondsSinceEpoch(resetTimestamp * 1000),
            );
          }
        }

        if (response.statusCode == 429) {
          final retryHeader = response.headers['retry-after'] ?? response.headers['Retry-After'];
          final resetHeader = response.headers['x-ratelimit-reset'] ?? response.headers['X-RateLimit-Reset'];
          final retrySec = int.tryParse(retryHeader ?? '') ?? (attempt * 5);
          final resetTimestamp = int.tryParse(resetHeader ?? '');
          final currentEpochSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;

          rateLimitReset = (resetTimestamp != null && resetTimestamp > currentEpochSec)
              ? resetTimestamp
              : (currentEpochSec + retrySec);

          final waitSec = (rateLimitReset - currentEpochSec).clamp(1, 65);
          debugPrint("AniList returned 429. Cooldown $waitSec seconds (attempt $attempt/3).");
          rateLimiter.setCooldown(DateTime.now().add(Duration(seconds: waitSec)));
          if (show) _showThrottledToast("AniList rate limit reached. Waiting ${waitSec}s...");

          if (attempt < 3) {
            continue;
          } else {
            return null;
          }
        }

        if (response.statusCode == 401 || response.statusCode == 403) {
          debugPrint("AniList returned ${response.statusCode}: unauthorized/forbidden.");
          if (show && useToken && token.isNotEmpty) {
            _showThrottledToast("AniList session expired or unauthorized. Please re-login.");
          }
          return null;
        }

        if (response.statusCode >= 500 || !response.body.startsWith("{")) {
          debugPrint("AniList returned ${response.statusCode} (attempt $attempt/3)");
          if (attempt < 3) {
            await Future.delayed(Duration(milliseconds: 500 * attempt));
            continue;
          }
          if (show) {
            _showThrottledToast("AniList seems temporarily unavailable. Please try again.");
          }
          return null;
        }

        final jsonResponse = json.decode(response.body);
        if (jsonResponse == null) return null;

        if (jsonResponse is Map<String, dynamic> && jsonResponse.containsKey('errors')) {
          final errors = jsonResponse['errors'];
          debugPrint("AniList GraphQL Error: $errors");
          final isGraphqlRateLimited = errors is List &&
              errors.any((e) =>
                  e is Map &&
                  (e['status'] == 429 ||
                      e['message']?.toString().contains('Too Many Requests') == true));
          if (isGraphqlRateLimited) {
            final retryHeader = response.headers['retry-after'] ?? response.headers['Retry-After'];
            final resetHeader = response.headers['x-ratelimit-reset'] ?? response.headers['X-RateLimit-Reset'];
            final currentEpochSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
            final resetTimestamp = int.tryParse(resetHeader ?? '');
            final waitSec = (resetTimestamp != null && resetTimestamp > currentEpochSec)
                ? (resetTimestamp - currentEpochSec).clamp(1, 65)
                : (int.tryParse(retryHeader ?? '') ?? (attempt * 10)).clamp(1, 65);
            rateLimiter.setCooldown(DateTime.now().add(Duration(seconds: waitSec)));
            if (attempt < 3) continue;
          }
          return null;
        }

        return TypeFactory.get<T>(jsonResponse);
      } catch (e) {
        if (attempt == 3) {
          if (show) snackString("Error fetching Anilist data: ${e.toString()}");
          debugPrint("Error fetching Anilist data: ${e.toString()}");
          return null;
        }
        await Future.delayed(Duration(milliseconds: 500 * attempt));
      }
    }
    return null;
  }
}

enum AnilistPriority { high, normal, low }

class AnilistRateLimiter {
  static const int maxRequestsPerMinute = 26; // Safe margin under AniList's degraded 30/min limit
  int _effectiveMaxPerMinute = maxRequestsPerMinute;
  int minIntervalMs = 250;
  DateTime _lastRequestTime = DateTime.fromMillisecondsSinceEpoch(0);
  final List<Completer<void>> _highQueue = [];
  final List<Completer<void>> _normalQueue = [];
  final List<Completer<void>> _lowQueue = [];
  final List<DateTime> _requestTimestamps = [];
  bool _isProcessing = false;
  DateTime? _cooldownUntil;

  int get effectiveMaxPerMinute => _effectiveMaxPerMinute;

  bool get isInCooldown =>
      _cooldownUntil != null && _cooldownUntil!.isAfter(DateTime.now());

  Future<void> waitForSlot({
    AnilistPriority priority = AnilistPriority.normal,
  }) async {
    final completer = Completer<void>();
    switch (priority) {
      case AnilistPriority.high:
        _highQueue.add(completer);
        break;
      case AnilistPriority.normal:
        _normalQueue.add(completer);
        break;
      case AnilistPriority.low:
        _lowQueue.add(completer);
        break;
    }
    _processQueue();
    return completer.future;
  }

  void setCooldown(DateTime until) {
    if (_cooldownUntil == null || until.isAfter(_cooldownUntil!)) {
      _cooldownUntil = until;
    }
  }

  void updateRemaining(int remaining, {int? limit}) {
    if (limit != null && limit > 0) {
      _effectiveMaxPerMinute = (limit - 4).clamp(15, 80);
    }
    if (remaining < 3) {
      minIntervalMs = 2500;
    } else if (remaining < 8) {
      minIntervalMs = 1500;
    } else if (remaining < 15) {
      minIntervalMs = 750;
    } else if (remaining < 30) {
      minIntervalMs = 400;
    } else {
      minIntervalMs = 250;
    }
  }

  bool get _hasPending =>
      _highQueue.isNotEmpty || _normalQueue.isNotEmpty || _lowQueue.isNotEmpty;

  Completer<void> _dequeueNext() {
    if (_highQueue.isNotEmpty) return _highQueue.removeAt(0);
    if (_normalQueue.isNotEmpty) return _normalQueue.removeAt(0);
    return _lowQueue.removeAt(0);
  }

  void _processQueue() async {
    if (_isProcessing) return;
    _isProcessing = true;
    try {
      while (_hasPending) {
        // Respect 429 cooldown monotonically even if extended while sleeping
        while (_cooldownUntil != null) {
          final now = DateTime.now();
          if (_cooldownUntil!.isAfter(now)) {
            final wait = _cooldownUntil!.difference(now) + const Duration(milliseconds: 200);
            await Future.delayed(wait);
          } else {
            _cooldownUntil = null;
          }
        }

        final now = DateTime.now();
        _requestTimestamps.removeWhere((t) => now.difference(t).inSeconds >= 60);

        if (_requestTimestamps.length >= _effectiveMaxPerMinute) {
          final oldest = _requestTimestamps.first;
          final waitDuration = const Duration(seconds: 60) - now.difference(oldest) + const Duration(milliseconds: 100);
          if (waitDuration > Duration.zero) {
            debugPrint("AnilistRateLimiter: Sliding window limit reached, waiting ${waitDuration.inMilliseconds}ms");
            await Future.delayed(waitDuration);
          }
          final afterWait = DateTime.now();
          _requestTimestamps.removeWhere((t) => afterWait.difference(t).inSeconds >= 60);
        }

        final elapsed = DateTime.now().difference(_lastRequestTime).inMilliseconds;
        if (elapsed < minIntervalMs) {
          await Future.delayed(Duration(milliseconds: minIntervalMs - elapsed));
        }

        _lastRequestTime = DateTime.now();
        _requestTimestamps.add(_lastRequestTime);
        final next = _dequeueNext();
        if (!next.isCompleted) next.complete();
      }
    } finally {
      _isProcessing = false;
    }
  }

  int get remainingRequests {
    final now = DateTime.now();
    _requestTimestamps.removeWhere((t) => now.difference(t).inSeconds >= 60);
    return (_effectiveMaxPerMinute - _requestTimestamps.length).clamp(0, _effectiveMaxPerMinute);
  }
}
