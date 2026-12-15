import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:weebverse/Api/Simkl/SimklQueries.dart';
import 'package:weebverse/Api/Simkl/SimklStrings.dart';
import 'package:weebverse/DataClass/Anime.dart';
import 'package:weebverse/DataClass/Media.dart';
import 'package:weebverse/Screens/Detail/Tabs/Watch/BaseParser.dart';
import 'package:weebverse/Services/TrackSyncManager.dart';
import 'package:weebverse_extension_bridge/Services/Aniyomi/AniyomiAndroid/AniyomiExtensions.dart';
import 'package:weebverse_extension_bridge/Services/Aniyomi/AniyomiDesktop/AniyomiDesktopExtensions.dart';
import 'package:weebverse_extension_bridge/Services/CloudStream/CloudStreamAndroid/CloudStreamExtensions.dart';
import 'package:weebverse_extension_bridge/Services/CloudStream/CloudStreamAndroid/Models/CloudStreamSource.dart';
import 'package:weebverse_extension_bridge/Services/CloudStream/CloudStreamDesktop/CloudStreamDesktopExtensions.dart';
import 'package:weebverse_extension_bridge/Services/LnReader/LnReaderExtensions.dart';
import 'package:weebverse_extension_bridge/Services/Mangayomi/MangayomiExtensions.dart';
import 'package:weebverse_extension_bridge/weebverse_extension_bridge.dart';

void main() {
  setUpAll(() {
    Get.testMode = true;
  });

  group('ItemType.movie & CloudStream Model Isolation', () {
    test('ItemType preserves existing indices and adds movie at index 3', () {
      expect(ItemType.manga.index, 0);
      expect(ItemType.anime.index, 1);
      expect(ItemType.novel.index, 2);
      expect(ItemType.movie.index, 3);
      expect(ItemType.movie.toString(), 'Movies & TV');
    });

    test('Source and CSource roundtrip tvTypes, sourcePlugin, and ItemType.movie', () {
      final src = CSource(
        id: 'flixhq',
        name: 'FlixHQ',
        lang: 'en',
        itemType: ItemType.movie,
        tvTypes: ['Movie', 'TvSeries'],
        sourcePlugin: '/data/user/0/app/files/cloudstream_plugins/movie/FlixHQ.cs3',
        supportsPopular: true,
        supportsLatest: true,
        internalName: 'FlixHQ',
        pluginUrl: 'https://example.com/FlixHQ.cs3',
        hasSettings: true,
      );

      final json = src.toJson();
      final decoded = CSource.fromJson(json);

      expect(decoded.itemType, ItemType.movie);
      expect(decoded.tvTypes, ['MOVIE', 'TVSERIES']);
      expect(decoded.sourcePlugin, src.sourcePlugin);
      expect(decoded.supportsPopular, true);
      expect(decoded.supportsLatest, true);
      expect(decoded.hasSettings, true);
    });

    test('parseExtensions preserves ItemType.movie and tvTypes separately from anime', () {
      const repoBody = '''
      [
        {
          "name": "CineStream",
          "internalName": "CineStream",
          "url": "https://example.com/CineStream.cs3",
          "language": "en",
          "tvTypes": ["Movie", "TvSeries"],
          "version": 12,
          "status": 1
        }
      ]
      ''';

      final movieSources = CloudStreamExtensions.parseExtensions(
        (repoBody, 'https://example.com/movies.json', ItemType.movie),
      );
      final animeSources = CloudStreamExtensions.parseExtensions(
        (repoBody, 'https://example.com/anime.json', ItemType.anime),
      );

      expect(movieSources.single.itemType, ItemType.movie);
      expect(movieSources.single.tvTypes, ['MOVIE', 'TVSERIES']);
      expect(animeSources.single.itemType, ItemType.anime);
    });

    test('Aniyomi, Mangayomi, LnReader do not advertise movie support; CloudStream does', () {
      final aniyomi = AniyomiExtensions();
      final aniyomiDesktop = AniyomiDesktopExtensions();
      final mangayomi = MangayomiExtensions();
      final lnreader = LnReaderExtensions();
      final csAndroid = CloudStreamExtensions();
      final csDesktop = CloudStreamDesktopExtensions();

      expect(aniyomi.supports(ItemType.movie), isFalse);
      expect(aniyomiDesktop.supports(ItemType.movie), isFalse);
      expect(mangayomi.supports(ItemType.movie), isFalse);
      expect(lnreader.supports(ItemType.movie), isFalse);

      expect(csAndroid.supports(ItemType.movie), isTrue);
      expect(csDesktop.supports(ItemType.movie), isTrue);
    });

    test('DMedia.fromCs preserves JSON episode URLs and reverses per-season cleanly', () {
      const linkJson = '{"id":"123","type":"tv"}';
      final parsed = DMedia.fromCs({
        'title': 'Example Series',
        'url': 'https://example.com/series',
        'isMovie': false,
        'tvType': 'TvSeries',
        'year': 2024,
        'episodes': [
          {'name': 'S2E2', 'episode': 2, 'season': 2, 'dataUrl': linkJson},
          {'name': 'S2E1', 'episode': 1, 'season': 2, 'dataUrl': linkJson},
          {'name': 'S1E2', 'episode': 2, 'season': 1, 'dataUrl': linkJson},
          {'name': 'S1E1', 'episode': 1, 'season': 1, 'dataUrl': linkJson},
        ],
      });

      expect(parsed.isMovie, isFalse);
      expect(parsed.tvType, 'TvSeries');
      expect(parsed.year, 2024);
      final eps = parsed.episodes!;
      expect(eps.length, 4);
      // Verify JSON URL was NOT mutated with injected "title"
      expect(eps.first.url, linkJson);
      // Verify seasons ordered S1E1, S1E2, S2E1, S2E2 without renumbering
      expect(
        eps.map((e) => 'S${e.season}E${e.episodeNumber}').toList(),
        ['S1E1', 'S1E2', 'S2E1', 'S2E2'],
      );
    });

    test('DEpisode.fromCs keeps season out of scanlator and parses runTime', () {
      final ep = DEpisode.fromCs({
        'name': 'Pilot',
        'episode': 1,
        'season': 1,
        'runTime': 52,
        'dataUrl': 'https://example.com/ep1',
      });

      expect(ep.season, '1');
      expect(ep.scanlator, isNull);
      expect(ep.runTime, 52);
    });
  });

  group('SIMKL Isolation, Parsing & Multi-Season Helpers', () {
    test('SimklStrings status mapping and URL helpers work accurately', () {
      expect(SimklStrings.toSimklStatus('CURRENT'), 'watching');
      expect(SimklStrings.toSimklStatus('PLANNING'), 'plantowatch');
      expect(SimklStrings.toSimklStatus('COMPLETED'), 'completed');
      expect(SimklStrings.toSimklStatus('PAUSED'), 'hold');
      expect(SimklStrings.toSimklStatus('DROPPED'), 'dropped');

      expect(SimklStrings.fromSimklStatus('watching'), 'CURRENT');
      expect(SimklStrings.fromSimklStatus('plantowatch'), 'PLANNING');
      expect(SimklStrings.fromSimklStatus('completed'), 'COMPLETED');
      expect(SimklStrings.fromSimklStatus('hold'), 'PAUSED');
      expect(SimklStrings.fromSimklStatus('dropped'), 'DROPPED');

      expect(
        SimklStrings.posterUrl('abc123'),
        'https://simkl.in/posters/abc123_m.webp',
      );
      expect(
        SimklStrings.fanartUrl('fan99'),
        'https://simkl.in/fanart/fan99_mobile.jpg',
      );
    });

    test('SimklQueries.parseSimklMedia parses dual Simkl/IMDb ratings and user seasons', () {
      final showJson = {
        'status': 'watching',
        'user_rating': 9,
        'show': {
          'title': 'Severance',
          'year': 2022,
          'poster': '12/123',
          'fanart': '99/999',
          'overview': 'Workplace thriller',
          'network': 'Apple TV+',
          'certification': 'TV-MA',
          'runtime': 50,
          'seasons_count': 2,
          'total_episodes': 19,
          'genres': ['Drama', 'Mystery', 'Sci-Fi'],
          'ids': {
            'simkl': 1559668,
            'imdb': 'tt11280740',
            'tmdb': 95396,
          },
          'ratings': {
            'simkl': {'rating': 8.6, 'votes': 4200},
            'imdb': {'rating': 8.7, 'votes': 250000},
          },
        },
        'seasons': [
          {
            'number': 1,
            'episodes': [
              {'number': 1},
              {'number': 2},
            ],
          },
          {
            'number': 2,
            'episodes': [
              {'number': 1},
            ],
          },
        ],
      };

      final media = SimklQueries().parseSimklMedia(showJson, forceSimklType: 'shows')!;
      expect(media.simkl, isTrue);
      expect(media.isSimklShow, isTrue);
      expect(media.isSimklMovie, isFalse);
      expect(media.id, 1559668);
      expect(media.idImdb, 'tt11280740');
      expect(media.simklScore, 8.6);
      expect(media.imdbScore, 8.7);
      expect(media.totalSeasons, 2);
      expect(media.userSeason, 2);
      expect(media.userProgress, 1);
      expect(media.userStatus, 'CURRENT');
      expect(media.userScore, 9);
      expect(media.network, 'Apple TV+');
      expect(media.simklWatchedEpisodes, ['S1E1', 'S1E2', 'S2E1']);

      // Round-trip Media JSON serialization preserves Simkl fields cleanly
      final encodedMap = jsonDecode(jsonEncode(media.toJson())) as Map<String, dynamic>;
      final rehydrated = Media.fromJson(encodedMap);
      expect(rehydrated.simkl, isTrue);
      expect(rehydrated.imdbScore, 8.7);
      expect(rehydrated.idImdb, 'tt11280740');
      expect(rehydrated.simklWatchedEpisodes, ['S1E1', 'S1E2', 'S2E1']);

      // Multi-season watched check & progress keys
      expect(
        rehydrated.isEpisodeWatched(DEpisode(episodeNumber: '1', season: '1')),
        isTrue,
      );
      expect(
        rehydrated.isEpisodeWatched(DEpisode(episodeNumber: '1', season: '2')),
        isTrue,
      );
      expect(
        rehydrated.isEpisodeWatched(DEpisode(episodeNumber: '2', season: '2')),
        isFalse,
      );
      expect(
        rehydrated.episodeProgressKey(DEpisode(episodeNumber: '2', season: '2')),
        'S2E2',
      );
    });

    test('BaseParser isolates ItemType.movie and cache keys for Simkl media', () {
      final simklMovie = Media(
        id: 42,
        simkl: true,
        simklType: 'movies',
        nameRomaji: 'Inception',
        userPreferredName: 'Inception',
        anime: Anime(totalEpisodes: 1),
      );
      final alAnime = Media(
        id: 42,
        simkl: false,
        nameRomaji: 'Test Anime',
        userPreferredName: 'Test Anime',
        anime: Anime(totalEpisodes: 12),
      );
      final src = Source(id: 'src', name: 'Src', managerId: 'cloudstream');

      expect(BaseParser.itemTypeForMedia(simklMovie), ItemType.movie);
      expect(BaseParser.itemTypeForMedia(alAnime), ItemType.anime);

      final simklCacheKey =
          BaseParser.responseCacheKey(src, simklMovie.id, isSimkl: simklMovie.simkl);
      final alCacheKey =
          BaseParser.responseCacheKey(src, alAnime.id, isSimkl: alAnime.simkl);
      expect(simklCacheKey, isNot(equals(alCacheKey)));
      expect(simklCacheKey.startsWith('simkl_'), isTrue);
    });

    test('TrackSyncManager ignores all Simkl media mutations without side effects', () async {
      final simklMovie = Media(
        id: 1001,
        simkl: true,
        simklType: 'movies',
        nameRomaji: 'Interstellar',
        userPreferredName: 'Interstellar',
        userStatus: 'COMPLETED',
        anime: Anime(totalEpisodes: 1),
      );

      await TrackSyncManager.instance.syncProgress(
        media: simklMovie,
        episodeOrChapterNumber: '1',
      );
      await TrackSyncManager.instance.syncEditList(media: simklMovie);
      await TrackSyncManager.instance.syncDeleteFromList(media: simklMovie);

      expect(TrackSyncManager.instance.getRecentProgress(1001, isAnime: true), isNull);
    });

    test('CloudStreamExtensions deduplicates and filters sibling providers by bucket', () {
      const spPlugin = '/data/user/0/com.weebverse.app/app_flutter/cloudstream_plugins/movie/StreamPlay.cs3';
      final spMain = CSource(
        id: 'streamplay',
        name: 'StreamPlay',
        lang: 'en',
        itemType: ItemType.movie,
        tvTypes: ['MOVIE', 'TVSERIES', 'ANIME'],
        sourcePlugin: spPlugin,
      );
      final spAnimeSibling = CSource(
        id: 'streamplay-anime',
        name: 'StreamPlay-Anime',
        lang: 'en',
        itemType: ItemType.movie,
        tvTypes: ['ANIME', 'ANIMEMOVIE', 'OVA'],
        sourcePlugin: spPlugin,
      );
      final spMainDup = CSource(
        id: 'streamplay',
        name: 'StreamPlay',
        lang: 'en',
        itemType: ItemType.movie,
        tvTypes: ['MOVIE', 'TVSERIES', 'ANIME'],
        sourcePlugin: spPlugin,
      );

      final movieFiltered = CloudStreamExtensions.filterAndDedupeProvidersForBucket(
        [spMain, spAnimeSibling, spMainDup],
        ItemType.movie,
      );
      expect(movieFiltered.map((e) => e.id).toList(), ['streamplay']);

      final animeFiltered = CloudStreamExtensions.filterAndDedupeProvidersForBucket(
        [spMain, spAnimeSibling, spMainDup],
        ItemType.anime,
      );
      expect(animeFiltered.map((e) => e.id).toSet(), {'streamplay', 'streamplay-anime'});
    });

    test('SimklStrings falls back cleanly to default ID when no custom ID or define is set', () {
      expect(SimklStrings.redirectUri, 'weebverse://simkl');
      expect(SimklStrings.clientId, SimklStrings.defaultClientId);
      expect(SimklStrings.hasWeebVerseApp, isFalse);
      expect(SimklStrings.supportsBrowserOAuth, isFalse);
    });
  });
}
