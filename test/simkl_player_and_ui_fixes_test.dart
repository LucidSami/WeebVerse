import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:weebverse/Adaptor/Episode/EpisodeGridViewHolder.dart';
import 'package:weebverse/Adaptor/Episode/EpisodeListViewHolder.dart';
import 'package:weebverse/Api/Simkl/Simkl.dart';
import 'package:weebverse/Api/Simkl/SimklService.dart';
import 'package:weebverse/Api/Simkl/SimklSyncManager.dart';
import 'package:weebverse/DataClass/Anime.dart';
import 'package:weebverse/DataClass/Media.dart';
import 'package:weebverse/Preferences/PrefManager.dart';
import 'package:weebverse/Screens/Anime/Player/PlayerController.dart';
import 'package:weebverse/Services/MediaService.dart';
import 'package:weebverse/Services/ServiceSwitcher.dart';
import 'package:weebverse/Theme/ThemeProvider.dart';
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

void main() {
  setUp(() {
    PrefManager.cache.clear();
    SimklSyncManager.instance.clear();
    Simkl.token.value = '';
  });

  tearDown(() {
    PrefManager.cache.clear();
    SimklSyncManager.instance.clear();
    Simkl.token.value = '';
  });

  group('DEpisode.formatRating & parsing', () {
    test('normalizes float noise, ignores invalid/zero ratings, preserves valid strings', () {
      expect(DEpisode.formatRating('7.7999997'), '7.8');
      expect(DEpisode.formatRating('9.700001'), '9.7');
      expect(DEpisode.formatRating('8.3'), '8.3');
      expect(DEpisode.formatRating('8'), '8.0');
      expect(DEpisode.formatRating('0.0'), isNull);
      expect(DEpisode.formatRating('0'), isNull);
      expect(DEpisode.formatRating('null'), isNull);
      expect(DEpisode.formatRating('NaN'), isNull);
      expect(DEpisode.formatRating('   '), isNull);
      expect(DEpisode.formatRating(null), isNull);
    });

    test('DEpisode.fromCs and fromJson format noisy float ratings automatically', () {
      final fromCs = DEpisode.fromCs({
        'name': 'Pilot',
        'url': 'https://example.com/ep1',
        'episodeNumber': 1.0,
        'rating': '7.7999997',
      });
      expect(fromCs.rating, '7.8');

      final fromJson = DEpisode.fromJson({
        'name': "Cat's in the Bag...",
        'url': 'https://example.com/ep2',
        'episodeNumber': 2,
        'rating': '9.700001',
      });
      expect(fromJson.rating, '9.7');
    });
  });

  group('Episode cards UI overflow & formatting', () {
    testWidgets('EpisodeListView renders formatted rating and date at narrow 320px width without overflow', (tester) async {
      final themeNotifier = ThemeNotifier();
      final media = Media(
        id: 1695,
        simkl: true,
        simklType: 'shows',
        format: 'TV',
        name: 'Breaking Bad',
        nameRomaji: 'Breaking Bad',
        userPreferredName: 'Breaking Bad',
      );
      final episode = DEpisode(
        episodeNumber: '1',
        season: '1',
        name: 'Pilot',
        rating: '7.7999997',
        dateUpload: '2008-01-20',
        filler: true,
      );

      final errors = <FlutterErrorDetails>[];
      final originalOnError = FlutterError.onError;
      FlutterError.onError = (details) {
        errors.add(details);
      };

      try {
        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider<ThemeNotifier>.value(value: themeNotifier),
              ChangeNotifierProvider<MediaServiceProvider>.value(
                value: _FakeServiceProvider(),
              ),
            ],
            child: MaterialApp(
              home: Scaffold(
                body: SizedBox(
                  width: 320,
                  child: SingleChildScrollView(
                    child: EpisodeListView(
                      episode: episode,
                      mediaData: media,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(errors, isEmpty);
        expect(find.text('7.8'), findsOneWidget);
        expect(find.text('7.7999997'), findsNothing);
        expect(find.text('2008-01-20'), findsOneWidget);
        expect(find.text('Filler'), findsOneWidget);
      } finally {
        FlutterError.onError = originalOnError;
      }
    });

    testWidgets('EpisodeCardView renders formatted rating without raw float noise', (tester) async {
      final themeNotifier = ThemeNotifier();
      final media = Media(
        id: 1695,
        simkl: true,
        simklType: 'shows',
        format: 'TV',
        name: 'Breaking Bad',
        nameRomaji: 'Breaking Bad',
        userPreferredName: 'Breaking Bad',
      );
      final episode = DEpisode(
        episodeNumber: '2',
        season: '1',
        name: "Cat's in the Bag...",
        rating: '9.700001',
      );

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<ThemeNotifier>.value(value: themeNotifier),
            ChangeNotifierProvider<MediaServiceProvider>.value(
              value: _FakeServiceProvider(),
            ),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 220,
                height: 160,
                child: EpisodeCardView(
                  episode: episode,
                  mediaData: media,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('9.7'), findsOneWidget);
      expect(find.text('9.700001'), findsNothing);
    });
  });

  group('Movie player top bar & logged-out Simkl playback safety', () {
    test('resolvePlayerSubtitleText displays server quality or runtime for Simkl movies instead of duplicating title', () {
      final movie = Media(
        id: 5511,
        simkl: true,
        simklType: 'movies',
        format: 'MOVIE',
        name: 'How to Rob a Bank',
        nameRomaji: 'How to Rob a Bank',
        userPreferredName: 'How to Rob a Bank',
        runtimeMinutes: 102,
      );

      final serverVideo = v.Video(
        'Server 1 • 1080p',
        'https://cdn.example.com/movie.m3u8',
        '1080p',
      );
      expect(resolvePlayerSubtitleText(movie, serverVideo), 'Server 1 • 1080p');

      final titleMatchingServer = v.Video(
        'How to Rob a Bank',
        'https://cdn.example.com/movie.m3u8',
        '1080p',
      );
      expect(resolvePlayerSubtitleText(movie, titleMatchingServer), 'Movie • 102m');

      final show = Media(
        id: 1695,
        simkl: true,
        simklType: 'shows',
        format: 'TV',
        name: 'Breaking Bad',
        nameRomaji: 'Breaking Bad',
        userPreferredName: 'Breaking Bad',
      );
      expect(resolvePlayerSubtitleText(show, serverVideo), 'Breaking Bad');
    });

    test('logged-out Simkl syncProgress returns cleanly without throwing or mutating logged-out state', () async {
      Simkl.token.value = '';
      final movie = Media(
        id: 5511,
        simkl: true,
        simklType: 'movies',
        format: 'MOVIE',
        name: 'How to Rob a Bank',
        nameRomaji: 'How to Rob a Bank',
        userPreferredName: 'How to Rob a Bank',
        anime: Anime(totalEpisodes: 1),
      );
      final ep = DEpisode(
        episodeNumber: '1',
        name: 'How to Rob a Bank',
        url: 'https://example.com/movie',
      );

      final ok = await SimklSyncManager.instance.syncProgress(
        media: movie,
        episode: ep,
      );
      expect(ok, isFalse);
      expect(movie.userProgress, isNull);
    });
  });
}
