import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;
import 'package:weebverse/Api/Anilist/Anilist.dart';
import 'package:weebverse/Api/Anilist/AnilistMutations.dart';
import 'package:weebverse/Api/MyAnimeList/Mal.dart';
import 'package:weebverse/Api/MyAnimeList/MalMutations.dart';
import 'package:weebverse/DataClass/Anime.dart';
import 'package:weebverse/DataClass/Manga.dart';
import 'package:weebverse/DataClass/Media.dart';
import 'package:weebverse/Functions/Function.dart';
import 'package:weebverse/Preferences/PrefManager.dart';
import 'package:weebverse/Services/MalScoreService.dart';
import 'package:weebverse/Services/TrackSyncManager.dart';

void main() {
  group('AniList RateLimiter & Priority Hardening', () {
    test('defaults to safe 26 req/min limit and dynamically updates from header', () {
      final limiter = AnilistRateLimiter();
      expect(AnilistRateLimiter.maxRequestsPerMinute, 26);
      expect(limiter.effectiveMaxPerMinute, 26);

      limiter.updateRemaining(85, limit: 90);
      expect(limiter.effectiveMaxPerMinute, 80);
      expect(limiter.minIntervalMs, 250);

      limiter.updateRemaining(2, limit: 30);
      expect(limiter.effectiveMaxPerMinute, 26);
      expect(limiter.minIntervalMs, 2500);
    });

    test('prioritizes high > normal > low requests under contention', () async {
      final limiter = AnilistRateLimiter();
      final order = <String>[];

      // Put limiter into brief cooldown so queued requests accumulate before draining.
      limiter.setCooldown(DateTime.now().add(const Duration(milliseconds: 120)));

      final fLow = limiter
          .waitForSlot(priority: AnilistPriority.low)
          .then((_) => order.add('low'));
      final fNormal = limiter
          .waitForSlot(priority: AnilistPriority.normal)
          .then((_) => order.add('normal'));
      final fHigh = limiter
          .waitForSlot(priority: AnilistPriority.high)
          .then((_) => order.add('high'));

      await Future.wait([fLow, fNormal, fHigh]);
      expect(order, ['high', 'normal', 'low']);
    });

    test('setCooldown is monotonic and ignores shorter cooldowns', () async {
      final limiter = AnilistRateLimiter();
      final longer = DateTime.now().add(const Duration(milliseconds: 220));
      final shorter = DateTime.now().add(const Duration(milliseconds: 20));

      limiter.setCooldown(longer);
      limiter.setCooldown(shorter);

      final sw = Stopwatch()..start();
      await limiter.waitForSlot();
      sw.stop();

      expect(sw.elapsedMilliseconds >= 180, isTrue,
          reason: 'Expected monotonic cooldown >= 180ms, got ${sw.elapsedMilliseconds}ms');
    });
  });

  group('Refresh.trigger & TrackSyncManager Deduplication', () {
    test('Refresh.trigger emits once instead of double-emitting', () async {
      const testKey = 987654;
      final rx = Refresh.getOrPut(testKey, false);
      var emissions = 0;
      final worker = ever(rx, (val) {
        if (val) emissions++;
      });

      try {
        Refresh.trigger(testKey);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(emissions, 1);

        Refresh.trigger(testKey);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(emissions, 2);
      } finally {
        worker.dispose();
        Refresh.activity.remove(testKey);
      }
    });

    test('TrackSyncManager syncProgress deduplicates rapid duplicate calls and isolates anime vs manga ID maps', () async {
      PrefManager.cache.clear();
      // Seed legacy numeric key to verify migration to anime:<id>
      saveCustomData('track_sync_mal_to_anilist_ids', jsonEncode({'99999': 19999}));
      TrackSyncManager.instance.clearRecentOverrides();

      final animeMedia = Media(
        id: 12345,
        idMAL: 54321,
        idAnilist: 12345,
        mal: false,
        nameRomaji: 'Dedup Anime Test',
        userPreferredName: 'Dedup Anime Test',
        anime: Anime(totalEpisodes: 12),
      );
      final mangaMediaSameMalId = Media(
        id: 22345,
        idMAL: 54321,
        idAnilist: 22345,
        mal: false,
        nameRomaji: 'Dedup Manga Test',
        userPreferredName: 'Dedup Manga Test',
        manga: Manga(totalChapters: 50),
        format: 'MANGA',
      );

      await Future.wait([
        TrackSyncManager.instance.syncProgress(
          media: animeMedia,
          episodeOrChapterNumber: '5',
        ),
        TrackSyncManager.instance.syncProgress(
          media: animeMedia,
          episodeOrChapterNumber: '5',
        ),
      ]);
      await TrackSyncManager.instance.syncProgress(
        media: mangaMediaSameMalId,
        episodeOrChapterNumber: '9',
      );

      expect(TrackSyncManager.instance.getRecentProgress(54321, isAnime: true), 5);
      expect(TrackSyncManager.instance.getRecentProgress(54321, isAnime: false), 9);

      final malToAlRaw = loadCustomData<String>('track_sync_mal_to_anilist_ids');
      final alToMalRaw = loadCustomData<String>('track_sync_anilist_to_mal_ids');
      expect(malToAlRaw, isNotNull);
      expect(alToMalRaw, isNotNull);
      final malToAl = jsonDecode(malToAlRaw!) as Map<String, dynamic>;
      final alToMal = jsonDecode(alToMalRaw!) as Map<String, dynamic>;
      expect(malToAl['anime:54321'], 12345);
      expect(malToAl['manga:54321'], 22345);
      expect(malToAl['anime:99999'], 19999);
      expect(alToMal['anime:12345'], 54321);
      expect(alToMal['manga:22345'], 54321);
    });
  });

  group('AnilistMutations & MalMutations Payload & Status Safety', () {
    late String prevAlToken;
    late int? prevAlUserId;
    late int? prevAlEpisodes;
    late String prevMalToken;
    late int? prevMalEpisodes;

    setUp(() {
      prevAlToken = Anilist.token.value;
      prevAlUserId = Anilist.userid;
      prevAlEpisodes = Anilist.episodesWatched;
      prevMalToken = Mal.token.value;
      prevMalEpisodes = Mal.episodesWatched;
      PrefManager.cache.clear();
    });

    tearDown(() {
      Anilist.token.value = prevAlToken;
      Anilist.userid = prevAlUserId;
      Anilist.episodesWatched = prevAlEpisodes;
      Mal.token.value = prevMalToken;
      Mal.episodesWatched = prevMalEpisodes;
      PrefManager.cache.clear();
    });

    test('AniList setProgress uses minimal mutation without scoreRaw or private fields', () async {
      Anilist.token.value = 'test_al_token';
      Anilist.userid = 42;
      String? capturedQuery;
      String? capturedVars;

      final mutations = AnilistMutations(<T>(
        String query, {
        String variables = '',
        bool force = false,
        bool useToken = true,
        bool show = true,
      }) async {
        capturedQuery = query;
        capturedVars = variables;
        return {
          'data': {
            'SaveMediaListEntry': {'id': 9001, 'status': 'CURRENT', 'progress': 3}
          }
        } as T;
      });

      final media = Media(
        id: 101,
        mal: false,
        nameRomaji: 'Frieren',
        userPreferredName: 'Frieren',
        anime: Anime(totalEpisodes: 28),
        userProgress: 2,
        userScore: 0,
        isListPrivate: false,
        notes: 'secret "quote"',
      );

      final ok = await mutations.setProgress(media, '3', triggerRefresh: false);
      expect(ok, isTrue);
      expect(capturedQuery, isNotNull);
      expect(capturedQuery!.contains('scoreRaw'), isFalse);
      expect(capturedQuery!.contains('private'), isFalse);
      expect(capturedQuery!.contains('notes'), isFalse);
      final decoded = jsonDecode(capturedVars!) as Map<String, dynamic>;
      expect(decoded['mediaID'], 101);
      expect(decoded['progress'], 3);
      expect(decoded['status'], 'CURRENT');
      expect(decoded.containsKey('scoreRaw'), isFalse);
      expect(decoded.containsKey('private'), isFalse);
      expect(decoded.containsKey('notes'), isFalse);
    });

    test('AniList editList properly JSON-escapes notes/customLists and supports includePrivate=false', () async {
      Anilist.token.value = 'test_al_token';
      Anilist.userid = 42;
      String? capturedVars;

      final mutations = AnilistMutations(<T>(
        String query, {
        String variables = '',
        bool force = false,
        bool useToken = true,
        bool show = true,
      }) async {
        capturedVars = variables;
        return {
          'data': {
            'SaveMediaListEntry': {'id': 9002}
          }
        } as T;
      });

      final media = Media(
        id: 102,
        mal: false,
        nameRomaji: 'Notes Test',
        userPreferredName: 'Notes Test',
        anime: Anime(totalEpisodes: 12),
        userStatus: 'CURRENT',
        userProgress: 4,
        userScore: 85,
        isListPrivate: false,
        notes: 'Line1\n"Quoted" \\ backslash',
      );

      final ok = await mutations.editList(
        media,
        customList: ['Favorites "2026"'],
        includePrivate: false,
        triggerRefresh: false,
      );
      expect(ok, isTrue);
      final decoded = jsonDecode(capturedVars!) as Map<String, dynamic>;
      expect(decoded['notes'], 'Line1\n"Quoted" \\ backslash');
      expect(decoded['customLists'], ['Favorites "2026"']);
      expect(decoded.containsKey('private'), isFalse);
    });

    test('AniList mutations return false when executeQuery fails', () async {
      Anilist.token.value = 'test_al_token';
      Anilist.userid = 42;

      final mutations = AnilistMutations(<T>(
        String query, {
        String variables = '',
        bool force = false,
        bool useToken = true,
        bool show = true,
      }) async {
        return null;
      });

      final media = Media(
        id: 103,
        userListId: 55,
        nameRomaji: 'Fail Test',
        userPreferredName: 'Fail Test',
        anime: Anime(totalEpisodes: 12),
      );

      expect(await mutations.setProgress(media, '1', triggerRefresh: false), isFalse);
      expect(await mutations.editList(media, triggerRefresh: false), isFalse);
      expect(await mutations.deleteFromList(media, triggerRefresh: false), isFalse);
    });

    test('MAL deleteFromList routes uppercase MANGA/NOVEL/ONE_SHOT and manga!=null to /v2/manga/', () async {
      Mal.token.value = 'test_mal_token';
      final calledUrls = <String>[];

      final mutations = MalMutations((url, {method = 'PUT', body}) async {
        calledUrls.add('$method:$url');
        return http.Response('', 200);
      });

      await mutations.deleteFromList(
        Media(
          id: 7001,
          mal: true,
          nameRomaji: 'Uppercase Manga',
          userPreferredName: 'Uppercase Manga',
          format: 'MANGA',
        ),
        triggerRefresh: false,
      );
      await mutations.deleteFromList(
        Media(
          id: 7002,
          mal: true,
          nameRomaji: 'One Shot',
          userPreferredName: 'One Shot',
          format: 'ONE_SHOT',
        ),
        triggerRefresh: false,
      );
      await mutations.deleteFromList(
        Media(
          id: 7003,
          mal: true,
          nameRomaji: 'Manga Obj',
          userPreferredName: 'Manga Obj',
          manga: Manga(totalChapters: 20),
        ),
        triggerRefresh: false,
      );

      expect(calledUrls, [
        'DELETE:https://api.myanimelist.net/v2/manga/7001/my_list_status',
        'DELETE:https://api.myanimelist.net/v2/manga/7002/my_list_status',
        'DELETE:https://api.myanimelist.net/v2/manga/7003/my_list_status',
      ]);
    });

    test('MAL setProgress increments episodesWatched by delta and sends is_rewatching on rewatch', () async {
      Mal.token.value = 'test_mal_token';
      Mal.episodesWatched = 100;
      Map<String, String>? capturedBody;

      final mutations = MalMutations((url, {method = 'PUT', body}) async {
        capturedBody = body;
        return http.Response('{"status":"watching"}', 200);
      });

      final media = Media(
        id: 8001,
        mal: true,
        nameRomaji: 'Rewatch Test',
        userPreferredName: 'Rewatch Test',
        anime: Anime(totalEpisodes: 24),
        userStatus: 'WATCHING',
        userProgress: 2,
      );

      final ok = await mutations.setProgress(media, '5', triggerRefresh: false);
      expect(ok, isTrue);
      // Jumping from 2 -> 5 adds delta 3
      expect(Mal.episodesWatched, 103);
      // COMPLETED -> lower/subsequent progress treated as normal or rewatch cleanly; verify status='watching'
      expect(capturedBody?['status'], 'watching');
      expect(capturedBody?['num_watched_episodes'], '5');

      final rewatchMedia = Media(
        id: 8002,
        mal: true,
        nameRomaji: 'Completed Rewatch',
        userPreferredName: 'Completed Rewatch',
        anime: Anime(totalEpisodes: 24),
        userStatus: 'COMPLETED',
        userProgress: 24,
      );
      final okRewatch = await mutations.setProgress(rewatchMedia, '1', triggerRefresh: false);
      expect(okRewatch, isTrue);
      expect(capturedBody?['is_rewatching'], 'true');
    });
  });

  group('MalScoreService TTL, Cooldown & Isolation', () {
    test('same MAL ID maintains separate scores for anime and manga', () {
      PrefManager.cache.clear();
      final service = MalScoreService()..clearCache();

      final animeMal = service.getScoreNotifier(1, isAnime: true, initialScore: 8.75);
      final mangaMal = service.getScoreNotifier(1, isAnime: false, initialScore: 9.15);
      expect(animeMal.value, 8.75);
      expect(mangaMal.value, 9.15);

      final animeAl = service.getAnilistScoreNotifier(1, isAnime: true, initialScore: 8.6);
      final mangaAl = service.getAnilistScoreNotifier(1, isAnime: false, initialScore: 9.0);
      expect(animeAl.value, 8.6);
      expect(mangaAl.value, 9.0);
    });

    test('expired negative/legacy disk scores are ignored while fresh positive scores resolve without network', () async {
      PrefManager.cache.clear();
      final service = MalScoreService()..clearCache();

      // Legacy un-timestamped negative sentinel
      saveCustomData('mal_score_anime_777', MalScoreService.scoreNotFound);
      expect(service.getScoreNotifier(777, isAnime: true).value, isNull);

      // Expired 7h-old negative score (TTL is 6h)
      saveCustomData('anilist_score_anime_778', MalScoreService.scoreNotFound);
      saveCustomData(
        'anilist_score_anime_778_ts',
        DateTime.now().subtract(const Duration(hours: 7)).millisecondsSinceEpoch,
      );
      expect(service.getAnilistScoreNotifier(778, isAnime: true).value, isNull);

      // Fresh positive score returns immediately
      saveCustomData('mal_score_anime_779', 8.45);
      saveCustomData('mal_score_anime_779_ts', DateTime.now().millisecondsSinceEpoch);
      final resolved = await service.fetchMalScore(779, isAnime: true);
      expect(resolved, 8.45);
    });

    test('cooldown getter reflects active cooldown on both limiters and short-circuits background score fetches', () async {
      PrefManager.cache.clear();
      final service = MalScoreService()..clearCache();

      Anilist.rateLimiter.setCooldown(DateTime.now().add(const Duration(milliseconds: 500)));
      Mal.rateLimiter.setCooldown(const Duration(milliseconds: 500));
      expect(Anilist.rateLimiter.isInCooldown, isTrue);
      expect(Mal.rateLimiter.isInCooldown, isTrue);

      // Should return null immediately without hitting the network during cooldown
      final malRes = await service.fetchMalScore(999111, isAnime: true, isPrimary: false);
      final alRes = await service.fetchAnilistScore(999111, isAnime: true, isPrimary: false);
      expect(malRes, isNull);
      expect(alRes, isNull);
    });
  });
}
