import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:weebverse/Api/Anilist/Screen/AnilistHomeScreen.dart';
import 'package:weebverse/Api/MyAnimeList/Screen/MalHomeScreen.dart';
import 'package:weebverse/Api/Simkl/SimklSyncManager.dart';
import 'package:weebverse/DataClass/Anime.dart';
import 'package:weebverse/DataClass/Media.dart';
import 'package:weebverse/Screens/Anime/Player/Platform/BaseVideoPlayer.dart';
import 'package:weebverse/Services/ApiCacheManager.dart';
import 'package:weebverse/Services/TrackSyncManager.dart';
import 'package:weebverse_extension_bridge/Models/Video.dart';

class _StubExoPlayer extends BaseVideoPlayer {
  _StubExoPlayer() : super(BoxFit.contain.obs, null);
  @override
  Future<void> open(Video video, Duration duration, {String? episodeNumber}) async {}
  @override
  void listenToPlayerStream() {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    TrackSyncManager.instance.clearRecentOverrides();
    SimklSyncManager.instance.clear();
    ApiCacheManager.instance.clear();
    Get.reset();
  });

  group('Subtitle normalization & deduplication', () {
    test('rejects empty, literal null, and image/sprite URLs', () {
      expect(normalizeSubtitleUrl(null), isNull);
      expect(normalizeSubtitleUrl('   '), isNull);
      expect(normalizeSubtitleUrl('null'), isNull);
      expect(normalizeSubtitleUrl('https://cdn.example.com/thumbs.jpg'), isNull);
      expect(normalizeSubtitleUrl('https://cdn.example.com/sprite.webp?v=1'), isNull);
      expect(normalizeSubtitleUrl('//cdn.example.com/sub.vtt'), 'https://cdn.example.com/sub.vtt');
    });

    test('canonicalSubtitleKey collapses scheme/host/slash/fragment/query variants', () {
      final a = canonicalSubtitleKey('http://CDN.Example.com/subs/en.vtt/?b=2&utm_source=x&a=1#top');
      final b = canonicalSubtitleKey('https://cdn.example.com:443/subs//en.vtt?a=1&b=2');
      expect(a, equals(b));
      expect(canonicalSubtitleKey('42'), 'id:42');
    });

    test('canonicalSubtitleLabel maps aliases while preserving qualifiers', () {
      expect(canonicalSubtitleLabel('eng'), 'English');
      expect(canonicalSubtitleLabel('en-US'), 'English (US)');
      expect(canonicalSubtitleLabel('eng - CC'), 'English (CC)');
      expect(canonicalSubtitleLabel('English (English)'), 'English');
      expect(canonicalSubtitleLabel('null'), 'Subtitle');
      expect(canonicalSubtitleLabel(''), 'Subtitle');
      expect(canonicalSubtitleLabel('pob'), 'Portuguese (BR)');
    });

    test('deduplicateTracks collapses normalized duplicates, keeps richer real label and metadata', () {
      final deduped = deduplicateTracks([
        Track(
          file: 'http://cdn.example.com/en.vtt?b=2&a=1',
          label: 'en',
          langTag: 'en',
        ),
        Track(
          file: 'https://cdn.example.com/en.vtt/?a=1&b=2&utm_medium=web',
          label: 'English (SDH)',
          originalName: 'English (SDH)',
          headers: const {'Referer': 'https://subs.example/'},
        ),
        Track(file: 'https://cdn.example.com/thumb.png', label: 'Thumbnails'),
        Track(file: 'null', label: 'Broken'),
        Track(file: 'https://cdn.example.com/jp.srt', label: 'jpn'),
      ]);
      expect(deduped, hasLength(2));
      expect(deduped[0].label, 'English (SDH)');
      expect(deduped[0].originalName, 'English (SDH)');
      expect(deduped[0].langTag, 'en');
      expect(deduped[0].headers, {'Referer': 'https://subs.example/'});
      expect(deduped[1].label, 'jpn');
      expect(deduped[1].originalName, 'jpn');
    });

    test('Track.fromJson preserves originalName, nameSuffix, langTag, and headers', () {
      final track = Track.fromJson({
        'url': 'https://cdn.example.com/sub.vtt',
        'label': 'en',
        'originalName': 'English - OpenSubs [HI]',
        'nameSuffix': '(2)',
        'langTag': 'en',
        'headers': {'Referer': 'https://ref.example/', 'Empty': '  '},
      });
      expect(track.file, 'https://cdn.example.com/sub.vtt');
      expect(track.label, 'English - OpenSubs [HI]');
      expect(track.originalName, 'English - OpenSubs [HI]');
      expect(track.nameSuffix, '(2)');
      expect(track.langTag, 'en');
      expect(track.headers, {'Referer': 'https://ref.example/'});
      final roundTrip = Track.fromJson(track.toJson());
      expect(roundTrip.originalName, 'English - OpenSubs [HI]');
      expect(roundTrip.headers, {'Referer': 'https://ref.example/'});
    });

    test('isEnglishSubtitleMeta uses word boundaries and strips query params', () {
      expect(BaseVideoPlayer.isEnglishSubtitleMeta(label: 'Bengali'), isFalse);
      expect(BaseVideoPlayer.isEnglishSubtitleMeta(label: 'Avengers'), isFalse);
      expect(BaseVideoPlayer.isEnglishSubtitleMeta(label: 'Challenge'), isFalse);
      expect(BaseVideoPlayer.isEnglishSubtitleMeta(uri: 'https://cdn.test/bengali.vtt'), isFalse);
      expect(BaseVideoPlayer.isEnglishSubtitleMeta(label: 'English'), isTrue);
      expect(BaseVideoPlayer.isEnglishSubtitleMeta(lang: 'eng'), isTrue);
      expect(BaseVideoPlayer.isEnglishSubtitleMeta(lang: 'en-US'), isTrue);
      expect(
        BaseVideoPlayer.isEnglishSubtitleMeta(uri: 'https://cdn.test/ep1.en.vtt?token=abc'),
        isTrue,
      );
      expect(
        BaseVideoPlayer.isEnglishSubtitleMeta(uri: 'https://cdn.test/ep1.eng.ass'),
        isTrue,
      );
    });

    test('setSubtitleOffsetMs clamps to [-30000, 30000] and formats cleanly', () async {
      final player = _StubExoPlayer();
      await player.setSubtitleOffsetMs(50000);
      expect(player.subtitleOffsetMs.value, 30000);
      await player.setSubtitleOffsetMs(-99999);
      expect(player.subtitleOffsetMs.value, -30000);
      await player.setSubtitleOffsetMs(-250);
      expect(player.subtitleOffsetMs.value, -250);
      expect(BaseVideoPlayer.formatSubtitleOffset(0), '0.00s');
      expect(BaseVideoPlayer.formatSubtitleOffset(1250), '+1.25s');
      expect(BaseVideoPlayer.formatSubtitleOffset(-250), '-0.25s');
    });
  });

  group('TorrServer URL detection', () {
    test('matches localhost TorrServer URLs only, not remote /stream/ paths', () {
      final player = _StubExoPlayer();
      expect(player.isTorrServerStreamUrl('http://127.0.0.1:8090/stream?hash=abc'), isTrue);
      expect(player.isTorrServerStreamUrl('http://localhost:41001/stream/file.mkv'), isTrue);
      expect(player.isTorrServerStreamUrl('https://cdn.example.com/stream/master.m3u8'), isFalse);
    });
  });

  group('Home progress write-through cache & parsing', () {
    test('SimklSyncManager.parseSeasonAndEpisode handles prefixed labels', () {
      final show = Media(
        id: 1,
        nameRomaji: 'Show',
        userPreferredName: 'Show',
        simkl: true,
        simklType: 'shows',
      );
      expect(SimklSyncManager.parseSeasonAndEpisode(show, 'S2E5'), (season: 2, episode: 5));
      expect(SimklSyncManager.parseSeasonAndEpisode(show, 'Ep 7'), (season: 1, episode: 7));
      expect(SimklSyncManager.parseSeasonAndEpisode(show, 'Episode 12'), (season: 1, episode: 12));
    });

    test('TrackSyncManager applies non-monotonic snapshot overrides cleanly', () {
      final media = Media(
        id: 500,
        idMAL: 900,
        nameRomaji: 'Show A',
        userPreferredName: 'Show A',
        mal: false,
        anime: Anime(),
        userProgress: 12,
        userStatus: 'COMPLETED',
      );
      TrackSyncManager.instance.recordProgress(500, 1, isAnime: true);
      TrackSyncManager.instance.applyToMedia(media);
      expect(media.userProgress, 1);

      // Ensure ApiCacheManager remainingTtl preserves expiry window cleanly.
      ApiCacheManager.instance.set(
        'test_home_ttl',
        {'ok': true},
        ttl: const Duration(minutes: 10),
      );
      final rem = ApiCacheManager.instance.remainingTtl('test_home_ttl');
      expect(rem, isNotNull);
      expect(rem!.inSeconds, greaterThan(500));

      // Ensure AniList vs MAL numeric ID collision does not corrupt unrelated show
      final anilistItem = Media(
        id: 123,
        nameRomaji: 'AL Show',
        userPreferredName: 'AL Show',
        mal: false,
        anime: Anime(),
        userProgress: 4,
      );
      final malItem = Media(
        id: 123,
        nameRomaji: 'MAL Show',
        userPreferredName: 'MAL Show',
        mal: true,
        anime: Anime(),
        userProgress: 9,
      );
      TrackSyncManager.instance.applyToMedia(anilistItem);
      expect(anilistItem.userProgress, 4);
      expect(malItem.userProgress, 9);
      expect(Get.isRegistered<AnilistHomeScreen>(), isFalse);
      expect(Get.isRegistered<MalHomeScreen>(), isFalse);
    });
  });
}
