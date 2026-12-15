import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';
import 'package:weebverse/Adaptor/Media/MediaExpandedViewHolder.dart';
import 'package:weebverse/Api/Simkl/SimklService.dart';
import 'package:weebverse/DataClass/Anime.dart';
import 'package:weebverse/DataClass/Media.dart';
import 'package:weebverse/Preferences/PrefManager.dart';
import 'package:weebverse/Screens/Detail/Tabs/Watch/Anime/AnimeParser.dart';
import 'package:weebverse/Screens/Detail/Tabs/Watch/Anime/AnimeWatchScreen.dart';
import 'package:weebverse/Screens/Detail/Tabs/Watch/Anime/Widget/ContinueCard.dart';
import 'package:weebverse/Services/MediaService.dart';
import 'package:weebverse/Services/ServiceSwitcher.dart';
import 'package:weebverse/Theme/ThemeProvider.dart';
import 'package:weebverse/Widgets/LoadSvg.dart';
import 'package:weebverse/l10n/app_localizations.dart';
import 'package:weebverse_extension_bridge/Extensions/DownloadablePlugin.dart';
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

class _FakeServiceProvider extends ChangeNotifier
    implements MediaServiceProvider {
  final MediaService _service = SimklService();

  @override
  MediaService get currentService => _service;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeMovieSource extends Source implements SourceMethods {
  final Future<DMedia> Function(DMedia media) onGetDetail;

  _FakeMovieSource(String name, this.onGetDetail)
      : super(
          id: name.toLowerCase(),
          name: name,
          baseUrl: 'https://example.com',
          lang: 'en',
          itemType: ItemType.movie,
          managerId: 'cloudstream',
        );

  @override
  Source get source => this;

  SourceMethods get methods => this;

  @override
  Future<Pages> search(String query, int page, List filters) async => Pages(
        list: [
          DMedia(
            title: query,
            url: 'https://example.com/item/1',
            isMovie: true,
          ),
        ],
        hasNextPage: false,
      );

  @override
  Future<DMedia> getDetail(DMedia media) => onGetDetail(media);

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

class _FakeDownloadablePlugin extends DownloadablePlugin {
  @override
  String get name => 'CloudStream';

  @override
  String get fileName => 'cloudstream.jar';

  @override
  bool get isBuiltIn => true;

  @override
  Future<bool> isInstalled() async => true;

  Future<bool> isAvailableInRepo() async => false;
}

class _FakeCloudStreamExtension extends Extension {
  _FakeCloudStreamExtension(List<Source> initialMovieSources) {
    state(ItemType.movie).installed.value = initialMovieSources;
  }

  final DownloadablePlugin _plugin = _FakeDownloadablePlugin();

  @override
  String get id => 'cloudstream';

  @override
  String get name => 'CloudStream';

  @override
  String get icon =>
      'packages/weebverse_extension_bridge/assets/images/cloudstream.png';

  @override
  bool get supportsMovie => true;

  @override
  DownloadablePlugin get plugin => _plugin;

  @override
  (Type, SourceMethods Function(Source)) get sourceMethodFactories =>
      (Source, (s) => s.methods);

  @override
  Future<bool> onInitialize() async => true;

  @override
  Future<void> fetchInstalledMovieExtensions() async {
    await super.fetchInstalledMovieExtensions();
  }

  @override
  Future<void> fetchInstalledAnimeExtensions() async {
    await super.fetchInstalledAnimeExtensions();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeExtensionManager extends GetxController implements ExtensionManager {
  final Extension _movieExt;

  _FakeExtensionManager(this._movieExt);

  @override
  List<Extension> get managers => [_movieExt];

  @override
  final RxMap<ItemType, Extension> current = <ItemType, Extension>{}.obs;

  @override
  Extension operator [](ItemType type) => current[type] ?? _movieExt;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Widget _wrapTestApp(Widget child) {
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<ThemeNotifier>.value(value: _FakeThemeNotifier()),
      ChangeNotifierProvider<MediaServiceProvider>.value(
        value: _FakeServiceProvider(),
      ),
    ],
    child: GetMaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: const Locale('en'),
      home: Scaffold(body: SingleChildScrollView(child: child)),
    ),
  );
}

void main() {
  setUp(() {
    Get.testMode = true;
    PrefManager.cache.clear();
  });

  tearDown(() {
    PrefManager.cache.clear();
    Get.reset();
  });

  group('Simkl Watch, GetX Obx & Logo Stability', () {
    testWidgets(
      'AnimeWatchScreen renders Simkl Movie without GetX Obx error and shows Watch Movie',
      (tester) async {
        final fakeSource = _FakeMovieSource(
          'StreamPlay',
          (media) async => DMedia(
            title: 'The Odyssey',
            url: media.url,
            isMovie: true,
            episodes: [
              DEpisode(
                name: 'The Odyssey',
                url: 'https://example.com/movie/1/watch',
                episodeNumber: '1',
                runTime: 173,
              ),
            ],
          ),
        );

        final ext = _FakeCloudStreamExtension([fakeSource]);
        final manager = _FakeExtensionManager(ext);
        manager.current[ItemType.movie] = ext;
        Get.put<ExtensionManager>(manager);

        final movie = Media(
          id: 900123,
          simkl: true,
          simklType: 'movies',
          format: 'MOVIE',
          certification: 'R',
          runtimeMinutes: 173,
          name: 'The Odyssey',
          nameRomaji: 'The Odyssey',
          userPreferredName: 'The Odyssey',
          anime: Anime(totalEpisodes: 1),
        );

        await tester.pumpWidget(
          _wrapTestApp(AnimeWatchScreen(mediaData: movie)),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('Watch Movie'), findsOneWidget);
        expect(find.text('The Odyssey'), findsOneWidget);

        Get.delete<AnimeParser>(tag: 'simkl_900123', force: true);
      },
    );

    testWidgets(
      'AnimeWatchScreen renders Simkl TV show with season selector and ContinueCard progress key without GetX error',
      (tester) async {
        final fakeSource = _FakeMovieSource(
          'StreamPlay',
          (media) async => DMedia(
            title: 'Test Series',
            url: media.url,
            isMovie: false,
            episodes: [
              DEpisode(
                name: 'Pilot',
                url: 'https://example.com/s1e1',
                episodeNumber: '1',
                season: '1',
              ),
              DEpisode(
                name: 'Season 2 Premiere',
                url: 'https://example.com/s2e1',
                episodeNumber: '1',
                season: '2',
              ),
              DEpisode(
                name: 'Season 2 Ep 4',
                url: 'https://example.com/s2e4',
                episodeNumber: '4',
                season: '2',
              ),
            ],
          ),
        );

        final ext = _FakeCloudStreamExtension([fakeSource]);
        final manager = _FakeExtensionManager(ext);
        manager.current[ItemType.movie] = ext;
        Get.put<ExtensionManager>(manager);

        final show = Media(
          id: 900456,
          simkl: true,
          simklType: 'shows',
          format: 'TV',
          name: 'Test Series',
          nameRomaji: 'Test Series',
          userPreferredName: 'Test Series',
          userProgress: 3,
          userSeason: 2,
          simklWatchedEpisodes: const ['S2E1'],
          anime: Anime(totalEpisodes: 20),
        );

        await tester.pumpWidget(
          _wrapTestApp(AnimeWatchScreen(mediaData: show)),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('Season 2'), findsWidgets);
        expect(find.byType(ContinueCard), findsOneWidget);

        Get.delete<AnimeParser>(tag: 'simkl_900456', force: true);
      },
    );

    testWidgets('MediaExpandedViewHolder renders without GetX Obx error', (
      tester,
    ) async {
      final media = Media(
        id: 42,
        name: 'Frieren',
        nameRomaji: 'Sousou no Frieren',
        userPreferredName: 'Frieren',
        meanScore: 91,
        status: 'RELEASING',
        anime: Anime(totalEpisodes: 28),
      );

      await tester.pumpWidget(
        _wrapTestApp(
          SizedBox(
            width: 250,
            child: MediaExpandedViewHolder(
              mediaInfo: media,
              tag: 'expanded_test_42',
            ),
          ),
        ),
      );
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(find.text('Frieren'), findsOneWidget);
    });

    testWidgets('ContinueCard uses Media.episodeProgressKey for Simkl shows', (
      tester,
    ) async {
      final show = Media(
        id: 777,
        simkl: true,
        simklType: 'shows',
        format: 'TV',
        userProgress: 3,
        userSeason: 2,
        name: 'Severance',
        nameRomaji: 'Severance',
        userPreferredName: 'Severance',
      );
      final ep = DEpisode(
        name: 'The You You Are',
        episodeNumber: '4',
        season: '2',
        url: 'https://example.com/s2e4',
      );
      final keyPrefix =
          '${show.id}-${show.episodeProgressKey(ep)}-${SimklService().getName}';
      PrefManager.cache['$keyPrefix-current'] = 120;
      PrefManager.cache['$keyPrefix-max'] = 240;

      await tester.pumpWidget(
        _wrapTestApp(
          ContinueCard(
            mediaData: show,
            episode: ep,
            source: _FakeMovieSource('StreamPlay', (m) async => m),
          ),
        ),
      );
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(find.textContaining('S2 E4'), findsOneWidget);
      expect(find.byType(FractionallySizedBox), findsOneWidget);
      final frac = tester.widget<FractionallySizedBox>(
        find.byType(FractionallySizedBox),
      );
      expect(frac.widthFactor, closeTo(0.5, 0.01));
    });

    test('Media.episodeProgressKey handles Simkl movies and seasons accurately', () {
      final movie = Media(
        id: 1,
        simkl: true,
        simklType: 'movies',
        format: 'MOVIE',
        nameRomaji: 'Example Movie',
        userPreferredName: 'Example Movie',
      );
      final show = Media(
        id: 2,
        simkl: true,
        simklType: 'shows',
        format: 'TV',
        nameRomaji: 'Example Show',
        userPreferredName: 'Example Show',
      );
      final ep = DEpisode(episodeNumber: '4', season: '2');
      expect(movie.episodeProgressKey(ep), 'movie');
      expect(show.episodeProgressKey(ep), 'S2E4');
    });

    testWidgets('Official Simkl SVG renders cleanly without background rect', (
      tester,
    ) async {
      final svgText = File('assets/svg/simkl.svg').readAsStringSync();
      expect(svgText, isNot(contains('<rect')));
      expect(svgText, contains('viewBox="0 0 1536 1536"'));
      expect(svgText, contains('M205.8,970.3'));

      await tester.pumpWidget(
        _wrapTestApp(
          Center(
            child: loadSvg(
              'assets/svg/simkl.svg',
              width: 38,
              height: 38,
              color: Colors.white,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byType(SvgPicture), findsOneWidget);
    });
  });
}
