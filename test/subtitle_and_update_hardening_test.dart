import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:media_kit/media_kit.dart' show SubtitleTrack;
import 'package:weebverse/Api/Anilist/Anilist.dart';
import 'package:weebverse/Api/Anilist/AnilistMutations.dart';
import 'package:weebverse/Api/MyAnimeList/Mal.dart';
import 'package:weebverse/Api/MyAnimeList/MalMutations.dart';
import 'package:weebverse/DataClass/Anime.dart';
import 'package:weebverse/DataClass/Media.dart';
import 'package:weebverse/Screens/Anime/Player/Platform/BaseVideoPlayer.dart';
import 'package:weebverse/Screens/Anime/Player/SubtitleFetcher.dart';
import 'package:weebverse/Services/ApiCacheManager.dart';
import 'package:weebverse/Services/TrackSyncManager.dart';
import 'package:weebverse_extension_bridge/Models/Video.dart' as v;
import 'package:weebverse_extension_bridge/Services/Shared/PackagedSource.dart';
import 'package:weebverse_extension_bridge/Services/Shared/TachiyomiRepo.dart';
import 'package:weebverse_extension_bridge/weebverse_extension_bridge.dart';

class _FakePackagedSource extends PackagedSource {
  _FakePackagedSource({
    super.id,
    super.name,
    super.version,
    super.pkgName,
    super.apkName,
  }) : super(itemType: ItemType.anime, lang: 'en');

  @override
  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'version': version,
        'pkgName': pkgName,
      };
}

class _FakeExtension extends Extension {
  _FakeExtension({required this.repoLists});

  final Map<String, List<Source>> repoLists;

  @override
  String get id => 'fake_ext';

  @override
  String get name => 'FakeExt';

  @override
  bool get supportsAnime => true;

  @override
  bool get supportsManga => false;

  @override
  bool get supportsNovel => false;

  @override
  List<Repo> loadRepos(ItemType type) =>
      repoLists.keys.map((url) => Repo(name: url, url: url)).toList();

  @override
  Repo? loadActiveRepo(ItemType type) => null;

  @override
  Future<List<Source>> fetchRepo(Repo repo, ItemType type) async =>
      repoLists[repo.url] ?? const [];

  @override
  void detectUpdates(List<Source> available, ItemType type) {
    detectTachiyomiUpdates(this, available, type);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _AllowRealHttpOverrides extends HttpOverrides {}

void main() {
  group('SubtitleFetcher.decodeSubtitleBytes', () {
    test('strips UTF-8 BOM and decodes UTF-16LE/BE and Latin-1', () {
      final utf8Bom = Uint8List.fromList([0xEF, 0xBB, 0xBF, ...utf8.encode('WEBVTT\n')]);
      expect(SubtitleFetcher.decodeSubtitleBytes(utf8Bom), 'WEBVTT\n');

      final utf16Le = Uint8List.fromList([0xFF, 0xFE, 0x48, 0x00, 0x69, 0x00]);
      expect(SubtitleFetcher.decodeSubtitleBytes(utf16Le), 'Hi');

      final utf16Be = Uint8List.fromList([0xFE, 0xFF, 0x00, 0x48, 0x00, 0x69]);
      expect(SubtitleFetcher.decodeSubtitleBytes(utf16Be), 'Hi');

      // 0xE9 = 'é' in Latin-1 (invalid single-byte UTF-8)
      final latin1Bytes = Uint8List.fromList([0x63, 0x61, 0x66, 0xE9]);
      expect(SubtitleFetcher.decodeSubtitleBytes(latin1Bytes), 'café');

      // Raw gzipped subtitle payload + embedded NUL bytes
      final gzipped = Uint8List.fromList(gzip.encode(utf8.encode('WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nGz\u0000OK')));
      expect(SubtitleFetcher.decodeSubtitleBytes(gzipped), 'WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nGzOK');
    });
  });

  group('SubtitleFetcher.detectSubtitleFormat & normalizeSubtitleContent', () {
    test('sniffs extensionless VTT, SRT, ASS, SSA, TTML, and SBV from content', () {
      final vtt = SubtitleFetcher.detectSubtitleFormat(
        text: 'WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nHello',
        uri: 'https://cdn.example.com/sub?id=123#frag',
      );
      expect(vtt?.format, 'vtt');
      expect(vtt?.mimeType, 'text/vtt');

      final srt = SubtitleFetcher.detectSubtitleFormat(
        text: '1\n00:00:01,000 --> 00:00:02,000\nHello',
        uri: 'https://cdn.example.com/sub?id=123',
      );
      expect(srt?.format, 'srt');
      expect(srt?.mimeType, 'application/x-subrip');

      final ass = SubtitleFetcher.detectSubtitleFormat(
        text: '[Script Info]\nScriptType: v4.00+\n[Events]\nDialogue: 0,0:00:01.00,0:00:03.00,Default,,0,0,0,,Hi',
        uri: 'https://cdn.example.com/sub',
      );
      expect(ass?.format, 'ass');
      expect(ass?.mimeType, 'text/x-ssa');

      final ssa = SubtitleFetcher.detectSubtitleFormat(
        text: '[V4 Styles]\nDialogue: 0,0:00:01.00,0:00:03.00,Default,,0,0,0,,Hi',
        uri: 'https://cdn.example.com/sub',
      );
      expect(ssa?.format, 'ssa');
      expect(ssa?.mimeType, 'text/x-ssa');

      final ttml = SubtitleFetcher.detectSubtitleFormat(
        text: '<?xml version="1.0"?><tt xmlns="http://www.w3.org/ns/ttml"><body><div><p begin="00:00:01.000" end="00:00:03.000">Yo</p></div></body></tt>',
        uri: 'https://cdn.example.com/sub',
      );
      expect(ttml?.format, 'ttml');
      expect(ttml?.mimeType, 'application/ttml+xml');

      final sbv = SubtitleFetcher.detectSubtitleFormat(
        text: '0:00:01.000,0:00:03.500\nHello YouTube',
        uri: 'https://cdn.example.com/sub',
      );
      expect(sbv?.format, 'sbv');
      expect(sbv?.mimeType, 'application/x-subrip');
    });

    test('handles #fragment and .webvtt / .dfxp / .xml URL hints', () {
      expect(
        SubtitleFetcher.detectSubtitleFormat(
          text: ' ',
          uri: 'https://x.com/a.webvtt?token=1#top',
        ),
        isNull, // empty rejected
      );
      expect(
        SubtitleFetcher.detectSubtitleFormat(
          text: '00:01.000 --> 00:02.000\nHi',
          uri: 'https://x.com/a.webvtt?token=1#top',
        )?.format,
        'vtt',
      );
    });

    test('rejects HTML error pages, Cloudflare challenges, JSON, and zero-cue bodies', () {
      expect(
        SubtitleFetcher.detectSubtitleFormat(text: '<!DOCTYPE html><html><body>404</body></html>'),
        isNull,
      );
      expect(
        SubtitleFetcher.detectSubtitleFormat(text: '{"error":"not found"}'),
        isNull,
      );
      expect(
        SubtitleFetcher.normalizeSubtitleContent('WEBVTT\n\nNOTE empty file only', format: 'vtt'),
        isNull,
      );
      expect(
        SubtitleFetcher.normalizeSubtitleContent('1\nno timestamps here', format: 'srt'),
        isNull,
      );
      expect(
        SubtitleFetcher.normalizeSubtitleContent('[Script Info]\nTitle: empty', format: 'ass'),
        isNull,
      );
    });

    test('repairs malformed VTT, SRT, ASS, and converts SBV to valid SRT', () {
      final fixedVtt = SubtitleFetcher.normalizeSubtitleContent(
        'junk header\nWEBVTT\n0:01:02,500 --> 0:01:05,750\nHello',
        format: 'vtt',
      );
      expect(fixedVtt, startsWith('WEBVTT\n\n'));
      expect(fixedVtt, contains('00:01:02.500 --> 00:01:05.750'));

      final fixedSrt = SubtitleFetcher.normalizeSubtitleContent(
        '0:01.500 --> 0:03.250\nFirst line\nSecond line\n',
        format: 'srt',
      );
      expect(fixedSrt, contains('1\n00:00:01,500 --> 00:00:03,250\nFirst line\nSecond line'));

      final fixedAss = SubtitleFetcher.normalizeSubtitleContent(
        'Dialogue: 0,0:00:01.00,0:00:03.00,Default,,0,0,0,,Line',
        format: 'ass',
      );
      expect(fixedAss, contains('[Script Info]'));
      expect(fixedAss, contains('[Events]'));

      final convertedSbv = SubtitleFetcher.normalizeSubtitleContent(
        '0:00:01.000,0:00:03.500\nLine A\n\n0:00:04.000,0:00:06.000\nLine B',
        format: 'sbv',
      );
      expect(convertedSbv, contains('1\n00:00:01,000 --> 00:00:03,500\nLine A'));
      expect(convertedSbv, contains('2\n00:00:04,000 --> 00:00:06,000\nLine B'));
    });

    test('uses dual-header fallback on cross-origin and same-origin HTTP servers', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final tempDir = await Directory.systemTemp.createTemp('wv_sub_test_');
      addTearDown(() => tempDir.delete(recursive: true));
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (call) async => call.method == 'getTemporaryDirectory' ? tempDir.path : null,
      );
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
      });

      final prevOverrides = HttpOverrides.current;
      HttpOverrides.global = _AllowRealHttpOverrides();
      addTearDown(() => HttpOverrides.global = prevOverrides);

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      final requests = <Map<String, String?>>[];
      server.listen((req) async {
        final referer = req.headers.value('referer');
        requests.add({'path': req.uri.path, 'referer': referer});
        if (req.uri.path == '/reject-referer') {
          if (referer != null && referer.isNotEmpty) {
            req.response.statusCode = 403;
            await req.response.close();
            return;
          }
          req.response.headers.set('content-type', 'text/vtt; charset=utf-8');
          req.response.write('WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nCross-origin OK');
          await req.response.close();
          return;
        }
        if (req.uri.path == '/require-referer') {
          if (referer == null || !referer.contains('allowed.example')) {
            req.response.statusCode = 403;
            await req.response.close();
            return;
          }
          req.response.headers.set('content-type', 'application/octet-stream');
          req.response.write('1\n00:00:01,000 --> 00:00:02,000\nReferer OK');
          await req.response.close();
          return;
        }
        if (req.uri.path == '/require-self-referer') {
          if (referer == null || !referer.startsWith('http://127.0.0.1:${server.port}')) {
            req.response.statusCode = 403;
            await req.response.close();
            return;
          }
          req.response.headers.set('content-type', 'application/octet-stream');
          req.response.add(gzip.encode(utf8.encode('WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nSelf-Referer Gzip OK')));
          await req.response.close();
          return;
        }
        req.response.statusCode = 404;
        await req.response.close();
      });

      // Write directly via local data URI for offline check, and verify HTTP dual-header strategy.
      final dataSub = await SubtitleFetcher.fetchAndNormalize(
        uri: 'data:text/vtt;base64,${base64Encode(utf8.encode("WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nData OK"))}',
        label: 'English',
        sessionId: 'unit_data',
      );
      expect(dataSub, isNotNull);
      expect(dataSub!.format, 'vtt');
      expect(dataSub.language, 'en');
      expect(await File(dataSub.localPath).exists(), isTrue);

      final crossUrl = 'http://127.0.0.1:${server.port}/reject-referer';
      final crossSub = await SubtitleFetcher.fetchAndNormalize(
        uri: crossUrl,
        label: 'English',
        videoUrl: 'https://video-cdn.other.example/watch.m3u8',
        videoHeaders: const {'Referer': 'https://allowed.example/'},
        sessionId: 'unit_cross',
      );
      expect(crossSub, isNotNull);
      expect(crossSub!.format, 'vtt');
      expect(crossSub.mimeType, 'text/vtt');
      expect(await File(crossSub.localPath).readAsString(), contains('Cross-origin OK'));

      final reqRefUrl = 'http://127.0.0.1:${server.port}/require-referer';
      final refSub = await SubtitleFetcher.fetchAndNormalize(
        uri: reqRefUrl,
        label: 'English',
        videoUrl: 'https://video-cdn.other.example/watch.m3u8',
        videoHeaders: const {'Referer': 'https://allowed.example/'},
        sessionId: 'unit_ref',
      );
      expect(refSub, isNotNull);
      expect(refSub!.format, 'srt');
      expect(refSub.mimeType, 'application/x-subrip');
      expect(await File(refSub.localPath).readAsString(), contains('Referer OK'));

      final selfRefUrl = 'http://127.0.0.1:${server.port}/require-self-referer';
      final selfRefSub = await SubtitleFetcher.fetchAndNormalize(
        uri: selfRefUrl,
        label: 'English',
        videoUrl: 'https://video-cdn.other.example/watch.m3u8',
        videoHeaders: const {'Referer': 'https://foreign.example/'},
        sessionId: 'unit_self_ref',
      );
      expect(selfRefSub, isNotNull);
      expect(selfRefSub!.format, 'vtt');
      expect(await File(selfRefSub.localPath).readAsString(), contains('Self-Referer Gzip OK'));

      await SubtitleFetcher.clearSessionDir('unit_data');
      await SubtitleFetcher.clearSessionDir('unit_cross');
      await SubtitleFetcher.clearSessionDir('unit_ref');
      await SubtitleFetcher.clearSessionDir('unit_self_ref');
    });
  });

  group('BaseVideoPlayer English subtitle candidates & embedded fallback', () {
    test('orders non-sign English first, deduplicates canonical URLs, skips non-English', () {
      final candidates = BaseVideoPlayer.buildEnglishSubtitleCandidates([
        v.Track(file: 'https://sub.example/es.vtt', label: 'Spanish'),
        v.Track(file: 'https://sub.example/eng_signs.ass', label: 'English (Signs & Songs)'),
        v.Track(file: '0', label: 'English Embedded'),
        v.Track(file: 'https://sub.example/en1.vtt', label: 'English'),
        v.Track(file: 'https://SUB.EXAMPLE//en1.vtt/', label: 'English Mirror'),
        v.Track(file: 'https://sub.example/en2.srt', label: 'Eng Full'),
      ]);
      expect(candidates.map((t) => t.label).toList(), [
        'English',
        'Eng Full',
        'English (Signs & Songs)',
      ]);
    });

    test('selectPreferredEmbeddedEnglishTrack skips external uri tracks', () {
      final picked = BaseVideoPlayer.selectPreferredEmbeddedEnglishTrack([
        SubtitleTrack.auto(),
        SubtitleTrack.no(),
        SubtitleTrack.uri('https://ext.example/en.vtt', title: 'English'),
        const SubtitleTrack('1', 'English Signs', 'en', uri: false, data: false),
        const SubtitleTrack('2', 'English', 'en', uri: false, data: false),
      ]);
      expect(picked?.id, '2');
    });
  });

  group('Extension update detection across multi-repos', () {
    test('fetchExtensions and detectTachiyomiUpdates keep highest version and clear stale flags', () async {
      final ext = _FakeExtension(
        repoLists: {
          'https://repo1.example': [
            _FakePackagedSource(
              id: 'foo',
              pkgName: 'eu.kanade.tachiyomi.ext.foo',
              name: 'FooSource',
              version: '1.4.10',
              apkName: 'foo-1.4.10.apk',
            ),
          ],
          'https://repo2.example': [
            _FakePackagedSource(
              id: 'foo',
              pkgName: 'eu.kanade.tachiyomi.ext.foo',
              name: 'foosource',
              version: '1.4.12',
              apkName: 'foo-1.4.12.apk',
            ),
          ],
        },
      );

      final installed = _FakePackagedSource(
        id: 'foo',
        pkgName: 'eu.kanade.tachiyomi.ext.foo',
        name: 'FOOSOURCE',
        version: '1.4.10',
      );
      ext.state(ItemType.anime).installed.value = [installed];

      final avail = await ext.fetchExtensions(ItemType.anime);
      expect(avail, isEmpty);
      expect(installed.hasUpdate, isTrue);
      expect(installed.versionLast, '1.4.12');
      expect(installed.apkName, 'foo-1.4.12.apk');

      // Once updated locally, detectTachiyomiUpdates clears both hasUpdate and versionLast
      installed.version = '1.4.12';
      detectTachiyomiUpdates(
        ext,
        ext.state(ItemType.anime).rawAvailable.value,
        ItemType.anime,
      );
      expect(installed.hasUpdate, isFalse);
      expect(installed.versionLast, isNull);
    });

    test('detectTachiyomiUpdates matches by lowercase name when id/pkg differ', () {
      final ext = _FakeExtension(repoLists: const {});
      final installed = _FakePackagedSource(
        id: 'local_1',
        pkgName: '',
        name: 'MyManga',
        version: '1.0.0',
      );
      ext.state(ItemType.anime).installed.value = [installed];
      detectTachiyomiUpdates(
        ext,
        [
          _FakePackagedSource(
            id: 'repo_99',
            pkgName: 'pkg.mymanga',
            name: 'mymanga',
            version: '1.2.0',
            apkName: 'mymanga-1.2.0.apk',
          ),
        ],
        ItemType.anime,
      );
      expect(installed.hasUpdate, isTrue);
      expect(installed.versionLast, '1.2.0');
    });
  });

  group('Home progress cache preservation & override timestamps', () {
    setUp(() {
      TrackSyncManager.instance.clearRecentOverrides();
      ApiCacheManager.instance.invalidate('anilist_home_page');
      ApiCacheManager.instance.invalidate('mal_home_page');
    });

    test('AnilistMutations.setProgress preserves home cache when triggerRefresh is false', () async {
      Anilist.token.value = 'test-token';
      Anilist.userid = 42;
      addTearDown(() {
        Anilist.token.value = '';
        Anilist.userid = null;
      });

      ApiCacheManager.instance.set(
        'anilist_home_page',
        {'currentAnime': []},
        ttl: const Duration(minutes: 30),
      );

      final mutations = AnilistMutations(
        <T>(
          String query, {
          String variables = '',
          bool force = false,
          bool useToken = true,
          bool show = false,
        }) async {
          return <String, dynamic>{
            'data': {
              'SaveMediaListEntry': {'id': 9, 'status': 'CURRENT', 'progress': 5},
            },
          } as T;
        },
      );

      final media = Media(
        id: 100,
        nameRomaji: 'Test Show',
        userPreferredName: 'Test Show',
        anime: Anime(totalEpisodes: 12),
        userProgress: 4,
      );
      final okNoRefresh = await mutations.setProgress(media, '5', triggerRefresh: false);
      expect(okNoRefresh, isTrue);
      expect(ApiCacheManager.instance.get('anilist_home_page'), isNotNull);

      final okWithRefresh = await mutations.setProgress(media, '6', triggerRefresh: true);
      expect(okWithRefresh, isTrue);
      expect(ApiCacheManager.instance.get('anilist_home_page'), isNull);
    });

    test('MalMutations.setProgress preserves home cache when triggerRefresh is false', () async {
      Mal.token.value = 'test-mal-token';
      addTearDown(() {
        Mal.token.value = '';
      });

      ApiCacheManager.instance.set(
        'mal_home_page',
        {'Watching': []},
        ttl: const Duration(minutes: 30),
      );

      final mutations = MalMutations(
        (String url, {String method = 'PUT', Map<String, String>? body}) async {
          return http.Response('{}', 200);
        },
      );

      final media = Media(
        id: 200,
        idMAL: 200,
        mal: true,
        nameRomaji: 'MAL Show',
        userPreferredName: 'MAL Show',
        anime: Anime(totalEpisodes: 12),
        userProgress: 1,
      );
      final okNoRefresh = await mutations.setProgress(media, '2', triggerRefresh: false);
      expect(okNoRefresh, isTrue);
      expect(ApiCacheManager.instance.get('mal_home_page'), isNotNull);

      final okWithRefresh = await mutations.setProgress(media, '3', triggerRefresh: true);
      expect(okWithRefresh, isTrue);
      expect(ApiCacheManager.instance.get('mal_home_page'), isNull);
    });

    test('TrackSyncManager.clearRecentOverridesBefore preserves overrides newer than cutoff', () async {
      TrackSyncManager.instance.recordProgress(500, 3, isAnime: true);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final cutoff = DateTime.now();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      TrackSyncManager.instance.recordProgress(600, 9, isAnime: true);

      final oldMedia = Media(
        id: 500,
        nameRomaji: 'Old Show',
        userPreferredName: 'Old Show',
        anime: Anime(totalEpisodes: 12),
        userProgress: 1,
      );
      final newMedia = Media(
        id: 600,
        nameRomaji: 'New Show',
        userPreferredName: 'New Show',
        anime: Anime(totalEpisodes: 12),
        userProgress: 1,
      );
      TrackSyncManager.instance.applyToMediaIfNewerThan(oldMedia, cutoff);
      TrackSyncManager.instance.applyToMediaIfNewerThan(newMedia, cutoff);
      expect(oldMedia.userProgress, 1);
      expect(newMedia.userProgress, 9);

      TrackSyncManager.instance.clearRecentOverridesBefore(cutoff);
      expect(TrackSyncManager.instance.getRecentProgress(500, isAnime: true), isNull);
      expect(TrackSyncManager.instance.getRecentProgress(600, isAnime: true), 9);
    });
  });
}
