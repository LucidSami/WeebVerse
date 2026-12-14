import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:weebverse/Api/Anilist/Anilist.dart';
import 'package:weebverse/DataClass/Anime.dart';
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

    test('TrackSyncManager syncProgress deduplicates rapid duplicate calls and saves ID map', () async {
      PrefManager.cache.clear();
      TrackSyncManager.instance.clearRecentOverrides();

      final media = Media(
        id: 12345,
        idMAL: 54321,
        idAnilist: 12345,
        mal: false,
        nameRomaji: 'Dedup Test',
        userPreferredName: 'Dedup Test',
        anime: Anime(totalEpisodes: 12),
      );

      await Future.wait([
        TrackSyncManager.instance.syncProgress(
          media: media,
          episodeOrChapterNumber: '5',
        ),
        TrackSyncManager.instance.syncProgress(
          media: media,
          episodeOrChapterNumber: '5',
        ),
      ]);

      expect(TrackSyncManager.instance.getRecentProgress(12345), 5);
      expect(TrackSyncManager.instance.getRecentProgress(54321), 5);

      final malToAlRaw = loadCustomData<String>('track_sync_mal_to_anilist_ids');
      final alToMalRaw = loadCustomData<String>('track_sync_anilist_to_mal_ids');
      expect(malToAlRaw, isNotNull);
      expect(alToMalRaw, isNotNull);
      expect(jsonDecode(malToAlRaw!)['54321'], 12345);
      expect(jsonDecode(alToMalRaw!)['12345'], 54321);
    });
  });

  group('MalScoreService Typed Anime vs Manga Cache Isolation', () {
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
  });
}
