import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:weebverse/Api/Anilist/Anilist.dart';
import 'package:weebverse/Api/MyAnimeList/Mal.dart';
import 'package:weebverse/Api/Simkl/Screen/SimklHomeScreen.dart';
import 'package:weebverse/Api/Simkl/Simkl.dart';
import 'package:weebverse/Api/Simkl/SimklMutations.dart';
import 'package:weebverse/Api/Simkl/SimklQueries.dart';
import 'package:weebverse/Api/Simkl/SimklService.dart';
import 'package:weebverse/Api/Simkl/SimklSyncManager.dart';
import 'package:weebverse/DataClass/Anime.dart';
import 'package:weebverse/DataClass/Media.dart';
import 'package:weebverse/Functions/Function.dart';
import 'package:weebverse/Preferences/IsarDataClasses/DefaultPlayerSettings/DefaultPlayerSettings.dart';
import 'package:weebverse/Preferences/PrefManager.dart';
import 'package:weebverse/Screens/Anime/Player/Platform/BaseVideoPlayer.dart';
import 'package:weebverse/Screens/Anime/Player/Player.dart';
import 'package:weebverse/Screens/MediaList/MediaListViewModel.dart';
import 'package:weebverse/Services/ApiCacheManager.dart';
import 'package:weebverse/Services/MediaService.dart';
import 'package:weebverse/Services/ServiceSwitcher.dart';
import 'package:weebverse/Services/TrackSyncManager.dart';
import 'package:weebverse/l10n/app_localizations.dart';
import 'package:weebverse_extension_bridge/Models/Video.dart' as v;
import 'package:weebverse_extension_bridge/weebverse_extension_bridge.dart';

class _FakeServiceProvider extends ChangeNotifier
    implements MediaServiceProvider {
  final MediaService _service = SimklService();

  @override
  MediaService get currentService => _service;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeSource extends Source implements SourceMethods {
  _FakeSource()
      : super(
          id: 'streamplay',
          name: 'StreamPlay',
          baseUrl: 'https://example.com',
          lang: 'en',
          itemType: ItemType.movie,
          managerId: 'cloudstream',
        );

  @override
  Source get source => this;

  SourceMethods get methods => this;

  @override
  Future<Pages> search(String query, int page, List filters) async =>
      Pages(list: const [], hasNextPage: false);

  @override
  Future<DMedia> getDetail(DMedia media) async => media;

  @override
  Future<Pages> getLatestUpdates(int page) async =>
      Pages(list: const [], hasNextPage: false);

  @override
  Future<String?> getNovelContent(DEpisode episode) async => null;

  @override
  Future<List<PageUrl>> getPageList(DEpisode episode) async => const [];

  @override
  Future<Pages> getPopular(int page) async =>
      Pages(list: const [], hasNextPage: false);

  @override
  Future<List<SourcePreference>> getPreference() async => const [];

  @override
  Future<List<Video>> getVideoList(DEpisode episode) async => const [];

  @override
  Stream<List<Video>> getVideoListStream(DEpisode episode) =>
      const Stream.empty();

  @override
  Future<bool> setPreference(SourcePreference pref, value) async => false;

  @override
  void cancelRequest(String token) {}

  @override
  Future<List<dynamic>> getFilterList() async => const [];
}

class _FakeVideoPlayer extends BaseVideoPlayer {
  _FakeVideoPlayer(super.resizeMode, PlayerSettings super.settings);

  int playPauseCalls = 0;
  int seekFastCalls = 0;
  final List<Duration> seekCalls = [];
  final List<(String uri, String lang, bool isUri)> subtitleCalls = [];

  @override
  Future<void> open(
    v.Video video,
    Duration duration, {
    String? episodeNumber,
  }) async {
    currentTime.value = duration;
    maxTime.value = const Duration(minutes: 120);
    isBuffering.value = false;
    isPlaying.value = true;
    isCompleted.value = false;
  }

  @override
  void listenToPlayerStream() {}

  @override
  Widget playerWidget() => const ColoredBox(color: Colors.black);

  @override
  Future<void> play() async {
    isPlaying.value = true;
  }

  @override
  Future<void> pause() async {
    isPlaying.value = false;
  }

  @override
  Future<void> playOrPause() async {
    playPauseCalls++;
    isPlaying.value = !isPlaying.value;
  }

  @override
  Future<void> seek(Duration duration) async {
    seekCalls.add(duration);
    currentTime.value = duration;
  }

  @override
  Future<void> seekFast(Duration duration) async {
    seekFastCalls++;
    currentTime.value = duration;
  }

  @override
  Future<void> setRate(double rate) async {
    currentSpeed.value = rate;
  }

  @override
  Future<void> setVolume(double volume) async {}

  @override
  Future<void> setSubtitle(String subtitleUri, String language, bool isUri) async {
    subtitleCalls.add((subtitleUri, language, isUri));
    currentSubtitleUri.value = subtitleUri;
    currentSubtitleLanguage.value = language;
  }

  @override
  Future<void> resetSubtitle() async {
    currentSubtitleUri.value = null;
    currentSubtitleLanguage.value = null;
    clearSubtitles();
  }

  @override
  Future<void> setAudio(String audioUri, String language, bool isUri) async {}
}

void main() {
  setUpAll(() {
    Get.testMode = true;
  });

  group('BaseVideoPlayer Subtitle Selection & Ordering', () {
    test('selectPreferredExternalSubtitle picks English non-sign track from 120+ mixed tracks', () {
      final tracks = <v.Track>[
        v.Track(file: '1', label: 'Embedded Track 1'), // numeric embedded ID
        v.Track(file: 'https://subs.test/es.vtt', label: 'Spanish'),
        v.Track(file: 'https://subs.test/fr.srt', label: 'French'),
        v.Track(file: 'https://subs.test/en-signs.vtt', label: 'English (Signs & Songs)'),
        for (int i = 0; i < 60; i++)
          v.Track(file: 'https://subs.test/lang_$i.srt', label: 'Language $i'),
        v.Track(file: 'https://subs.test/en-main.vtt', label: 'English [CC]'),
        for (int i = 60; i < 120; i++)
          v.Track(file: 'https://subs.test/extra_$i.srt', label: 'Extra $i'),
      ];

      final picked = BaseVideoPlayer.selectPreferredExternalSubtitle(tracks);
      expect(picked, isNotNull);
      expect(picked!.file, 'https://subs.test/en-main.vtt');

      final sorted = BaseVideoPlayer.sortSubtitlesForDisplay(tracks);
      expect(sorted.length, tracks.length);
      expect(sorted.first.file, 'https://subs.test/en-main.vtt');
      expect(sorted[1].file, 'https://subs.test/en-signs.vtt');
    });

    test('selectPreferredExternalSubtitle falls back to English sign track if only option', () {
      final tracks = <v.Track>[
        v.Track(file: '1', label: 'English'), // embedded, not external URI
        v.Track(file: 'https://subs.test/jp.srt', label: 'Japanese'),
        v.Track(file: 'https://subs.test/signs.ass', label: 'English Signs'),
      ];

      final picked = BaseVideoPlayer.selectPreferredExternalSubtitle(tracks);
      expect(picked?.file, 'https://subs.test/signs.ass');
    });

    test('selectPreferredExternalSubtitle returns null when no English external tracks exist', () {
      final tracks = <v.Track>[
        v.Track(file: '1', label: 'English'), // embedded only
        v.Track(file: 'https://subs.test/de.vtt', label: 'German'),
      ];

      expect(BaseVideoPlayer.selectPreferredExternalSubtitle(tracks), isNull);
    });
  });

  group('MediaPlayer Controls Auto-Fade, Responsiveness & Scrubbing', () {
    late _FakeSource fakeSource;
    late _FakeVideoPlayer fakeEngine;

    setUp(() {
      PrefManager.cache.clear();
      fakeSource = _FakeSource();
      fakeEngine = _FakeVideoPlayer(BoxFit.contain.obs, PlayerSettings());
    });

    tearDown(() {
      PrefManager.cache.clear();
    });

    Widget wrapPlayer(MediaPlayer player) {
      return ChangeNotifierProvider<MediaServiceProvider>.value(
        value: _FakeServiceProvider(),
        child: GetMaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: player,
        ),
      );
    }

    Media buildSimklMovie() => Media(
          id: 9001,
          simkl: true,
          simklType: 'movies',
          format: 'MOVIE',
          name: 'Test Simkl Movie',
          nameRomaji: 'Test Simkl Movie',
          userPreferredName: 'Test Simkl Movie',
          runtimeMinutes: 120,
          anime: Anime(totalEpisodes: 1),
        );

    testWidgets(
      'controls render without GestureDetector conflict, stay responsive, and auto-fade while playing',
      (tester) async {
        final movie = buildSimklMovie();
        final video = v.Video(
          '1080p Server',
          'https://cdn.example.com/movie.m3u8',
          '1080p',
          subtitles: [
            for (int i = 0; i < 40; i++)
              v.Track(file: 'https://subs.test/$i.vtt', label: 'Sub $i'),
            v.Track(file: 'https://subs.test/en.vtt', label: 'English'),
          ],
        );

        await tester.pumpWidget(
          wrapPlayer(
            MediaPlayer(
              media: movie,
              index: 0,
              videos: [video],
              currentEpisode: DEpisode(
                episodeNumber: '1',
                name: 'Test Simkl Movie',
                url: 'https://example.com/movie',
              ),
              source: fakeSource,
              testPlayerController: fakeEngine,
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        final state = tester.state<MediaPlayerState>(find.byType(MediaPlayer));
        expect(state.showControls.value, isTrue);
        expect(state.controlsFullyHidden.value, isFalse);

        // AnimatedOpacity for video overlay reaches full visibility without TickerMode freeze
        expect(find.byIcon(Icons.pause_rounded), findsOneWidget);

        // Wait past controlsAutoHideDuration -> controls auto-fade cleanly!
        await tester.pump(MediaPlayerState.controlsAutoHideDuration + const Duration(milliseconds: 50));
        expect(state.showControls.value, isFalse);

        // Finish 250ms fade animation
        await tester.pump(const Duration(milliseconds: 300));
        expect(state.controlsFullyHidden.value, isTrue);

        // Tap video surface to reveal controls again (wait past double-tap timeout)
        await tester.tapAt(const Offset(100, 100));
        await tester.pump(const Duration(milliseconds: 350));
        expect(state.showControls.value, isTrue);
        expect(state.controlsFullyHidden.value, isFalse);

        await tester.pump(const Duration(milliseconds: 300));

        // Tap Pause button -> responsive and toggles to play icon, pauses auto-hide
        await tester.tap(find.byIcon(Icons.pause_rounded));
        await tester.pump();
        expect(fakeEngine.playPauseCalls, 1);
        expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);

        // While paused, controls do NOT auto-fade away
        await tester.pump(MediaPlayerState.controlsAutoHideDuration + const Duration(seconds: 1));
        expect(state.showControls.value, isTrue);

        // Resume playback -> controls auto-fade after controlsAutoHideDuration
        await tester.tap(find.byIcon(Icons.play_arrow_rounded));
        await tester.pump();
        expect(fakeEngine.isPlaying.value, isTrue);
        await tester.pump(MediaPlayerState.controlsAutoHideDuration + const Duration(milliseconds: 50));
        expect(state.showControls.value, isFalse);
        await tester.pump(const Duration(milliseconds: 300));
        expect(state.controlsFullyHidden.value, isTrue);
      },
    );

    testWidgets(
      'slider drag scrubs locally without spamming seekFast and seeks cleanly on release',
      (tester) async {
        final movie = buildSimklMovie();
        final video = v.Video('720p', 'https://cdn.example.com/m.mp4', '720p');

        await tester.pumpWidget(
          wrapPlayer(
            MediaPlayer(
              media: movie,
              index: 0,
              videos: [video],
              currentEpisode: DEpisode(episodeNumber: '1', name: 'Test Simkl Movie'),
              source: fakeSource,
              testPlayerController: fakeEngine,
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        final sliderFinder = find.byType(Slider);
        expect(sliderFinder, findsOneWidget);

        // Drag slider to middle
        await tester.drag(sliderFinder, const Offset(150, 0));
        await tester.pump();

        expect(fakeEngine.seekFastCalls, 0);
        expect(fakeEngine.seekCalls.length, 1);
      },
    );

    testWidgets(
      'subtitle modal virtualizes 100+ tracks English-first and pauses auto-hide while open',
      (tester) async {
        final movie = buildSimklMovie();
        final video = v.Video(
          '1080p',
          'https://cdn.example.com/m.mp4',
          '1080p',
          subtitles: [
            for (int i = 0; i < 110; i++)
              v.Track(file: 'https://subs.test/sub_$i.vtt', label: 'Foreign $i'),
            v.Track(file: 'https://subs.test/en.vtt', label: 'English'),
          ],
        );

        await tester.pumpWidget(
          wrapPlayer(
            MediaPlayer(
              media: movie,
              index: 0,
              videos: [video],
              currentEpisode: DEpisode(episodeNumber: '1', name: 'Test Simkl Movie'),
              source: fakeSource,
              testPlayerController: fakeEngine,
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        final state = tester.state<MediaPlayerState>(find.byType(MediaPlayer));
        await tester.tap(find.byIcon(Icons.subtitles_rounded));
        await tester.pumpAndSettle();

        expect(find.text('Off (Disable Subtitles)'), findsOneWidget);
        expect(find.text('English'), findsOneWidget);
        expect(find.byType(ListView), findsOneWidget);

        // Even while waiting longer than auto-hide duration, controls stay active while modal is open
        await tester.pump(MediaPlayerState.controlsAutoHideDuration + const Duration(seconds: 1));
        expect(state.showControls.value, isTrue);

        // Tap English subtitle -> selects it and resumes playback & auto-hide timer
        await tester.tap(find.text('English'));
        await tester.pumpAndSettle();
        expect(fakeEngine.subtitleCalls.last.$1, 'https://subs.test/en.vtt');

        await tester.pump(MediaPlayerState.controlsAutoHideDuration + const Duration(milliseconds: 50));
        expect(state.showControls.value, isFalse);
      },
    );
  });

  group('SimklSyncManager Seamless Tracking & Isolation', () {
    late String prevSimklToken;
    late String prevAlToken;
    late String prevMalToken;
    late int prevMoviesWatched;
    late int? prevEpisodesWatched;
    late dynamic prevMutations;

    setUp(() {
      prevSimklToken = Simkl.token.value;
      prevAlToken = Anilist.token.value;
      prevMalToken = Mal.token.value;
      prevMoviesWatched = Simkl.moviesWatched.value;
      prevEpisodesWatched = Simkl.episodesWatched;
      prevMutations = Simkl.mutations;

      PrefManager.cache.clear();
      ApiCacheManager.instance.clear();
      SimklSyncManager.instance.clear();
      TrackSyncManager.instance.clearRecentOverrides();
      Simkl.token.value = 'test_simkl_token';
      Simkl.moviesWatched.value = 10;
      Simkl.chapterRead = 10;
      Simkl.episodesWatched = 25;
      Anilist.token.value = 'al_untouched';
      Mal.token.value = 'mal_untouched';
    });

    tearDown(() {
      Simkl.token.value = prevSimklToken;
      Anilist.token.value = prevAlToken;
      Mal.token.value = prevMalToken;
      Simkl.moviesWatched.value = prevMoviesWatched;
      Simkl.episodesWatched = prevEpisodesWatched;
      Simkl.mutations = prevMutations;

      PrefManager.cache.clear();
      ApiCacheManager.instance.clear();
      SimklSyncManager.instance.clear();
      Get.delete<SimklHomeScreen>(tag: 'SimklHomeScreen', force: true);
      Get.delete<MediaListViewModel>(tag: 'Simkl_anime', force: true);
      Get.delete<MediaListViewModel>(tag: 'Simkl_manga', force: true);
    });

    test('SimklHomeScreen exposes matching Episodes/Movies stat labels and parseStatsCounts ignores total_mins', () {
      final home = SimklHomeScreen(Simkl);
      expect(home.firstInfoString, 'Episodes Watched');
      expect(home.secondInfoString, 'Movies Watched');

      final parsed = SimklQueries.parseStatsCounts({
        'total_mins': 99999,
        'movies': {
          'total_mins': 4500,
          'completed': {'count': 14, 'mins': 1680},
        },
        'tv': {
          'total_mins': 5400,
          'watching': {'count': 3, 'watched_episodes_count': 42},
          'completed': {'count': 8, 'watched_episodes_count': 120},
        },
      });
      expect(parsed.movies, 14);
      expect(parsed.episodes, 162);

      final directTv = SimklQueries.parseStatsCounts({
        'movies': {'watched_count': 5},
        'tv': {'watched_episodes': 33},
      });
      expect(directTv.movies, 5);
      expect(directTv.episodes, 33);
    });

    test('syncProgress on Simkl movie optimistically updates Home, ListVM, stats, cache, and detail trigger', () async {
      final requests = <String>[];
      Simkl.mutations = SimklMutations(
        client: MockClient((req) async {
          requests.add(req.url.path);
          return http.Response('{"added":{"movies":1}}', 200);
        }),
      );

      final home = Get.put(
        SimklHomeScreen(Simkl)..initialLoad = true,
        tag: 'SimklHomeScreen',
      );
      final movie = Media(
        id: 4455,
        simkl: true,
        simklType: 'movies',
        format: 'MOVIE',
        name: 'Interstellar',
        nameRomaji: 'Interstellar',
        userPreferredName: 'Interstellar',
        userStatus: 'PLANNING',
        anime: Anime(totalEpisodes: 1),
      );
      home.plannedMovies.value = [movie];
      home.watchingMovies.value = [];

      final vm = Get.put(MediaListViewModel(), tag: 'Simkl_anime');
      vm.mediaList.value = {
        'PLANNING': [movie],
        'COMPLETED': <Media>[],
      };

      ApiCacheManager.instance.set('simkl_home_page', {'stale': true});
      ApiCacheManager.instance.set('simkl_user_medialist_movies_0', {'stale': true});

      var detailTriggered = 0;
      final detailRx = Refresh.getOrPut(movie.id, false);
      final worker = ever<bool>(detailRx, (v) {
        if (v) detailTriggered++;
      });

      final initialStatsVersion = Simkl.statsVersion.value;

      try {
        final ok = await SimklSyncManager.instance.syncProgress(
          media: movie,
          episode: DEpisode(episodeNumber: '1', name: 'Interstellar'),
        );

        expect(ok, isTrue);
        expect(requests, ['/sync/history']);
        expect(movie.userStatus, 'COMPLETED');
        expect(movie.userProgress, 1);

        expect(home.plannedMovies.value, isEmpty);
        expect(home.watchingMovies.value, isEmpty);
        expect(vm.mediaList.value!['PLANNING'], isEmpty);
        expect(vm.mediaList.value!['COMPLETED']!.map((m) => m.id), [4455]);

        expect(Simkl.moviesWatched.value, 11);
        expect(Simkl.chapterRead, 11);
        expect(Simkl.statsVersion.value, greaterThan(initialStatsVersion));

        final homeCache = ApiCacheManager.instance.get<Map<String, dynamic>>('simkl_home_page');
        expect(homeCache, isNotNull);
        expect(homeCache!['plannedMovies'], isEmpty);
        expect(homeCache['watchingMovies'], isEmpty);
        expect(
          ApiCacheManager.instance.get('simkl_user_medialist_movies_0'),
          isNull,
        );
        expect(detailTriggered, greaterThanOrEqualTo(1));

        // Isolation: TrackSyncManager has zero entries for this movie
        expect(TrackSyncManager.instance.getRecentProgress(4455), isNull);
      } finally {
        worker.dispose();
        Refresh.activity.remove(movie.id);
      }
    });

    test('syncProgress on Simkl series moves Planned -> top of Watching, tracks S/E, deduplicates, and resists stale cache', () async {
      var postCount = 0;
      late Map<String, dynamic> lastBody;
      Simkl.mutations = SimklMutations(
        client: MockClient((req) async {
          postCount++;
          lastBody = jsonDecode(req.body) as Map<String, dynamic>;
          return http.Response('{"added":{"shows":1}}', 200);
        }),
      );

      final home = Get.put(
        SimklHomeScreen(Simkl)..initialLoad = true,
        tag: 'SimklHomeScreen',
      );
      final otherShow = Media(
        id: 111,
        simkl: true,
        simklType: 'shows',
        format: 'TV',
        nameRomaji: 'Other Show',
        userPreferredName: 'Other Show',
        userStatus: 'CURRENT',
        userSeason: 1,
        userProgress: 2,
      );
      final targetShow = Media(
        id: 7788,
        simkl: true,
        simklType: 'shows',
        format: 'TV',
        status: 'RELEASING',
        nameRomaji: 'Severance',
        userPreferredName: 'Severance',
        userStatus: 'PLANNING',
        anime: Anime(totalEpisodes: 19),
      );
      home.watchingSeries.value = [otherShow];
      home.plannedSeries.value = [targetShow];

      final ep = DEpisode(episodeNumber: '3', season: '2', name: 'Who Is Alive?');
      final ok = await SimklSyncManager.instance.syncProgress(
        media: targetShow,
        episode: ep,
      );

      expect(ok, isTrue);
      expect(postCount, 1);
      expect(lastBody['shows'][0]['seasons'][0]['number'], 2);
      expect(lastBody['shows'][0]['seasons'][0]['episodes'][0]['number'], 3);

      expect(targetShow.userStatus, 'CURRENT');
      expect(targetShow.userSeason, 2);
      expect(targetShow.userProgress, 3);
      expect(targetShow.simklWatchedEpisodes, ['S2E3']);

      expect(home.plannedSeries.value, isEmpty);
      expect(home.watchingSeries.value!.first.id, 7788);
      expect(Simkl.episodesWatched, 26);

      // Duplicate rapid sync within 15s window should not hit network again
      final okDup = await SimklSyncManager.instance.syncProgress(
        media: targetShow,
        episode: ep,
      );
      expect(okDup, isTrue);
      expect(postCount, 1);

      // Stale cached copy of the same show gets overlaid cleanly
      final staleCopy = Media(
        id: 7788,
        simkl: true,
        simklType: 'shows',
        format: 'TV',
        nameRomaji: 'Severance',
        userPreferredName: 'Severance',
        userStatus: 'PLANNING',
        userSeason: 1,
        userProgress: 0,
      );
      SimklSyncManager.instance.applyToMedia(staleCopy);
      expect(staleCopy.userStatus, 'CURRENT');
      expect(staleCopy.userSeason, 2);
      expect(staleCopy.userProgress, 3);
      expect(staleCopy.isEpisodeWatched(ep), isTrue);
    });

    test('syncProgress rolls back optimistic updates cleanly if Simkl API fails', () async {
      Simkl.mutations = SimklMutations(
        client: MockClient((_) async => http.Response('Internal Error', 400)),
      );

      final home = Get.put(
        SimklHomeScreen(Simkl)..initialLoad = true,
        tag: 'SimklHomeScreen',
      );
      final show = Media(
        id: 8899,
        simkl: true,
        simklType: 'shows',
        format: 'TV',
        nameRomaji: 'Rollback Show',
        userPreferredName: 'Rollback Show',
        userStatus: 'PLANNING',
        userProgress: 0,
      );
      home.plannedSeries.value = [show];
      home.watchingSeries.value = [];

      final ok = await SimklSyncManager.instance.syncProgress(
        media: show,
        episode: DEpisode(episodeNumber: '1', season: '1', name: 'Pilot'),
      );

      expect(ok, isFalse);
      expect(show.userStatus, 'PLANNING');
      expect(show.userProgress, 0);
      expect(home.plannedSeries.value!.map((m) => m.id), [8899]);
      expect(home.watchingSeries.value, isEmpty);
      expect(Simkl.episodesWatched, 25);
    });

    test('TrackSyncManager ignores Simkl media strictly', () async {
      final simklShow = Media(
        id: 9900,
        simkl: true,
        simklType: 'shows',
        format: 'TV',
        nameRomaji: 'Simkl Only',
        userPreferredName: 'Simkl Only',
        anime: Anime(totalEpisodes: 10),
      );
      final res = await TrackSyncManager.instance.syncProgress(
        media: simklShow,
        episodeOrChapterNumber: '2',
      );
      expect(res, isTrue);
      expect(TrackSyncManager.instance.getRecentProgress(9900), isNull);
    });
  });
}
