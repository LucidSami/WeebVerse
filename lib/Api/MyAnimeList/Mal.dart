import 'dart:async';
import 'dart:convert';

import 'package:flutter/cupertino.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;

import '../../Functions/Function.dart';
import '../../Functions/SeasonUtils.dart';
import '../../Preferences/IsarDataClasses/MalToken/MalToken.dart';
import '../../Preferences/PrefManager.dart';
import '../../Services/BaseServiceData.dart';
import '../../Widgets/CustomBottomDialog.dart';
import '../TypeFactory.dart';
import 'Login.dart' as MalLogin;
import 'MalMutations.dart';
import 'MalQueries.dart';
import 'MalQueries/MalStrings.dart';

var Mal = Get.put(MalController());

class MalController extends BaseServiceData {
  static MalController get instance =>
      Get.isRegistered<MalController>() ? Get.find<MalController>() : Mal;

  MalController() {
    query = MalQueries(executeQuery);
    mutations = MalMutations(executeMutation);
  }

  final List<String> animeStatus = [
    "PLAN TO WATCH",
    "WATCHING",
    "COMPLETED",
    "ON HOLD",
    "DROPPED",
  ];

  final List<String> mangaStatus = [
    "PLAN TO READ",
    "READING",
    "COMPLETED",
    "ON HOLD",
    "DROPPED",
  ];

  List<String> getStatusList(bool isAnime) => isAnime ? animeStatus : mangaStatus;

  final List<String> seasons = malSeasons;
  int get currentYear => DateTime.now().year;
  int get currentMonth => DateTime.now().month;

  int get currentSeason => seasonIndexForMonth(currentMonth);

  Map<String, int> getSeason(bool next) =>
      resolveSeasonOffset(DateTime.now(), next ? 1 : -1, seasons: seasons);

  List<Map<String, int>> get currentSeasons =>
      resolveCurrentSeasons(DateTime.now(), seasons: seasons);

  @override
  bool getSavedToken() {
    var malToken = loadData(PrefName.malToken);
    if (malToken == null) return false;
    token.value = malToken.accessToken;

    final cachedUsername = loadData(PrefName.malUsername);
    if (cachedUsername.isNotEmpty) {
      username.value = cachedUsername;
    }
    final cachedAvatar = loadData(PrefName.malAvatar);
    if (cachedAvatar.isNotEmpty) {
      avatar.value = cachedAvatar;
      bg.value = cachedAvatar;
    }
    final cachedId = loadData(PrefName.malUserId);
    if (cachedId > 0) {
      userid = cachedId;
    }
    final cachedEpisodes = loadData(PrefName.malEpisodesWatched);
    if (cachedEpisodes >= 0) {
      episodesWatched = cachedEpisodes;
    }
    final cachedChapters = loadData(PrefName.malChaptersRead);
    chapterRead = cachedChapters >= 0 ? cachedChapters : 0;
    if (cachedUsername.isNotEmpty && cachedId > 0) {
      isInitialized.value = true;
    }

    if (token.isNotEmpty && !isInitialized.value) {
      getToken().then((m) {
        query?.getUserData();
      });
    }
    return token.isNotEmpty;
  }

  final _loadingToken = false.obs;

  Future<void> getToken() async {
    var malToken = loadData(PrefName.malToken);
    if (malToken == null) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now >= (malToken.expiresIn - 300000)) {
      if (_loadingToken.value) {
        int waitCount = 0;
        while (_loadingToken.value == true && waitCount < 50) {
          await Future.delayed(const Duration(milliseconds: 100));
          waitCount++;
        }
        if (waitCount >= 50) _loadingToken.value = false;
        final refreshedToken = loadData(PrefName.malToken);
        if (refreshedToken != null) {
          token.value = refreshedToken.accessToken;
        }
        return;
      }
      _loadingToken.value = true;
      try {
        malToken = await refreshToken();
      } catch (e) {
        debugPrint("Error refreshing MAL token: $e");
        return;
      } finally {
        _loadingToken.value = false;
      }
      if (malToken == null) return;
    }
    token.value = malToken.accessToken;
  }

  @override
  void login(BuildContext context) =>
      showCustomBottomDialog(context, MalLogin.login(context));

  @override
  void removeSavedToken() {
    removeData(PrefName.malToken);
    removeData(PrefName.malUsername);
    removeData(PrefName.malAvatar);
    removeData(PrefName.malUserId);
    removeData(PrefName.malEpisodesWatched);
    removeData(PrefName.malChaptersRead);
    token.value = '';
    username.value = '';
    adult = false;
    userid = null;
    avatar.value = '';
    bg.value = '';
    episodesWatched = 0;
    chapterRead = 0;
    unreadNotificationCount = 0;
    run.value = true;
    isInitialized.value = false;
    Refresh.refreshService(RefreshId.Mal);
  }

  @override
  Future<void> saveToken(String token) async {
    var res = ResponseToken.fromJson(json.decode(token));
    res.expiresIn =
        DateTime.now().millisecondsSinceEpoch + (res.expiresIn * 1000);
    saveData<ResponseToken?>(PrefName.malToken, res);
    this.token.value = res.accessToken;
    isInitialized.value = false;
    run.value = true;
    try {
      await (query as MalQueries?)?.getUserData(force: true);
    } catch (e) {
      debugPrint("Error fetching user data in saveToken: $e");
    }
    Refresh.refreshService(RefreshId.Mal);
  }

  Future<ResponseToken?> refreshToken() async {
    final malToken = loadData(PrefName.malToken);
    if (malToken == null || malToken.refreshToken.isEmpty) {
      throw Exception('Failed to load refresh token');
    }
    final response = await _client.post(
      Uri.parse('https://myanimelist.net/v1/oauth2/token'),
      body: {
        'client_id': MalStrings.clientId,
        'grant_type': 'refresh_token',
        'refresh_token': malToken.refreshToken,
      },
    ).timeout(const Duration(seconds: 15));

    if (response.statusCode == 200) {
      final res = ResponseToken.fromJson(json.decode(response.body));
      res.expiresIn =
          DateTime.now().millisecondsSinceEpoch + (res.expiresIn * 1000);
      saveData<ResponseToken?>(PrefName.malToken, res);
      token.value = res.accessToken;
      _loadingToken.value = false;
      return res;
    } else {
      debugPrint("MAL refreshToken failed: ${response.statusCode} - ${response.body}");
      _loadingToken.value = false;
      throw Exception('Failed to refresh token: ${response.statusCode}');
    }
  }

  static final http.Client _client = http.Client();
  final rateLimiter = RateLimiter();
  final Map<String, Future<dynamic>> _inFlightQueries = {};

  Future<T?> executeQuery<T>(
    String url, {
    Map<String, String>? headers,
    bool withNoHeaders = false,
    bool force = false,
    bool useToken = true,
    bool show = true,
    MalPriority? priority,
  }) async {
    final res = await executeQueryWithStatus<T>(
      url,
      headers: headers,
      withNoHeaders: withNoHeaders,
      force: force,
      useToken: useToken,
      show: show,
      priority: priority,
    );
    return res.data;
  }

  Future<({T? data, int? statusCode})> executeQueryWithStatus<T>(
    String url, {
    Map<String, String>? headers,
    bool withNoHeaders = false,
    bool force = false,
    bool useToken = true,
    bool show = true,
    MalPriority? priority,
  }) async {
    final effectivePriority = priority ??
        ((url.contains("/anime/") && !url.contains("/ranking") && !url.contains("/season")) ||
         (url.contains("/manga/") && !url.contains("/ranking")) ||
         url.contains("@me") ||
         url.contains("?q=") ||
         url.contains("&q=")
            ? MalPriority.high
            : MalPriority.normal);

    var targetUrl = url;
    if (adult) {
      final parsedUri = Uri.tryParse(targetUrl);
      if (parsedUri == null || !parsedUri.queryParameters.containsKey('nsfw')) {
        final op = (parsedUri != null && parsedUri.queryParameters.isNotEmpty)
            ? "&"
            : "?";
        targetUrl = "$targetUrl${op}nsfw=1";
      }
    }

    final dedupKey = force ? null : '$T|$targetUrl|$withNoHeaders|$useToken';
    if (dedupKey != null && _inFlightQueries.containsKey(dedupKey)) {
      return await (_inFlightQueries[dedupKey]
          as Future<({T? data, int? statusCode})>);
    }

    final future = _executeQueryWithStatusInternal<T>(
      url: url,
      targetUrl: targetUrl,
      headers: headers,
      withNoHeaders: withNoHeaders,
      useToken: useToken,
      effectivePriority: effectivePriority,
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

  Future<({T? data, int? statusCode})> _executeQueryWithStatusInternal<T>({
    required String url,
    required String targetUrl,
    required Map<String, String>? headers,
    required bool withNoHeaders,
    required bool useToken,
    required MalPriority effectivePriority,
  }) async {
    bool refreshedOnce = false;
    int maxAttempts = 3;

    for (int attempt = 1; attempt <= maxAttempts; attempt++) {
      try {
        await getToken();

        final isAuthorizedEndpoint = targetUrl.contains("@me");
        if (isAuthorizedEndpoint && token.value.isEmpty) {
          // User is not logged into MAL; authorized endpoints cannot succeed
          return (data: null, statusCode: 401);
        }

        final reqHeaders = <String, String>{};
        if (headers != null) reqHeaders.addAll(headers);

        if (!withNoHeaders) {
          reqHeaders["X-MAL-Client-ID"] = MalStrings.clientId;
          reqHeaders["Accept"] = "application/json";
          if (useToken && token.value.isNotEmpty) {
            reqHeaders["Authorization"] = "Bearer ${token.value}";
          }
        }

        final response = await rateLimiter.run(
          () => _client.get(
            Uri.parse(targetUrl),
            headers: reqHeaders,
          ),
          priority: effectivePriority,
        );

        debugPrint("Remaining Mal requests: ${rateLimiter.remainingRequests}");

        // If 429 Too Many Requests: set queue cooldown and retry
        if (response.statusCode == 429) {
          final retryHeader = response.headers['retry-after'] ?? response.headers['Retry-After'];
          final parsed = int.tryParse(retryHeader ?? '');
          final waitSec = (parsed != null && parsed > 0)
              ? parsed.clamp(3, 60)
              : (attempt * 3 + 2).clamp(3, 60);
          debugPrint("MAL query returned 429. Setting cooldown for ${waitSec}s (attempt $attempt/$maxAttempts)...");
          rateLimiter.setCooldown(Duration(seconds: waitSec));
          _showThrottledMalToast("MAL rate limit reached. Waiting ${waitSec}s...");
          if (attempt < maxAttempts) {
            continue;
          } else {
            return (data: null, statusCode: 429);
          }
        }

        // If token expired / unauthorized (401), refresh once and re-enter loop so 429/5xx still retry cleanly
        if (response.statusCode == 401 && !refreshedOnce && token.value.isNotEmpty) {
          debugPrint("MAL query returned 401 for $targetUrl. Attempting token refresh...");
          refreshedOnce = true;
          try {
            final refreshed = await refreshToken();
            if (refreshed != null && attempt < maxAttempts) {
              if (maxAttempts < 4) maxAttempts = 4;
              continue;
            }
          } catch (e) {
            debugPrint("Failed to refresh MAL token on 401: $e");
          }
          return (data: null, statusCode: 401);
        }

        if (response.statusCode >= 500) {
          debugPrint("MAL query returned server status ${response.statusCode} (attempt $attempt/$maxAttempts)");
          if (attempt < maxAttempts) {
            await Future.delayed(Duration(milliseconds: 400 * attempt));
            continue;
          }
          return (data: null, statusCode: response.statusCode);
        }

        if (response.statusCode >= 400) {
          debugPrint("MAL query returned status ${response.statusCode}: ${response.body}");
          return (data: null, statusCode: response.statusCode);
        }

        final jsonResponse = json.decode(response.body);
        if (jsonResponse == null) {
          return (data: null, statusCode: response.statusCode);
        }

        return (data: TypeFactory.get<T>(jsonResponse), statusCode: response.statusCode);
      } catch (e) {
        debugPrint("MAL executeQuery error for $url: $e");
        if (attempt < maxAttempts) {
          await Future.delayed(Duration(milliseconds: 400 * attempt));
          continue;
        }
        return (data: null, statusCode: null);
      }
    }
    return (data: null, statusCode: null);
  }

  Future<http.Response?> executeMutation(
    String url, {
    String method = 'PUT',
    Map<String, String>? body,
  }) async {
    bool refreshedOnce = false;
    int maxAttempts = 3;

    for (int attempt = 1; attempt <= maxAttempts; attempt++) {
      try {
        await getToken();
        if (token.value.isEmpty) {
          debugPrint("Cannot execute MAL mutation: User is not logged into MAL");
          return null;
        }

        final reqHeaders = <String, String>{
          "X-MAL-Client-ID": MalStrings.clientId,
          "Authorization": "Bearer ${token.value}",
          "Content-Type": "application/x-www-form-urlencoded",
          "Accept": "application/json",
        };

        final uri = Uri.parse(url);

        final response = await rateLimiter.run(
          () async {
            if (method.toUpperCase() == 'DELETE') {
              return await _client.delete(uri, headers: reqHeaders);
            } else if (method.toUpperCase() == 'PATCH') {
              return await _client.patch(uri, headers: reqHeaders, body: body);
            } else {
              return await _client.put(uri, headers: reqHeaders, body: body);
            }
          },
          priority: MalPriority.high,
        );

        if (response.statusCode == 429) {
          final retryHeader = response.headers['retry-after'] ?? response.headers['Retry-After'];
          final parsed = int.tryParse(retryHeader ?? '');
          final waitSec = (parsed != null && parsed > 0)
              ? parsed.clamp(3, 60)
              : (attempt * 3 + 2).clamp(3, 60);
          debugPrint("MAL mutation returned 429. Setting cooldown for ${waitSec}s (attempt $attempt/$maxAttempts)...");
          rateLimiter.setCooldown(Duration(seconds: waitSec));
          _showThrottledMalToast("MAL rate limit reached. Waiting ${waitSec}s...");
          if (attempt < maxAttempts) {
            continue;
          }
          return response;
        }

        if (response.statusCode == 401 && !refreshedOnce && token.value.isNotEmpty) {
          debugPrint("MAL mutation returned 401 for $url. Attempting token refresh...");
          refreshedOnce = true;
          try {
            final refreshed = await refreshToken();
            if (refreshed != null && attempt < maxAttempts) {
              if (maxAttempts < 4) maxAttempts = 4;
              continue;
            }
          } catch (e) {
            debugPrint("Failed to refresh MAL token on 401: $e");
          }
          return response;
        }

        if (response.statusCode >= 500 && attempt < maxAttempts) {
          debugPrint("MAL mutation returned ${response.statusCode} (attempt $attempt/$maxAttempts)");
          await Future.delayed(Duration(milliseconds: 400 * attempt));
          continue;
        }

        return response;
      } catch (e) {
        debugPrint("MAL executeMutation error ($method $url): $e");
        if (attempt < maxAttempts) {
          await Future.delayed(Duration(milliseconds: 400 * attempt));
          continue;
        }
        return null;
      }
    }
    return null;
  }

  static DateTime _lastMalToastTime = DateTime.fromMillisecondsSinceEpoch(0);

  static void _showThrottledMalToast(String message) {
    final now = DateTime.now();
    if (now.difference(_lastMalToastTime).inSeconds >= 5) {
      _lastMalToastTime = now;
      snackString(message);
    }
  }
}

enum MalPriority {
  high,
  normal,
}

class _QueuedMalRequest<T> {
  final Future<T> Function() action;
  final Completer<T> completer;
  final MalPriority priority;

  _QueuedMalRequest({
    required this.action,
    required this.completer,
    this.priority = MalPriority.normal,
  });
}

class RateLimiter {
  static const int maxRequestsPerMinute = 55;
  static const int minIntervalMs = 350;

  final List<DateTime> _requestTimestamps = [];
  DateTime _lastRequestEndTime = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime? _cooldownUntil;

  final List<_QueuedMalRequest<dynamic>> _highPriorityQueue = [];
  final List<_QueuedMalRequest<dynamic>> _normalPriorityQueue = [];
  bool _isProcessing = false;

  Future<T> run<T>(
    Future<T> Function() action, {
    MalPriority priority = MalPriority.normal,
  }) {
    final completer = Completer<T>();
    final req = _QueuedMalRequest<T>(
      action: action,
      completer: completer,
      priority: priority,
    );

    if (priority == MalPriority.high) {
      _highPriorityQueue.add(req);
    } else {
      _normalPriorityQueue.add(req);
    }

    _processQueue();
    return completer.future;
  }

  void _processQueue() async {
    if (_isProcessing) return;
    _isProcessing = true;
    try {
      while (_highPriorityQueue.isNotEmpty || _normalPriorityQueue.isNotEmpty) {
        final req = _highPriorityQueue.isNotEmpty
            ? _highPriorityQueue.removeAt(0)
            : _normalPriorityQueue.removeAt(0);

        try {
          final result = await _executeWithThrottling(req.action);
          if (!req.completer.isCompleted) {
            req.completer.complete(result);
          }
        } catch (e, s) {
          if (!req.completer.isCompleted) {
            req.completer.completeError(e, s);
          }
        }
      }
    } finally {
      _isProcessing = false;
    }
  }

  Future<T> _executeWithThrottling<T>(Future<T> Function() action) async {
    // 1. Wait for 429 cooldown monotonically even if extended while sleeping
    while (_cooldownUntil != null) {
      final now = DateTime.now();
      if (_cooldownUntil!.isAfter(now)) {
        final waitDuration = _cooldownUntil!.difference(now) + const Duration(milliseconds: 100);
        debugPrint("RateLimiter: Cooldown active, waiting ${waitDuration.inMilliseconds}ms");
        await Future.delayed(waitDuration);
      } else {
        _cooldownUntil = null;
      }
    }

    // 2. Sliding window per-minute limit check (60 requests per 60 seconds)
    final now = DateTime.now();
    _requestTimestamps.removeWhere((t) => now.difference(t).inSeconds >= 60);

    if (_requestTimestamps.length >= maxRequestsPerMinute) {
      final oldest = _requestTimestamps.first;
      final waitDuration = const Duration(seconds: 60) - now.difference(oldest) + const Duration(milliseconds: 100);
      if (waitDuration > Duration.zero) {
        debugPrint("RateLimiter: Sliding window limit reached, waiting ${waitDuration.inMilliseconds}ms");
        await Future.delayed(waitDuration);
      }
      final afterWait = DateTime.now();
      _requestTimestamps.removeWhere((t) => afterWait.difference(t).inSeconds >= 60);
    }

    // 3. Minimum gap between end of previous request and start of current request
    final elapsedSinceLastEnd = DateTime.now().difference(_lastRequestEndTime).inMilliseconds;
    if (elapsedSinceLastEnd < minIntervalMs) {
      await Future.delayed(Duration(milliseconds: minIntervalMs - elapsedSinceLastEnd));
    }

    _requestTimestamps.add(DateTime.now());
    try {
      return await action().timeout(const Duration(seconds: 10));
    } finally {
      _lastRequestEndTime = DateTime.now();
    }
  }

  bool get isInCooldown =>
      _cooldownUntil != null && _cooldownUntil!.isAfter(DateTime.now());

  void setCooldown(Duration duration) {
    final until = DateTime.now().add(duration);
    if (_cooldownUntil == null || until.isAfter(_cooldownUntil!)) {
      _cooldownUntil = until;
      debugPrint("RateLimiter: Cooldown set until $_cooldownUntil");
    }
  }

  /// Backward-compatible wait helper
  Future<void> waitForSlot({MalPriority priority = MalPriority.normal}) async {
    await run(() async {}, priority: priority);
  }

  int get remainingRequests {
    final now = DateTime.now();
    _requestTimestamps.removeWhere((t) => now.difference(t).inSeconds >= 60);
    return (maxRequestsPerMinute - _requestTimestamps.length).clamp(0, maxRequestsPerMinute);
  }
}
