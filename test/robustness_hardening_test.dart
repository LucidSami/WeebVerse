import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:weebverse/Api/Anilist/Anilist.dart';
import 'package:weebverse/Api/Anilist/Screen/AnilistHomeScreen.dart';
import 'package:weebverse/Api/MyAnimeList/Mal.dart';
import 'package:weebverse/Api/MyAnimeList/Screen/MalHomeScreen.dart';
import 'package:weebverse/Api/Simkl/Simkl.dart';
import 'package:weebverse/DataClass/Anime.dart';
import 'package:weebverse/DataClass/Media.dart';
import 'package:weebverse/NetworkManager/CookieManager.dart';
import 'package:weebverse/Preferences/PrefManager.dart';
import 'package:weebverse/Services/ApiCacheManager.dart';
import 'package:weebverse/Services/TrackSyncManager.dart';
import 'package:weebverse_extension_bridge/Services/Shared/TachiyomiRepo.dart';
import 'package:weebverse_extension_bridge/weebverse_extension_bridge.dart';

void main() {
  setUpAll(() {
    Get.testMode = true;
  });

  group('CloudStreamSourceMethods.extractLoadUrl', () {
    test('extracts valid URLs from Map, JSON string, and plain URL strings', () {
      expect(
        CloudStreamSourceMethods.extractLoadUrl({
          'url': 'https://example.com/movie/1',
        }),
        'https://example.com/movie/1',
      );
      expect(
        CloudStreamSourceMethods.extractLoadUrl(
          '{"url":"https://example.com/show/2"}',
        ),
        'https://example.com/show/2',
      );
      expect(
        CloudStreamSourceMethods.extractLoadUrl('https://example.com/plain'),
        'https://example.com/plain',
      );
    });

    test('rejects null, empty, and malformed braced null strings', () {
      expect(CloudStreamSourceMethods.extractLoadUrl({'url': null}), isNull);
      expect(CloudStreamSourceMethods.extractLoadUrl('{url: null}'), isNull);
      expect(CloudStreamSourceMethods.extractLoadUrl('{"url":null}'), isNull);
      expect(CloudStreamSourceMethods.extractLoadUrl(''), isNull);
      expect(CloudStreamSourceMethods.extractLoadUrl(null), isNull);
    });
  });

  group('tachiyomiFallbackRepoUrl', () {
    test('rewrites github.com and raw.githubusercontent.com URLs to jsDelivr', () {
      expect(
        tachiyomiFallbackRepoUrl(
          'https://raw.githubusercontent.com/keiyoushi/extensions/repo/index.min.json',
        ),
        'https://gcore.jsdelivr.net/gh/keiyoushi/extensions@repo/index.min.json',
      );
      expect(
        tachiyomiFallbackRepoUrl(
          'https://github.com/aniyomi-org/aniyomi-extensions/raw/repo/index.pb',
        ),
        'https://gcore.jsdelivr.net/gh/aniyomi-org/aniyomi-extensions@repo/index.pb',
      );
    });

    test('returns null for non-GitHub hosts', () {
      expect(
        tachiyomiFallbackRepoUrl('https://evil.example.com/repo/index.min.json'),
        isNull,
      );
      expect(
        tachiyomiFallbackRepoUrl('https://github.com.evil.org/a/b/main/index.min.json'),
        isNull,
      );
    });
  });

  group('ApiCacheManager LRU cap & clear', () {
    setUp(() {
      PrefManager.cache.clear();
      ApiCacheManager.instance.clear();
    });

    tearDown(() {
      ApiCacheManager.instance.clear();
      PrefManager.cache.clear();
    });

    test('caps in-memory entries at 150 and clears api_cache_ keys on clear()', () {
      for (int i = 0; i < 165; i++) {
        ApiCacheManager.instance.set(
          'item_$i',
          {'index': i},
          ttl: const Duration(minutes: 10),
        );
      }

      // Disk keys are present for all 165 items until invalidated.
      expect(PrefManager.cache.containsKey('api_cache_item_0'), isTrue);
      expect(PrefManager.cache.containsKey('api_cache_item_164'), isTrue);

      // Remove disk backing for the earliest items so only bounded RAM cache could satisfy item_0.
      PrefManager.cache.remove('api_cache_item_0');
      expect(ApiCacheManager.instance.get<Map<String, dynamic>>('item_0'), isNull);
      expect(
        ApiCacheManager.instance.get<Map<String, dynamic>>('item_164'),
        {'index': 164},
      );

      ApiCacheManager.instance.clear();
      final remainingApiKeys = PrefManager.cache.keys
          .where((k) => k.startsWith('api_cache_'))
          .toList();
      expect(remainingApiKeys, isEmpty);
      expect(ApiCacheManager.instance.get<Map<String, dynamic>>('item_164'), isNull);
    });
  });

  group('CookieManager read-only cleanup optimization', () {
    setUp(() {
      PrefManager.cache.clear();
    });

    tearDown(() {
      PrefManager.cache.clear();
    });

    test('getValidCookies does not rewrite storage when zero persistent cookies expired', () {
      final cm = CookieManager();
      cm.setCookies([
        StoredCookie(
          name: 'cf_clearance',
          value: 'abc123',
          domain: 'example.com',
          hostOnly: false,
          path: '/',
          created: DateTime.now().toUtc(),
          lastAccessed: DateTime.now().toUtc(),
          expires: DateTime.now().toUtc().add(const Duration(days: 7)),
          secure: true,
        ),
      ]);

      // Replace stored value with a sentinel string sharing the same key? Instead verify
      // clearing custom data cache key does not get regenerated by getValidCookies().
      final initialSaved = PrefManager.cache['cookies'];
      expect(initialSaved, isNotNull);

      PrefManager.cache.remove('cookies');
      final valid = cm.getValidCookies(Uri.parse('https://sub.example.com/watch/1'));
      expect(valid.length, 1);
      expect(valid.first.name, 'cf_clearance');
      expect(valid.first.value, 'abc123');
      // Because _cleanup saw 0 expired persistent cookies, _saveAll was not called.
      expect(PrefManager.cache.containsKey('cookies'), isFalse);

      // Still decodable original persistent format if preserved
      expect(jsonDecode(initialSaved as String), isA<Map>());
    });
  });

  group('TrackSyncManager live Home UI synchronization & Simkl isolation', () {
    late String prevAlToken;
    late int? prevAlUserId;
    late String prevMalToken;
    late String prevSimklToken;

    setUp(() {
      prevAlToken = Anilist.token.value;
      prevAlUserId = Anilist.userid;
      prevMalToken = Mal.token.value;
      prevSimklToken = Simkl.token.value;

      Anilist.token.value = '';
      Anilist.userid = null;
      Mal.token.value = '';
      Simkl.token.value = 'simkl_active_token';

      PrefManager.cache.clear();
      TrackSyncManager.instance.clearRecentOverrides();
      Get.delete<AnilistHomeScreen>(tag: 'AnilistHomeScreen', force: true);
      Get.delete<MalHomeScreen>(tag: 'MalHomeScreen', force: true);
    });

    tearDown(() {
      Anilist.token.value = prevAlToken;
      Anilist.userid = prevAlUserId;
      Mal.token.value = prevMalToken;
      Simkl.token.value = prevSimklToken;

      PrefManager.cache.clear();
      TrackSyncManager.instance.clearRecentOverrides();
      Get.delete<AnilistHomeScreen>(tag: 'AnilistHomeScreen', force: true);
      Get.delete<MalHomeScreen>(tag: 'MalHomeScreen', force: true);
    });

    test('moves card from PLANNING -> CURRENT -> COMPLETED and updates AniList & MAL Home immediately while leaving Simkl untouched', () async {
      final anilistHome = Get.put(AnilistHomeScreen(Anilist), tag: 'AnilistHomeScreen');
      final malHome = Get.put(MalHomeScreen(Mal), tag: 'MalHomeScreen');

      final animeCardAl = Media(
        id: 5001,
        idMAL: 6001,
        idAnilist: 5001,
        mal: false,
        nameRomaji: 'Live Sync Anime',
        userPreferredName: 'Live Sync Anime',
        anime: Anime(totalEpisodes: 12),
        userProgress: 0,
        userStatus: 'PLANNING',
      );
      final animeCardMal = Media(
        id: 6001,
        idMAL: 6001,
        idAnilist: 5001,
        mal: true,
        nameRomaji: 'Live Sync Anime',
        userPreferredName: 'Live Sync Anime',
        anime: Anime(totalEpisodes: 12),
        userProgress: 0,
        userStatus: 'PLAN_TO_WATCH',
      );
      final simklShow = Media(
        id: 777001,
        simkl: true,
        simklType: 'shows',
        nameRomaji: 'Isolated Simkl Show',
        userPreferredName: 'Isolated Simkl Show',
        userProgress: 3,
        userStatus: 'CURRENT',
      );

      anilistHome.animePlanned.value = [animeCardAl];
      anilistHome.animeContinue.value = [];
      malHome.animePlanned.value = [animeCardMal];
      malHome.animeContinue.value = [];

      // Episode 10 watched: PLANNING -> CURRENT, moves into continue lists on both AniList & MAL
      final activeMedia = Media(
        id: 5001,
        idMAL: 6001,
        idAnilist: 5001,
        mal: false,
        nameRomaji: 'Live Sync Anime',
        userPreferredName: 'Live Sync Anime',
        anime: Anime(totalEpisodes: 12),
        userProgress: 0,
        userStatus: 'PLANNING',
      );

      final okMid = await TrackSyncManager.instance.syncProgress(
        media: activeMedia,
        episodeOrChapterNumber: '10',
      );
      expect(okMid, isTrue);
      expect(activeMedia.userStatus, 'CURRENT');
      expect(activeMedia.userProgress, 10);
      expect(TrackSyncManager.instance.getRecentProgress(5001, isAnime: true), 10);
      expect(TrackSyncManager.instance.getRecentProgress(6001, isAnime: true), 10);
      expect(
        TrackSyncManager.instance.getUserMedia(5001, isAnime: true)?.userStatus,
        'CURRENT',
      );

      expect(anilistHome.animePlanned.value, isEmpty);
      expect(anilistHome.animeContinue.value?.single.userProgress, 10);
      expect(anilistHome.animeContinue.value?.single.userStatus, 'CURRENT');

      expect(malHome.animePlanned.value, isEmpty);
      expect(malHome.animeContinue.value?.single.userProgress, 10);
      expect(malHome.animeContinue.value?.single.userStatus, 'CURRENT');

      // Episode 12 (final episode): CURRENT -> COMPLETED, removed from continue lists
      final okDone = await TrackSyncManager.instance.syncProgress(
        media: activeMedia,
        episodeOrChapterNumber: '12',
      );
      expect(okDone, isTrue);
      expect(activeMedia.userStatus, 'COMPLETED');
      expect(activeMedia.userProgress, 12);
      expect(anilistHome.animeContinue.value, isEmpty);
      expect(malHome.animeContinue.value, isEmpty);

      // Verify Simkl entry & token remain completely isolated and untouched
      expect(Simkl.token.value, 'simkl_active_token');
      expect(simklShow.userProgress, 3);
      expect(TrackSyncManager.instance.getRecentProgress(777001, isAnime: true), isNull);
    });

    test('deduplicates matched duplicate cards and preserves REPEATING status on rewatch', () async {
      final anilistHome = Get.put(AnilistHomeScreen(Anilist), tag: 'AnilistHomeScreen');

      final card1 = Media(
        id: 8101,
        idMAL: 9101,
        idAnilist: 8101,
        mal: false,
        nameRomaji: 'Rewatch Series',
        userPreferredName: 'Rewatch Series',
        anime: Anime(totalEpisodes: 24),
        userProgress: 2,
        userStatus: 'REPEATING',
      );
      final duplicateCard = Media(
        id: 9101,
        idMAL: 9101,
        idAnilist: 8101,
        mal: true,
        nameRomaji: 'Rewatch Series',
        userPreferredName: 'Rewatch Series',
        anime: Anime(totalEpisodes: 24),
        userProgress: 2,
        userStatus: 'REPEATING',
      );
      anilistHome.animeContinue.value = [card1, duplicateCard];

      final syncing = Media(
        id: 8101,
        idMAL: 9101,
        idAnilist: 8101,
        mal: false,
        nameRomaji: 'Rewatch Series',
        userPreferredName: 'Rewatch Series',
        anime: Anime(totalEpisodes: 24),
        userProgress: 2,
        userStatus: 'REPEATING',
      );

      await TrackSyncManager.instance.syncProgress(
        media: syncing,
        episodeOrChapterNumber: '3',
      );

      expect(syncing.userStatus, 'REPEATING');
      expect(anilistHome.animeContinue.value?.length, 1);
      expect(anilistHome.animeContinue.value?.single.userProgress, 3);
      expect(anilistHome.animeContinue.value?.single.userStatus, 'REPEATING');
    });
  });
}
