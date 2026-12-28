import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';
import 'package:weebverse/Adaptor/Episode/EpisodeAdaptor.dart';
import 'package:weebverse/Api/Anilist/Anilist.dart';
import 'package:weebverse/Api/Anilist/AnilistMutations.dart';
import 'package:weebverse/Api/Anilist/Screen/AnilistHomeScreen.dart';
import 'package:weebverse/Api/MyAnimeList/Mal.dart';
import 'package:weebverse/Api/MyAnimeList/MalMutations.dart';
import 'package:weebverse/Api/MyAnimeList/Screen/MalHomeScreen.dart';
import 'package:weebverse/DataClass/Anime.dart';
import 'package:weebverse/DataClass/Media.dart';
import 'package:weebverse/Preferences/IsarDataClasses/DefaultPlayerSettings/DefaultPlayerSettings.dart';
import 'package:weebverse/Preferences/IsarDataClasses/DefaultReaderSettings/DafaultReaderSettings.dart';
import 'package:weebverse/Preferences/IsarDataClasses/MediaSettings/MediaSettings.dart';
import 'package:weebverse/Preferences/PrefManager.dart';
import 'package:weebverse/Services/ApiCacheManager.dart';
import 'package:weebverse/Services/TrackSyncManager.dart';
import 'package:weebverse/Theme/ThemeProvider.dart';
import 'package:weebverse_extension_bridge/weebverse_extension_bridge.dart';

class _FakeThemeNotifier extends ChangeNotifier implements ThemeNotifier {
  @override
  bool get isDarkMode => true;

  @override
  bool get isOled => false;

  @override
  String get theme => 'saikou';

  @override
  bool get useMaterialYou => false;

  @override
  bool get useCustomColor => false;

  @override
  int get customColor => 4280391411;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeCloudStreamSource extends Source implements SourceMethods {
  _FakeCloudStreamSource()
      : super(
          id: 'fake_cs',
          name: 'FakeCS',
          baseUrl: 'https://example.com',
          lang: 'en',
          itemType: ItemType.anime,
          managerId: 'cloudstream',
        );

  @override
  Source get source => this;

  @override
  Future<Pages> getPopular(int page) => throw UnimplementedError();

  @override
  Future<Pages> getLatestUpdates(int page) => throw UnimplementedError();

  @override
  Future<Pages> search(String query, int page, List filters) =>
      throw UnimplementedError();

  @override
  Future<DMedia> getDetail(DMedia media) => throw UnimplementedError();

  @override
  Future<List<Video>> getVideoList(DEpisode episode) async => const [];

  @override
  Stream<List<Video>> getVideoListStream(DEpisode episode) =>
      const Stream.empty();

  @override
  Future<List<PageUrl>> getPageList(DEpisode episode) =>
      throw UnimplementedError();

  @override
  Future<String?> getNovelContent(DEpisode episode) =>
      throw UnimplementedError();

  @override
  Future<List<SourcePreference>> getPreference() async => const [];

  @override
  Future<bool> setPreference(SourcePreference pref, dynamic value) async =>
      false;

  @override
  Future<List<dynamic>> getFilterList() async => const [];

  @override
  void cancelRequest(String token) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    TrackSyncManager.instance.clearRecentOverrides();
    ApiCacheManager.instance.clear();
    Anilist.token.value = '';
    Anilist.userid = null;
    Mal.token.value = '';
    Get.reset();
  });

  group('Select Source virtualization & streaming stability', () {
    testWidgets(
      'virtualizes 120 streamed servers without eager layout or reordering while scrolling',
      (tester) async {
        tester.view.physicalSize = const Size(400, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final streamController = StreamController<List<Video>>();
        final source = _FakeCloudStreamSource();
        final episode = DEpisode(name: 'Episode 12', episodeNumber: '12', url: '/ep/12');
        final media = Media(
          id: 9991,
          nameRomaji: 'Blue Box Season 2',
          userPreferredName: 'Blue Box Season 2',
          anime: Anime(totalEpisodes: 12),
        );

        await tester.pumpWidget(
          ChangeNotifierProvider<ThemeNotifier>(
            create: (_) => _FakeThemeNotifier(),
            child: MaterialApp(
              home: Scaffold(
                body: Builder(
                  builder: (context) => ElevatedButton(
                    onPressed: () {
                      openSourceSelectionSheet(
                        context,
                        episode,
                        source,
                        media,
                        null,
                        testVideoStream: streamController.stream,
                      );
                    },
                    child: const Text('Open'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        // Emit first burst of 40 servers (mixed 480p and 1080p) so arrival order differs from sorted order.
        streamController.add([
          Video('[Subbed] Low 480p Server 0', 'https://cdn.example.com/v0.m3u8', '480p'),
          ...List.generate(
            39,
            (i) => Video(
              '[Subbed] Server ${i + 1} (1080p)',
              'https://cdn.example.com/v${i + 1}.m3u8',
              '1080p',
              subtitles: i == 0
                  ? [Track(file: 'https://cdn.example.com/sub_en.vtt', label: 'eng')]
                  : null,
            ),
          ),
        ]);
        await tester.pump(const Duration(milliseconds: 50));

        // First server renders immediately; list must be virtualized (far fewer than 40 Cards mounted).
        expect(find.text('[Subbed] Low 480p Server 0'), findsOneWidget);
        expect(find.byType(Card).evaluate().length, lessThan(20));

        // Scroll down while streaming continues to verify stability and no reordering.
        final listFinder = find.byType(ListView);
        expect(listFinder, findsOneWidget);
        await tester.drag(listFinder, const Offset(0, -600));
        await tester.pump(const Duration(milliseconds: 100));

        // Emit another 80 servers in bursts.
        for (var burst = 0; burst < 4; burst++) {
          final start = 40 + burst * 20;
          streamController.add(
            List.generate(
              20,
              (i) => Video(
                '[Subbed] Server ${start + i} (1080p)',
                'https://cdn.example.com/v${start + i}.m3u8',
                '1080p',
              ),
            ),
          );
          await tester.pump(const Duration(milliseconds: 100));
        }
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byType(Card).evaluate().length, lessThan(25));

        await streamController.close();
        await tester.pumpAndSettle();

        // Scroll back to top: since user scrolled, Server 0 must NOT jump away from index 0.
        await tester.drag(listFinder, const Offset(0, 1200));
        await tester.pumpAndSettle();
        expect(find.text('[Subbed] Low 480p Server 0'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('Completed anime home & cache eviction', () {
    test('evicts completed anime from both Home lists and caches even when totalEpisodes is null on client', () async {
      final anilistHome = Get.put(
        AnilistHomeScreen(Anilist),
        tag: 'AnilistHomeScreen',
        permanent: true,
      );
      final malHome = Get.put(
        MalHomeScreen(Mal),
        tag: 'MalHomeScreen',
        permanent: true,
      );

      final homeCardAl = Media(
        id: 199506,
        idAnilist: 199506,
        idMAL: 61506,
        mal: false,
        nameRomaji: 'Blue Box Season 2',
        userPreferredName: 'Blue Box Season 2',
        anime: Anime(totalEpisodes: 12),
        userProgress: 11,
        userStatus: 'CURRENT',
        cameFromContinue: true,
        cameFromHome: true,
      );
      final homeCardMal = Media(
        id: 61506,
        idAnilist: 199506,
        idMAL: 61506,
        mal: true,
        nameRomaji: 'Blue Box Season 2',
        userPreferredName: 'Blue Box Season 2',
        anime: Anime(totalEpisodes: 12),
        userProgress: 11,
        userStatus: 'watching',
        cameFromContinue: true,
        cameFromHome: true,
      );

      anilistHome.animeContinue.value = [homeCardAl];
      malHome.animeContinue.value = [homeCardMal];

      ApiCacheManager.instance.set(
        'anilist_home_page',
        MediaMapWrapper(mediaMap: {'currentAnime': [homeCardAl]}).toJson(),
        ttl: const Duration(minutes: 30),
      );
      ApiCacheManager.instance.set(
        'mal_home_page',
        MediaMapWrapper(mediaMap: {'Watching': [homeCardMal]}).toJson(),
        ttl: const Duration(minutes: 30),
      );

      Anilist.token.value = 'test-al-token';
      Anilist.userid = 12345;
      Mal.token.value = 'test-mal-token';

      Future<T?> fakeAnilistExec<T>(
        String query, {
        String variables = '',
        bool force = false,
        bool useToken = true,
        bool show = true,
      }) async {
        return <String, dynamic>{
          'data': {
            'SaveMediaListEntry': {
              'id': 555,
              'status': 'COMPLETED',
              'progress': 12,
            },
          },
        } as T;
      }

      Future<http.Response?> fakeMalExec(
        String url, {
        String method = 'PUT',
        Map<String, String>? body,
      }) async {
        return http.Response(
          jsonEncode({'status': 'completed', 'num_watched_episodes': 12}),
          200,
        );
      }

      final origAlMutations = Anilist.mutations;
      final origMalMutations = Mal.mutations;
      Anilist.mutations = AnilistMutations(fakeAnilistExec);
      Mal.mutations = MalMutations(fakeMalExec);

      try {
        // Simulate player holding a stale media object with totalEpisodes == null.
        final playerMedia = Media(
          id: 199506,
          idAnilist: 199506,
          idMAL: 61506,
          mal: false,
          nameRomaji: 'Blue Box Season 2',
          userPreferredName: 'Blue Box Season 2',
          anime: Anime(totalEpisodes: null),
          userProgress: 11,
          userStatus: 'CURRENT',
        );

        final ok = await TrackSyncManager.instance.syncProgress(
          media: playerMedia,
          episodeOrChapterNumber: '12',
        );

        expect(ok, isTrue);
        expect(playerMedia.userProgress, 12);
        expect(playerMedia.userStatus, 'COMPLETED');

        // Last remaining item MUST be gone from BOTH in-memory Home lists...
        expect(anilistHome.animeContinue.value, isEmpty);
        expect(malHome.animeContinue.value, isEmpty);

        // ...AND persisted caches must also be empty (not skipped by hasAnyData check!).
        final cachedAl = ApiCacheManager.instance.get<Map<String, dynamic>>('anilist_home_page');
        final cachedMal = ApiCacheManager.instance.get<Map<String, dynamic>>('mal_home_page');
        expect(MediaMapWrapper.fromJson(cachedAl!).mediaMap['currentAnime'], isEmpty);
        expect(MediaMapWrapper.fromJson(cachedMal!).mediaMap['Watching'], isEmpty);
      } finally {
        Anilist.mutations = origAlMutations;
        Mal.mutations = origMalMutations;
      }
    });

    test('reconcileHomeMap evicts COMPLETED entries from cached Continue Watching buckets', () {
      final staleCompleted = Media(
        id: 101,
        idAnilist: 101,
        mal: false,
        nameRomaji: 'Finished Show',
        userPreferredName: 'Finished Show',
        anime: Anime(totalEpisodes: 12),
        userProgress: 12,
        userStatus: 'COMPLETED',
        cameFromContinue: true,
      );
      final stillWatching = Media(
        id: 102,
        idAnilist: 102,
        mal: false,
        nameRomaji: 'Ongoing Show',
        userPreferredName: 'Ongoing Show',
        anime: Anime(totalEpisodes: 12),
        userProgress: 4,
        userStatus: 'CURRENT',
        cameFromContinue: true,
      );

      final map = <String, List<Media>>{
        'currentAnime': [staleCompleted, stillWatching],
        'favoriteAnime': [staleCompleted],
      };

      TrackSyncManager.instance.reconcileHomeMap(map, isMal: false);
      expect(map['currentAnime']!.map((m) => m.id).toList(), [102]);
      expect(map['favoriteAnime']!.map((m) => m.id).toList(), [101]);

      final malMap = <String, List<Media>>{
        'Watching': [
          Media(
            id: 201,
            mal: true,
            nameRomaji: 'Done MAL',
            userPreferredName: 'Done MAL',
            anime: Anime(totalEpisodes: 12),
            userProgress: 12,
            userStatus: 'completed',
          ),
        ],
      };
      TrackSyncManager.instance.reconcileHomeMap(malMap, isMal: true);
      expect(malMap['Watching'], isEmpty);
    });

    test('MediaSettings.fromJson safely deserializes selectedScanlators and readerSettings', () {
      final origPerAnime = loadData<bool>(PrefName.perAnimePlayerSettings);
      saveData<bool>(PrefName.perAnimePlayerSettings, true);
      try {
        final json = <String, dynamic>{
          'navBarIndex': 1,
          'lastUsedSource': 'Example',
          'viewType': 2,
          'isReverse': true,
          'server': 'HD-1',
          'selectedScanlators': ['Group A', 'Group B'],
          'playerSettings': PlayerSettings().toJson(),
          'readerSettings': ReaderSettings(scrollToNext: false, hidePageNumber: true).toJson(),
        };
        final parsed = MediaSettings.fromJson(jsonDecode(jsonEncode(json)) as Map<String, dynamic>);
        expect(parsed.selectedScanlators, ['Group A', 'Group B']);
        expect(parsed.readerSettings.hidePageNumber, isTrue);
        expect(parsed.readerSettings.scrollToNext, isFalse);
        expect(parsed.navBarIndex, 1);
      } finally {
        saveData<bool>(PrefName.perAnimePlayerSettings, origPerAnime);
      }
    });

    test('ApiCacheManager.set normalizes nested model maps so in-session get() matches disk JSON', () {
      final media = Media(
        id: 777,
        idAnilist: 777,
        mal: false,
        nameRomaji: 'Cache Test Show',
        userPreferredName: 'Cache Test Show',
        anime: Anime(totalEpisodes: 12),
        userProgress: 11,
        userStatus: 'CURRENT',
        cameFromContinue: true,
      );
      ApiCacheManager.instance.set(
        'test_nested_home',
        MediaMapWrapper(mediaMap: {'currentAnime': [media]}).toJson(),
        ttl: const Duration(minutes: 5),
      );
      final cached = ApiCacheManager.instance.get<Map<String, dynamic>>('test_nested_home');
      expect(cached, isNotNull);
      final decoded = MediaMapWrapper.fromJson(cached!).mediaMap;
      expect(decoded['currentAnime']!.single.anime?.totalEpisodes, 12);
      expect(decoded['currentAnime']!.single.userProgress, 11);
    });
  });
}
