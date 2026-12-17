import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:weebverse/Api/Anilist/Data/fuzzyData.dart';
import 'package:weebverse/DataClass/Anime.dart';
import 'package:weebverse/DataClass/Media.dart';
import 'package:weebverse/Screens/Detail/Tabs/Watch/BaseParser.dart';
import 'package:weebverse_extension_bridge/ExtensionManager.dart';
import 'package:weebverse_extension_bridge/Extensions/ExtensionBridge.dart';
import 'package:weebverse_extension_bridge/Extensions/Extensions.dart';
import 'package:weebverse_extension_bridge/Extensions/SourceMethods.dart';
import 'package:weebverse_extension_bridge/Models/DEpisode.dart';
import 'package:weebverse_extension_bridge/Models/DMedia.dart';
import 'package:weebverse_extension_bridge/Models/Pages.dart';
import 'package:weebverse_extension_bridge/Models/Source.dart';
import 'package:weebverse_extension_bridge/Models/Video.dart';
import 'package:weebverse_extension_bridge/Services/CloudStream/CloudStreamDesktop/CloudStreamDesktopExtensions.dart';
import 'package:weebverse_extension_bridge/Services/CloudStream/CloudStreamDesktop/Models/Source.dart';
import 'package:weebverse_extension_bridge/Services/CloudStream/CloudStreamSourceMethods.dart';

class _RecordingBridge extends ExtensionBridge {
  final List<(String method, Map<String, dynamic> args)> calls = [];
  final Future<dynamic> Function(String method, Map<String, dynamic> args)
  handler;

  _RecordingBridge(this.handler);

  @override
  Future<T> call<T>(
    String method, [
    Map<String, dynamic>? args,
    bool throwError = false,
  ]) async {
    final safeArgs = Map<String, dynamic>.from(args ?? const {});
    calls.add((method, safeArgs));
    final res = await handler(method, safeArgs);
    return res as T;
  }
}

class _FakeCloudStreamMethods extends CloudStreamSourceMethods<Source> {
  final Map<String, String?> syncUrlResponses;
  final Map<String, List<DMedia>> searchResponses;
  final List<(String syncName, String id)> loadUrlCalls = [];
  final List<String> searchCalls = [];

  _FakeCloudStreamMethods(
    super.source,
    super.bridge, {
    this.syncUrlResponses = const {},
    this.searchResponses = const {},
  });

  @override
  Future<String?> getLoadUrl(String syncName, String id) async {
    loadUrlCalls.add((syncName, id));
    return syncUrlResponses['$syncName:$id'];
  }

  @override
  Future<Pages> search(String query, int page, List<dynamic> filters) async {
    searchCalls.add(query);
    return Pages(
      list: searchResponses[query] ?? const [],
      hasNextPage: false,
    );
  }
}

class _TestableBaseParser extends BaseParser {}

void main() {
  setUpAll(() {
    Get.testMode = true;
  });

  group('CloudStream Search & Model Parity across Platforms', () {
    test('DMedia.fromJson and Pages.fromJson preserve year, tvType, and isMovie', () {
      final pages = Pages.fromJson({
        'hasNextPage': true,
        'list': [
          {
            'title': 'Spice and Wolf: Merchant Meets the Wise Wolf',
            'url': 'https://example.com/anime/spice-wolf-2024',
            'cover': '//cdn.example.com/poster.jpg',
            'tvType': 'Anime',
            'isMovie': false,
            'year': 2024,
          },
          {
            'title': 'Spice and Wolf',
            'url': 'https://example.com/anime/spice-wolf-2008',
            'tvType': 'AnimeMovie',
            'isMovie': true,
            'year': '2008',
          },
        ],
      });

      expect(pages.hasNextPage, isTrue);
      expect(pages.list.length, 2);
      expect(pages.list[0].year, 2024);
      expect(pages.list[0].tvType, 'Anime');
      expect(pages.list[0].isMovie, isFalse);
      expect(pages.list[0].cover, 'https://cdn.example.com/poster.jpg');
      expect(pages.list[1].year, 2008);
      expect(pages.list[1].tvType, 'AnimeMovie');
      expect(pages.list[1].isMovie, isTrue);
    });

    test('CdSource preserves pluginUrl, sourcePlugin, tvTypes, and itemType', () {
      final src = CdSource(
        id: 'streamplay',
        name: 'StreamPlay',
        lang: 'en',
        itemType: ItemType.movie,
        tvTypes: ['MOVIE', 'TVSERIES'],
        sourcePlugin: '/home/user/.local/share/weebverse/Movie/StreamPlay.cs3',
        internalName: 'StreamPlay',
        pluginUrl: 'https://example.com/StreamPlay.cs3',
      );

      final roundtrip = CdSource.fromJson(src.toJson());
      expect(roundtrip.itemType, ItemType.movie);
      expect(roundtrip.sourcePlugin, src.sourcePlugin);
      expect(roundtrip.internalName, 'StreamPlay');
      expect(roundtrip.pluginUrl, 'https://example.com/StreamPlay.cs3');
      expect(roundtrip.tvTypes, ['MOVIE', 'TVSERIES']);
    });

    test('CloudStreamDesktopExtensions filters installed and detects updates across normalized keys', () {
      final desktopExt = CloudStreamDesktopExtensions();

      final available = <Source>[
        CdSource(
          id: 'streamplay_provider',
          name: 'StreamPlay Provider',
          internalName: 'StreamPlay',
          version: '15',
          iconUrl: 'https://example.com/icon.png',
          pluginUrl: 'https://example.com/StreamPlay-v15.cs3',
          itemType: ItemType.movie,
        ),
        CdSource(
          id: 'another',
          name: 'Another Source',
          internalName: 'Another',
          version: '3',
          pluginUrl: 'https://example.com/Another.cs3',
          itemType: ItemType.movie,
        ),
      ];

      final installed = <Source>[
        CdSource(
          id: 'streamplay',
          name: 'StreamPlay',
          internalName: 'StreamPlay',
          version: '10',
          sourcePlugin: '/tmp/Movie/StreamPlay.cs3',
          itemType: ItemType.movie,
        ),
      ];

      final filtered = desktopExt.filterAvailableSources(
        available,
        installed,
      );
      expect(filtered.map((s) => s.id).toList(), ['another']);

      desktopExt.state(ItemType.movie).installed.value = installed;
      desktopExt.detectUpdates(available, ItemType.movie);

      final updatedInst =
          desktopExt.state(ItemType.movie).installed.value.single as CdSource;
      expect(updatedInst.hasUpdate, isTrue);
      expect(updatedInst.versionLast, '15');
      expect(updatedInst.pluginUrl, 'https://example.com/StreamPlay-v15.cs3');
      expect(updatedInst.iconUrl, 'https://example.com/icon.png');
    });

    test('CloudStreamSourceMethods passes sourcePlugin and forwards isAnime for anime & movie buckets', () async {
      final bridge = _RecordingBridge((method, args) async {
        switch (method) {
          case 'getPopular':
          case 'getLatestUpdates':
          case 'search':
            return <String, dynamic>{'list': <dynamic>[], 'hasNextPage': false};
          case 'getDetail':
            return <String, dynamic>{
              'title': 'Item',
              'url': 'https://example.com/item',
              'episodes': <dynamic>[],
            };
          case 'getVideoList':
            return <dynamic>[
              <String, dynamic>{
                'url': 'https://cdn.example.com/video.mp4',
                'title': 'Direct 1080p',
                'quality': '1080p',
              },
            ];
          case 'getLoadUrl':
            return '{"url": "https://example.com/direct"}';
          default:
            return null;
        }
      });

      final src = Source(
        id: 'StreamPlay',
        name: 'StreamPlay',
        itemType: ItemType.anime,
        sourcePlugin: '/plugins/Anime/StreamPlay.cs3',
      );
      final methods = CloudStreamSourceMethods(src, bridge);

      await methods.getPopular(1);
      await methods.getLatestUpdates(1);
      await methods.search('Frieren', 1, const []);
      await methods.getDetail(DMedia.withUrl('https://example.com/item'));
      final List<Video> videos = await methods.getVideoList(
        DEpisode(url: 'https://example.com/ep1', episodeNumber: '1'),
      );

      expect(videos.length, 1);
      expect(bridge.calls.length, 5);
      for (final (method, args) in bridge.calls) {
        expect(args['sourcePlugin'], '/plugins/Anime/StreamPlay.cs3',
            reason: '$method must pass sourcePlugin for bucket isolation');
        expect(args['isAnime'], isTrue);
      }
      final detailMediaJson =
          jsonDecode(bridge.calls[3].$2['media'] as String)
              as Map<String, dynamic>;
      expect(detailMediaJson['sourcePlugin'], '/plugins/Anime/StreamPlay.cs3');
      final videoEpJson =
          jsonDecode(bridge.calls[4].$2['episode'] as String)
              as Map<String, dynamic>;
      expect(videoEpJson['sourcePlugin'], '/plugins/Anime/StreamPlay.cs3');
    });

    test('BaseParser tries Anilist -> MyAnimeList -> Kitsu getLoadUrl for Anime', () async {
      final parser = _TestableBaseParser();
      final src = Source(
        id: 'aniwatch',
        name: 'AniWatch',
        itemType: ItemType.anime,
      );
      final bridge = _RecordingBridge((_, _) async => null);
      final fakeMethods = _FakeCloudStreamMethods(
        src,
        bridge,
        syncUrlResponses: {
          'MyAnimeList:52991': 'https://example.com/anime/frieren-mal',
        },
      );
      final fakeManager = _FakeExtensionManager(_FakeExtension('test_cs_anime', fakeMethods));
      Get.put<ExtensionManager>(fakeManager);
      src.managerId = 'test_cs_anime';

      final media = Media(
        id: 154587,
        idAnilist: 154587,
        idMAL: 52991,
        idKitsu: '46474',
        name: 'Frieren',
        nameRomaji: 'Sousou no Frieren',
        userPreferredName: 'Frieren: Beyond Journey\'s End',
        anime: Anime(episodes: {}),
      );

      DMedia? finished;
      await parser.searchMedia(
        src,
        media,
        onFinish: (r) => finished = r,
      );

      Get.delete<ExtensionManager>(force: true);
      expect(fakeMethods.loadUrlCalls, [
        ('Anilist', '154587'),
        ('MyAnimeList', '52991'),
      ]);
      expect(fakeMethods.searchCalls, isEmpty);
      expect(finished?.url, 'https://example.com/anime/frieren-mal');
      expect(parser.usedDirectSyncMatch, isTrue);
    });

    test('BaseParser disambiguates Anime remakes using year and tvType when searching by title', () async {
      final parser = _TestableBaseParser();
      final src = Source(
        id: 'animekai',
        name: 'AnimeKai',
        itemType: ItemType.anime,
      );
      final bridge = _RecordingBridge((_, _) async => null);
      final fakeMethods = _FakeCloudStreamMethods(
        src,
        bridge,
        searchResponses: {
          'Spice and Wolf': [
            DMedia(
              title: 'Spice and Wolf',
              url: 'https://example.com/spice-2008',
              year: 2008,
              tvType: 'AnimeMovie',
              isMovie: true,
            ),
            DMedia(
              title: 'Spice and Wolf',
              url: 'https://example.com/spice-2024',
              year: 2024,
              tvType: 'Anime',
              isMovie: false,
            ),
          ],
        },
      );
      final fakeManager = _FakeExtensionManager(_FakeExtension('test_cs_remake', fakeMethods));
      Get.put<ExtensionManager>(fakeManager);
      src.managerId = 'test_cs_remake';

      final media = Media(
        id: 145728,
        name: 'Spice and Wolf',
        nameRomaji: 'Ookami to Koushinryou',
        userPreferredName: 'Spice and Wolf',
        format: 'TV',
        startDate: FuzzyDate(year: 2024),
        anime: Anime(episodes: {}),
      );

      DMedia? finished;
      await parser.searchMedia(
        src,
        media,
        bypassDirectSync: true,
        onFinish: (r) => finished = r,
      );

      Get.delete<ExtensionManager>(force: true);
      expect(finished?.url, 'https://example.com/spice-2024');
    });
  });
}

class _FakeExtension extends Extension {
  final String _id;
  final SourceMethods _methods;

  _FakeExtension(this._id, this._methods);

  @override
  String get id => _id;

  @override
  String get name => _id;

  @override
  (Type, SourceMethods Function(Source)) get sourceMethodFactories => (
    Source,
    (_) => _methods,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeExtensionManager extends GetxController implements ExtensionManager {
  final Extension _ext;

  _FakeExtensionManager(this._ext);

  @override
  List<Extension> get managers => [_ext];

  @override
  final RxMap<ItemType, Extension> current = <ItemType, Extension>{}.obs;

  @override
  Extension operator [](ItemType type) => current[type] ?? _ext;

  @override
  SourceMethods createSourceMethods(Source source) =>
      _ext.sourceMethodFactories.$2(source);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
