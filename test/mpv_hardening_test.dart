import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:weebverse/Screens/Anime/Player/Platform/BaseVideoPlayer.dart';
import 'package:weebverse/Screens/Anime/Player/Platform/MediaKitPlayer.dart';
import 'package:weebverse_extension_bridge/Models/Video.dart' as v;

class _FakePlayer extends BaseVideoPlayer {
  _FakePlayer() : super(BoxFit.contain.obs, null);
  bool disposed = false;
  bool torrentCleanupAttempted = false;

  @override
  void dispose() {
    disposed = true;
    scheduleTorrentCleanup();
    super.dispose();
  }

  @override
  Future<void> stopTorrentImmediately() async {
    torrentCleanupAttempted = true;
  }

  @override
  Future<void> open(v.Video video, Duration duration, {String? episodeNumber}) async {}

  @override
  void listenToPlayerStream() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('MediaKitPlayer.computeDiskCacheBudget', () {
    test('uses full 1 GiB / 256 MiB disk cache when available space is unknown', () {
      final budget = MediaKitPlayer.computeDiskCacheBudget(null);
      expect(budget.useDisk, isTrue);
      expect(budget.maxBytes, 1024 * 1024 * 1024);
      expect(budget.backBytes, 256 * 1024 * 1024);
    });

    test('falls back to bounded RAM cache when disk space is critically low (<64 MiB)', () {
      final budget = MediaKitPlayer.computeDiskCacheBudget(32 * 1024 * 1024);
      expect(budget.useDisk, isFalse);
      expect(budget.maxBytes, 64 * 1024 * 1024);
      expect(budget.backBytes, 32 * 1024 * 1024);
    });

    test('clamps forward and back disk budgets proportionally to free space', () {
      final mid = MediaKitPlayer.computeDiskCacheBudget(200 * 1024 * 1024);
      expect(mid.useDisk, isTrue);
      expect(mid.maxBytes, 200 * 1024 * 1024);
      expect(mid.backBytes, 50 * 1024 * 1024);

      final huge = MediaKitPlayer.computeDiskCacheBudget(10 * 1024 * 1024 * 1024);
      expect(huge.useDisk, isTrue);
      expect(huge.maxBytes, 1024 * 1024 * 1024);
      expect(huge.backBytes, 256 * 1024 * 1024);
    });
  });

  group('MediaKitPlayer.classifyMpvError', () {
    test('detects hardware/decoder errors for automatic software fallback', () {
      expect(
        MediaKitPlayer.classifyMpvError('vd: Error using hardware decoding (mediacodec)'),
        MpvErrorAction.fallbackToSoftware,
      );
      expect(
        MediaKitPlayer.classifyMpvError('hwdec: vaapi failed to initialize'),
        MpvErrorAction.fallbackToSoftware,
      );
      expect(
        MediaKitPlayer.classifyMpvError('Could not open codec h264_d3d11va'),
        MpvErrorAction.fallbackToSoftware,
      );
      expect(
        MediaKitPlayer.classifyMpvError('videotoolbox decoder init failed'),
        MpvErrorAction.fallbackToSoftware,
      );
    });

    test('detects fatal stream/open errors', () {
      expect(
        MediaKitPlayer.classifyMpvError('Failed to open https://example.com/ep1.m3u8'),
        MpvErrorAction.fatal,
      );
      expect(
        MediaKitPlayer.classifyMpvError('HTTP error 403 Forbidden'),
        MpvErrorAction.fatal,
      );
      expect(
        MediaKitPlayer.classifyMpvError('Invalid data found when processing input'),
        MpvErrorAction.fatal,
      );
      expect(
        MediaKitPlayer.classifyMpvError('Protocol not found'),
        MpvErrorAction.fatal,
      );
    });

    test('ignores benign warnings', () {
      expect(MediaKitPlayer.classifyMpvError(''), MpvErrorAction.ignore);
      expect(
        MediaKitPlayer.classifyMpvError('Subtitle timestamp out of order'),
        MpvErrorAction.ignore,
      );
    });
  });

  group('MPV decoder profiles & fallback lifecycle', () {
    test('buildDecoderList exposes all expected decoders with valid platform values', () {
      final decoders = MediaKitPlayer.buildDecoderList();
      final ids = decoders.map((d) => d.id).toList();
      expect(ids, ['auto-safe', 'auto', 'hw', 'hw-plus', 'sw']);
      final sw = decoders.firstWhere((d) => d.id == 'sw');
      expect(sw.androidDecoder, 'no');
      expect(sw.iosDecoder, 'no');
      expect(sw.desktopDecoder, 'no');
    });

    test('disposeWithoutStoppingTorrent preserves torrent stream during fallback handoff', () {
      final fallbackSource = _FakePlayer();
      fallbackSource.disposeWithoutStoppingTorrent();
      expect(fallbackSource.disposed, isTrue);
      expect(fallbackSource.torrentCleanupAttempted, isFalse);

      final normalExit = _FakePlayer();
      normalExit.dispose();
      expect(normalExit.disposed, isTrue);
      expect(normalExit.torrentCleanupAttempted, isTrue);
    });
  });
}
