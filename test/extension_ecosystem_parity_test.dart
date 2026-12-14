import 'dart:convert';

import 'package:weebverse/Adaptor/Episode/EpisodeAdaptor.dart';
import 'package:weebverse/Api/MyAnimeList/Data/media.dart' as mal;
import 'package:weebverse/DataClass/Media.dart';
import 'package:weebverse/Preferences/IsarDataClasses/MediaSettings/MediaSettings.dart';
import 'package:weebverse/Screens/Detail/Tabs/Watch/Anime/AnimeParser.dart';
import 'package:weebverse/Screens/Detail/Tabs/Watch/BaseParser.dart';
import 'package:weebverse/Screens/Detail/Tabs/Watch/Functions/CloudflareHelper.dart';
import 'package:weebverse/Screens/Detail/Tabs/Watch/Functions/MediaNameAdapter.dart'
    as name_adapter;
import 'package:weebverse_extension_bridge/Models/DEpisode.dart';
import 'package:weebverse_extension_bridge/Models/DMedia.dart';
import 'package:weebverse_extension_bridge/Models/Source.dart';
import 'package:weebverse_extension_bridge/Models/Video.dart';
import 'package:weebverse_extension_bridge/Services/Aniyomi/AniyomiSourceMethods.dart';
import 'package:weebverse_extension_bridge/Services/LnReader/Models/NovelModels.dart';
import 'package:weebverse_extension_bridge/Services/Mangayomi/Eval/dart/model/m_chapter.dart';
import 'package:weebverse_extension_bridge/Services/Mangayomi/Eval/dart/model/m_manga.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('CloudStream model parity', () {
    test('DEpisode.fromCs formats whole numbers and preserves season', () {
      final ep1 = DEpisode.fromCs({
        'name': 'Episode 1',
        'url': 'https://example.com/s1e1',
        'episodeNumber': 1.0,
        'extraData': {'season': 2},
      });
      expect(ep1.episodeNumber, '1');
      expect(ep1.season, '2');
      expect(ep1.scanlator, isNull);

      final epHalf = DEpisode.fromCs({
        'name': 'Episode 12.5',
        'dataUrl': 'https://example.com/12-5',
        'episode': 12.5,
        'extraData': {'episodeGroup': 'Sub', 'season': 1},
      });
      expect(epHalf.episodeNumber, '12.5');
      expect(epHalf.season, '1');
      expect(epHalf.scanlator, 'Sub');
      expect(epHalf.url, 'https://example.com/12-5');
    });

    test('DMedia.fromCs preserves dataUrl JSON payloads intact', () {
      final media = DMedia.fromCs({
        'title': 'Sample Show',
        'url': 'https://example.com/show',
        'episodes': [
          {
            'name': 'Ep 1',
            'dataUrl': '{"id":"ep1"}',
            'episodeNumber': 1.0,
          },
        ],
      });
      final decoded =
          jsonDecode(media.episodes!.single.url!) as Map<String, dynamic>;
      expect(decoded['id'], 'ep1');
      expect(decoded.containsKey('title'), isFalse);
    });

    test('Video.fromCs deduplicates headers case-insensitively and preserves referer', () {
      final video = Video.fromCs({
        'url': 'https://cdn.example.com/master.m3u8',
        'title': 'Server A (1080p)',
        'referer': 'https://player.example.com',
        'headers': {
          'referer': 'https://old.example.com',
          'User-Agent': 'UA-1',
        },
        'extraData': {
          'allHeaders': {
            'Referer': 'https://host.example.com',
            'X-Blank': '',
            'user-agent': 'UA-2',
          },
        },
      });

      expect(video.headers, isNotNull);
      expect(
        video.headers!.keys.where((k) => k.toLowerCase() == 'referer').length,
        1,
      );
      expect(video.headers!['Referer'], 'https://host.example.com/');
      expect(video.headers!.containsKey('X-Blank'), isFalse);
      expect(
        video.headers!.keys.where((k) => k.toLowerCase() == 'user-agent').length,
        1,
      );
      expect(video.headers!['user-agent'], 'UA-2');
    });
  });

  group('LNReader & Novel parity', () {
    test('SourceNovel.fromJson uses fallbackPath and joins list genres', () {
      final novel = SourceNovel.fromJson(
        {
          'name': 'Solo Leveling',
          'genres': ['Action', 'Fantasy', '  '],
          'totalPages': '3',
          'rating': 4.8,
        },
        fallbackPath: '/novel/solo-leveling',
      );

      expect(novel.path, '/novel/solo-leveling');
      expect(novel.genres, 'Action, Fantasy');
      expect(novel.totalPages, 3);
      expect(novel.rating, 4.8);
    });

    test('isNovelMedia and MAL light_novel classification work cleanly', () {
      final malNovel = Media.fromMal(
        mal.Media(id: 99, title: 'Novel Test', mediaType: 'light_novel'),
      );
      expect(malNovel.manga, isNotNull);
      expect(malNovel.anime, isNull);
      expect(isNovelMedia(malNovel), isTrue);

      final directNovel = Media(
        id: 1,
        nameRomaji: 'Direct',
        userPreferredName: 'Direct',
        isAdult: false,
        format: 'MANGA',
      );
      final novelSource = Source(
        id: 'ln',
        name: 'LNSource',
        itemType: ItemType.novel,
      );
      expect(isNovelMedia(directNovel, novelSource), isTrue);
    });
  });

  group('Mangayomi model parity', () {
    test('MChapter and MManga handle numeric timestamps and statuses safely', () {
      final chapter = MChapter.fromJson({
        'name': 'Chapter 1',
        'url': '/ch/1',
        'dateUpload': 1700000000000,
        'isFiller': false,
      });
      expect(chapter.dateUpload, '1700000000000');

      final manga = MManga.fromJson({
        'name': 123,
        'link': '/manga/123',
        'status': 1.0,
        'chapters': [
          {'name': 'Ch 1', 'url': '/ch/1', 'dateUpload': 1700000000000},
        ],
      });
      expect(manga.name, '123');
      expect(manga.status, Status.completed);
      expect(manga.chapters!.single.dateUpload, '1700000000000');
    });
  });

  group('Aniyomi & parser parity', () {
    test('buildSanitizedEpisode sends double episode_number and int date_upload', () {
      final payload = AniyomiSourceMethods.buildSanitizedEpisode(
        DEpisode(
          name: 'Episode 12',
          originalName: 'Ep. 12',
          url: 'https://example.com/ep/12?ref=https://example.com',
          episodeNumber: '12',
          originalEpisodeNumber: '12.5',
          dateUpload: '2024-10-05',
          originalDateUpload: '1700000000000',
          scanlator: 'Season 1',
          memo: '{"key":"val"}',
        ),
      );

      expect(payload['episode_number'], isA<double>());
      expect(payload['episode_number'], 12.5);
      expect(payload['date_upload'], 1700000000000);
      expect(payload['original_name'], 'Ep. 12');
      expect(payload['memo'], '{"key":"val"}');
    });

    test('processEpisodes keeps different seasons distinct and merges same-season siblings', () {
      final seasonsMixed = processEpisodes([
        DEpisode(
          name: 'Episode 1',
          url: '/s1/e1',
          episodeNumber: '1',
          season: '1',
          scanlator: 'Season 1',
        ),
        DEpisode(
          name: 'Episode 1',
          url: '/s2/e1',
          episodeNumber: '1',
          season: '2',
          scanlator: 'Season 2',
        ),
      ]);
      expect(seasonsMixed.length, 2);
      expect(seasonsMixed.values.any((e) => e.siblings?.isNotEmpty == true), isFalse);

      final subDubSiblings = processEpisodes([
        DEpisode(
          name: 'Episode 1',
          url: '/ep1-sub',
          episodeNumber: '1',
          scanlator: 'Sub',
        ),
        DEpisode(
          name: 'Episode 1',
          url: '/ep1-dub',
          episodeNumber: '1',
          scanlator: 'Dub',
        ),
      ]);
      expect(subDubSiblings.length, 1);
      expect(subDubSiblings['1']!.siblings?.length, 1);
      expect(subDubSiblings['1']!.siblings!.single.scanlator, 'Dub');
    });

    test('BaseParser.responseCacheKey namespaces by managerId and id', () {
      final aniyomiSrc = Source(id: 'src1', name: 'SharedName', managerId: 'aniyomi');
      final mangayomiSrc = Source(id: 'src1', name: 'SharedName', managerId: 'mangayomi');
      expect(
        BaseParser.responseCacheKey(aniyomiSrc, 42),
        isNot(BaseParser.responseCacheKey(mangayomiSrc, 42)),
      );
    });
  });

  group('Cloudflare & URL resolution parity', () {
    test('CloudflareHelper.resolveUrl resolves relative media paths against baseUrl', () {
      expect(
        CloudflareHelper.resolveUrl('/anime/one-piece', baseUrl: 'https://anizone.to'),
        'https://anizone.to/anime/one-piece',
      );
      expect(
        CloudflareHelper.resolveUrl('novel/123', baseUrl: 'https://novels.example.com/list'),
        'https://novels.example.com/novel/123',
      );
      expect(
        CloudflareHelper.resolveUrl(null, baseUrl: 'anizone.to'),
        'https://anizone.to',
      );
    });

    test('CloudflareHelper.extractChallengeUrl and isCloudflareError handle challenge markers', () {
      final err = Exception('CLOUDFLARE_CHALLENGE:https://example.com/protected/123');
      expect(CloudflareHelper.isCloudflareError(err), isTrue);
      expect(
        CloudflareHelper.extractChallengeUrl(
          err,
          fallbackUrl: '/fallback',
          baseUrl: 'https://other.example.com',
        ),
        'https://example.com/protected/123',
      );

      final genericErr = Exception('HTTP error 403 Forbidden');
      expect(CloudflareHelper.isCloudflareError(genericErr), isTrue);
      expect(
        CloudflareHelper.extractChallengeUrl(
          genericErr,
          fallbackUrl: '/chapter/1',
          baseUrl: 'https://manga.example.com',
        ),
        'https://manga.example.com/chapter/1',
      );
    });
  });

  group('Watch & Read LTS hardening', () {
    test('MediaNameAdapter handles Roman seasons, reordered words, format penalty, and query cleanup', () {
      expect(name_adapter.MediaNameAdapter.findSeasonNumber('Overlord IV'), 4);
      expect(
        name_adapter.MediaNameAdapter.findSeasonNumber('Mob Psycho 100 III (Dub)'),
        3,
      );
      expect(
        name_adapter.MediaNameAdapter.heavyNormalizeQuery(
          '[Sub] Re:Zero - Starting Life in Another World!',
        ),
        'Re Zero Starting Life in Another World',
      );

      final reorderedScore = name_adapter.MediaNameAdapter.scoreAgainstTitles(
        'Frieren Beyond Journey End',
        ['Beyond Journey End: Frieren'],
      );
      expect(reorderedScore, greaterThan(0.85));

      final tvScore = name_adapter.MediaNameAdapter.scoreAgainstTitles(
        'Kaguya-sama: Love Is War',
        ['Kaguya-sama: Love Is War'],
        null,
        'TV',
      );
      final ovaScore = name_adapter.MediaNameAdapter.scoreAgainstTitles(
        'Kaguya-sama: Love Is War OVA',
        ['Kaguya-sama: Love Is War'],
        null,
        'TV',
      );
      expect(tvScore, greaterThan(ovaScore));
    });

    test('processEpisodes preserves Ep 0/0.5, trusts valid provider numbers, and reverses descending [12..0]', () {
      final raw = [
        DEpisode(name: 'Episode 100 Years Later', url: '/ep/2', episodeNumber: '2'),
        DEpisode(name: 'Episode 1', url: '/ep/1', episodeNumber: '1'),
        DEpisode(name: 'Special Prologue', url: '/ep/0.5', episodeNumber: '0.5'),
        DEpisode(name: 'Episode 0 Prologue', url: '/ep/0', episodeNumber: '0'),
      ];

      final processed = processEpisodes(raw);
      expect(processed.keys.toList(), ['0', '0.5', '1', '2']);
      expect(processed['2']!.originalEpisodeNumber, '2');
      expect(processed['2']!.originalName, 'Episode 100 Years Later');
      expect(processed['0']!.episodeNumber, '0');
      expect(processed['0.5']!.episodeNumber, '0.5');
    });

    test('findBestSourceIndex enforces similarity threshold for AutoSourceMatch', () {
      final videos = [
        Video('Vidstreaming (1080p)', 'https://a.example.com/1.m3u8', '1080p'),
        Video('MegaCloud (720p)', 'https://b.example.com/2.m3u8', '720p'),
      ];

      expect(
        findBestSourceIndex(videos, 'Vidstreaming (720p)', AutoSourceMatch.Closest),
        0,
      );
      expect(
        findBestSourceIndex(videos, 'CompletelyUnrelatedXYZServer99', AutoSourceMatch.Closest),
        isNull,
      );
    });
  });
}
