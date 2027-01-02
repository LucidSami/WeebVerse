import 'dart:async';
import 'dart:io';
import 'package:collection/collection.dart';
import 'package:weebverse/Functions/Function.dart';
import 'package:weebverse/Preferences/IsarDataClasses/DefaultPlayerSettings/DefaultPlayerSettings.dart';
import 'package:weebverse/Preferences/PrefManager.dart';
import '../MpvConfig.dart';
import '../SubtitleFetcher.dart';
import '../VideoCacheManager.dart';
import 'package:weebverse_extension_bridge/AddonManager.dart';
import 'package:weebverse_extension_bridge/Engines/TorrentEngine/LibTorrentAddon.dart';
import 'package:weebverse_extension_bridge/Models/Video.dart' as v;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import 'BaseVideoPlayer.dart';

class MPVDecoder {
  final String id;
  final String name;
  final String androidDecoder;
  final String iosDecoder;
  //maybe split in to Linux, MacOS and Windows later?
  final String desktopDecoder;

  MPVDecoder({
    required this.id,
    required this.name,
    required this.androidDecoder,
    required this.iosDecoder,
    required this.desktopDecoder,
  });

  String getDecoderForPlatform() {
    if (Platform.isAndroid) {
      return androidDecoder;
    } else if (Platform.isIOS) {
      return iosDecoder;
    } else {
      return desktopDecoder;
    }
  }
}

enum MpvErrorAction { ignore, fallbackToSoftware, fatal }

class MpvDiskCacheBudget {
  final bool useDisk;
  final int maxBytes;
  final int backBytes;

  const MpvDiskCacheBudget({
    required this.useDisk,
    required this.maxBytes,
    required this.backBytes,
  });
}

class MediaKitPlayer extends BaseVideoPlayer {
  static const int _oneGiB = 1024 * 1024 * 1024;
  static const int _256MiB = 256 * 1024 * 1024;
  static const int _64MiB = 64 * 1024 * 1024;
  static const int _32MiB = 32 * 1024 * 1024;

  final void Function(String code, String message)? onPlaybackError;

  late Player player;
  late VideoController videoController;

  List<MPVDecoder>? supportedDecoders;
  Rx<MPVDecoder?> currentDecoder = Rx<MPVDecoder?>(null);
  bool _disposed = false;
  bool _chapterObserverAttached = false;
  bool _swFallbackAttempted = false;
  bool _fatalErrorReported = false;
  int _openGeneration = 0;
  int _subSwitchGeneration = 0;
  String? _subSessionId;
  List<v.Track> _englishSubCandidates = const [];
  final Set<String> _failedSubUris = {};
  bool _manualSubSelected = false;
  bool _autoFailoverRunning = false;
  String? _activeExternalLocalPath;
  String? _activeExternalOriginalUri;
  String? _activeExternalLabel;
  v.Track? _pendingExternalSub;
  String? _currentSessionCacheDir;
  v.Video? _lastVideo;
  String? _lastEpisodeNumber;

  /// Computes a safe forward/back demuxer disk budget from available disk space
  /// (keeps >=512 MB free on Android via [VideoCacheManager.getAvailableDiskBytes]).
  static MpvDiskCacheBudget computeDiskCacheBudget(int? availableDiskBytes) {
    if (availableDiskBytes == null) {
      return const MpvDiskCacheBudget(
        useDisk: true,
        maxBytes: _oneGiB,
        backBytes: _256MiB,
      );
    }
    if (availableDiskBytes < _64MiB) {
      return const MpvDiskCacheBudget(
        useDisk: false,
        maxBytes: _64MiB,
        backBytes: _32MiB,
      );
    }
    final maxBytes = availableDiskBytes.clamp(_64MiB, _oneGiB);
    final backBytes = (maxBytes ~/ 4).clamp(_32MiB, _256MiB);
    return MpvDiskCacheBudget(
      useDisk: true,
      maxBytes: maxBytes,
      backBytes: backBytes,
    );
  }

  /// Classifies libmpv/FFmpeg log errors for automatic software decoding fallback
  /// and fatal load-error reporting without spamming on benign warnings.
  static MpvErrorAction classifyMpvError(String rawMessage) {
    final msg = rawMessage.toLowerCase().trim();
    if (msg.isEmpty) return MpvErrorAction.ignore;

    if (msg.contains('hwdec') ||
        msg.contains('mediacodec') ||
        msg.contains('videotoolbox') ||
        msg.contains('vaapi') ||
        msg.contains('d3d11va') ||
        msg.contains('nvdec') ||
        msg.contains('cuda') ||
        msg.contains('hardware decoding') ||
        msg.contains('decoder init') ||
        msg.contains('could not open codec') ||
        msg.contains('error while decoding')) {
      return MpvErrorAction.fallbackToSoftware;
    }

    if (msg.contains('failed to open') ||
        msg.contains('error opening') ||
        msg.contains('cannot open') ||
        msg.contains('http error 403') ||
        msg.contains('http error 404') ||
        msg.contains('http error 410') ||
        msg.contains('http error 451') ||
        msg.contains('http error 5') ||
        msg.contains('server returned 4') ||
        msg.contains('server returned 5') ||
        msg.contains('no such file or directory') ||
        msg.contains('protocol not found') ||
        msg.contains('invalid data found when processing input') ||
        msg.contains('could not recognize file format') ||
        msg.contains('failed to recognize file format')) {
      return MpvErrorAction.fatal;
    }

    return MpvErrorAction.ignore;
  }

  static List<MPVDecoder> buildDecoderList() {
    return [
      MPVDecoder(
        id: "auto-safe",
        name: "Auto Safe",
        androidDecoder: "auto-safe",
        iosDecoder: "auto-safe",
        desktopDecoder: "auto-safe",
      ),
      MPVDecoder(
        id: "auto",
        name: "Auto",
        androidDecoder: "auto",
        iosDecoder: "auto",
        desktopDecoder: "auto",
      ),
      MPVDecoder(
        id: "hw",
        name: "Hardware (Copy)",
        androidDecoder: "mediacodec-copy",
        iosDecoder: "videotoolbox-copy",
        desktopDecoder: "auto-copy",
      ),
      MPVDecoder(
        id: "hw-plus",
        name: "Hardware Plus",
        androidDecoder: "mediacodec",
        iosDecoder: "videotoolbox",
        desktopDecoder: "auto",
      ),
      MPVDecoder(
        id: "sw",
        name: "Software",
        androidDecoder: "no",
        iosDecoder: "no",
        desktopDecoder: "no",
      ),
    ];
  }

  String _loadPreferredDecoderId() {
    try {
      final raw = loadData(PrefName.mpvDecoder);
      if (raw.trim().isNotEmpty) return raw.trim();
    } catch (_) {}
    return 'default';
  }

  MPVDecoder? _resolveDecoderById(String id) {
    final list = supportedDecoders;
    if (list == null || list.isEmpty) return null;
    if (id == 'default') {
      final defaultId = Platform.isAndroid ? 'auto-safe' : 'auto';
      return list.firstWhereOrNull((d) => d.id == defaultId) ?? list.first;
    }
    return list.firstWhereOrNull((d) => d.id == id);
  }

  VideoControllerConfiguration getPlatformConfig({String? hwdecOverride}) {
    return VideoControllerConfiguration(hwdec: hwdecOverride);
  }

  MediaKitPlayer(
    super.resizeMode,
    PlayerSettings super.settings, {
    this.onPlaybackError,
  }) {
    player = Player(
      configuration: const PlayerConfiguration(
        logLevel: kDebugMode ? MPVLogLevel.warn : MPVLogLevel.error,
        bufferSize: _64MiB,
      ),
    );

    String? hwdecOverride;
    if (player.platform is NativePlayer) {
      supportedDecoders = buildDecoderList();
      final prefId = _loadPreferredDecoderId();
      final selected = _resolveDecoderById(prefId);
      currentDecoder.value = selected;
      // Leave hwdec null for 'default' so media_kit keeps its emulator SW-render safety check.
      if (prefId != 'default' && selected != null) {
        hwdecOverride = selected.getDecoderForPlatform();
      }
    }

    videoController = VideoController(
      player,
      configuration: getPlatformConfig(hwdecOverride: hwdecOverride),
    );
  }

  bool _isLocalOrLocalhostUrl(String url) {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return true;
    final lower = trimmed.toLowerCase();
    if (lower.startsWith('file://') || lower.startsWith('/')) return true;
    final uri = Uri.tryParse(trimmed);
    if (uri == null) return false;
    final host = uri.host.toLowerCase();
    return host == '127.0.0.1' ||
        host == 'localhost' ||
        host == '::1' ||
        host == '0.0.0.0';
  }

  Future<void> _trySetNativeProperty(String key, String value) async {
    try {
      await _setNativeProperty(key, value);
    } catch (e) {
      debugPrint("MPV property $key=$value skipped: $e");
    }
  }

  Future<void> _configureNativePlayerCaching({
    required bool isLocalOrLocalhost,
    String? sessionCacheDir,
    int? availableDiskBytes,
  }) async {
    if (player.platform is! NativePlayer) return;
    await _trySetNativeProperty("profile", "fast");
    await _trySetNativeProperty("video-sync", "audio");
    await _trySetNativeProperty("initial-audio-sync", "yes");
    await _trySetNativeProperty("demuxer-thread", "yes");
    await _trySetNativeProperty("network-timeout", "30");
    await _trySetNativeProperty("stream-buffer-size", "1048576");
    await _trySetNativeProperty("demuxer-hysteresis-secs", "10");
    await _trySetNativeProperty(
      "stream-lavf-o",
      "reconnect=1,reconnect_streamed=1,reconnect_delay_max=5,rw_timeout=30000000",
    );
    await _trySetNativeProperty(
      "demuxer-lavf-o",
      "seg_max_retry=10,http_persistent=1,strict=experimental,allowed_extensions=ALL,reconnect=1,reconnect_streamed=1,reconnect_delay_max=5,rw_timeout=30000000",
    );
    await _trySetNativeProperty("cache-pause", "yes");
    await _trySetNativeProperty("cache-pause-initial", "yes");
    await _trySetNativeProperty("cache-pause-wait", "2");
    await _trySetNativeProperty("force-seekable", "yes");
    await _trySetNativeProperty("hr-seek", "yes");

    final budget = computeDiskCacheBudget(availableDiskBytes);
    final useDiskCache = !isLocalOrLocalhost && budget.useDisk && sessionCacheDir != null && sessionCacheDir.isNotEmpty;

    if (!useDiskCache) {
      // Avoid double disk caching for TorrServer / Aniyomi localhost / local files,
      // or when available storage is critically low.
      await _trySetNativeProperty("cache", "auto");
      await _trySetNativeProperty("cache-on-disk", "no");
      await _trySetNativeProperty("demuxer-readahead-secs", "60");
      await _trySetNativeProperty("cache-secs", "60");
      await _trySetNativeProperty("demuxer-max-bytes", "$_64MiB");
      await _trySetNativeProperty("demuxer-max-back-bytes", "$_32MiB");
    } else {
      // Aggressive full-episode disk-backed preloading with bounded RAM metadata.
      await _trySetNativeProperty("cache", "yes");
      await _trySetNativeProperty("cache-on-disk", "yes");
      if (!Platform.isWindows) {
        await _trySetNativeProperty("demuxer-cache-unlink-files", "immediate");
      }
      await _trySetNativeProperty("demuxer-cache-dir", sessionCacheDir);
      await _trySetNativeProperty("demuxer-readahead-secs", "14400");
      await _trySetNativeProperty("cache-secs", "14400");
      await _trySetNativeProperty("demuxer-max-bytes", "${budget.maxBytes}");
      await _trySetNativeProperty("demuxer-max-back-bytes", "${budget.backBytes}");
    }

    await _trySetNativeProperty("framedrop", "vo");
    await _trySetNativeProperty("vd-lavc-framedrop", "nonkey");

    // media_kit defaults `sub-visibility` to `no` when `PlayerConfiguration.libass`
    // is false; explicitly enable text cue extraction for SRT/VTT/ASS/TTML.
    final showSub = (settings is PlayerSettings) ? settings.showSubtitle : true;
    await _trySetNativeProperty("sub-visibility", showSub ? "yes" : "no");
    await _trySetNativeProperty("secondary-sub-visibility", showSub ? "yes" : "no");
    await _trySetNativeProperty("sub-auto", "no");
    await _trySetNativeProperty(
      "sub-delay",
      (subtitleOffsetMs.value / 1000.0).toStringAsFixed(3),
    );

    // Apply custom MPV config if enabled in player settings
    await _applyCustomMpvConfig();
  }

  Future<void> _applyCustomMpvConfig() async {
    if (player.platform is! NativePlayer) return;
    try {
      final useCustom = loadData(PrefName.useCustomMpvConfig);
      if (!useCustom) return;

      final configPath = await MpvConf.getMpvConfigPath();
      final configFile = File(configPath);
      if (!await configFile.exists()) return;

      final lines = await configFile.readAsLines();
      for (var line in lines) {
        line = line.trim();
        if (line.isEmpty || line.startsWith('#')) continue;

        final idx = line.indexOf('=');
        String key;
        String val;
        if (idx != -1) {
          key = line.substring(0, idx).trim();
          val = line.substring(idx + 1).trim();
        } else {
          key = line.trim();
          val = "yes";
        }

        // Filter out properties that break Flutter texture rendering on Android
        final lowerKey = key.toLowerCase();
        if (Platform.isAndroid &&
            (lowerKey == 'vo' || lowerKey == 'hwdec' || lowerKey == 'gpu-context')) {
          debugPrint("Skipping unsafe custom mpv config key on Android: $key");
          continue;
        }

        try {
          await _setNativeProperty(key, val);
          debugPrint("Applied custom mpv config: $key=$val");
        } catch (err) {
          debugPrint("Failed to set mpv property $key=$val: $err");
        }
      }
    } catch (e) {
      debugPrint("Error applying custom mpv config: $e");
    }
  }

  @override
  Future<void> pause() => videoController.player.pause();

  @override
  Future<void> play() => videoController.player.play();

  @override
  Future<void> playOrPause() => videoController.player.playOrPause();

  @override
  Future<void> seek(Duration duration) => videoController.player.seek(duration);

  @override
  Future<void> seekFast(Duration duration) async {
    if (player.platform is NativePlayer) {
      await nativeCommand([
        'seek',
        duration.inSeconds.toString(),
        'absolute+keyframes',
      ]);
    } else {
      await seek(duration);
    }
  }

  @override
  Future<void> stepFrame(bool forward) async {
    if (player.platform is NativePlayer) {
      await nativeCommand([
        forward ? 'frame-step' : 'frame-back-step',
        '1',
        'seek',
      ]);
    }
  }

  @override
  Future<void> setRate(double rate) => videoController.player.setRate(rate);

  @override
  Future<void> setVolume(double volume) =>
      videoController.player.setVolume(volume);

  @override
  Future<void> open(
    v.Video video,
    Duration duration, {
    String? episodeNumber,
  }) => _openInternal(video, duration, episodeNumber: episodeNumber, isRetry: false);

  Future<void> _openInternal(
    v.Video video,
    Duration duration, {
    String? episodeNumber,
    required bool isRetry,
  }) async {
    final gen = ++_openGeneration;
    _subSwitchGeneration++;
    _lastVideo = video;
    _lastEpisodeNumber = episodeNumber;
    if (!isRetry) {
      _swFallbackAttempted = false;
      _fatalErrorReported = false;
    }
    _manualSubSelected = false;
    _autoFailoverRunning = false;
    _failedSubUris.clear();
    _activeExternalLocalPath = null;
    _activeExternalOriginalUri = null;
    _activeExternalLabel = null;
    currentSubtitleUri.value = null;
    currentSubtitleLanguage.value = null;
    isBuffering.value = true;
    isCompleted.value = false;
    clearSubtitles();

    final oldSubSession = _subSessionId;
    _subSessionId = '${DateTime.now().microsecondsSinceEpoch}_$gen';
    if (oldSubSession != null) {
      unawaited(SubtitleFetcher.clearSessionDir(oldSubSession));
    }

    final showSub = (settings is PlayerSettings) ? settings.showSubtitle : true;
    _englishSubCandidates = showSub
        ? BaseVideoPlayer.buildEnglishSubtitleCandidates(video.subtitles)
        : const [];
    _pendingExternalSub = _englishSubCandidates.firstOrNull;
    subtitleSelectionInProgress = showSub && _englishSubCandidates.isNotEmpty;

    final url = await resolvePlaybackUrl(video, episodeNumber: episodeNumber);
    if (_disposed || gen != _openGeneration) return;

    final isLocalOrLocalhost = _isLocalOrLocalhostUrl(url);
    final previousSessionDir = _currentSessionCacheDir;
    int? availableDiskBytes;
    String? newSessionDir;
    if (!isLocalOrLocalhost) {
      availableDiskBytes = await VideoCacheManager().getAvailableDiskBytes();
      if (_disposed || gen != _openGeneration) return;
      final budget = computeDiskCacheBudget(availableDiskBytes);
      if (budget.useDisk) {
        newSessionDir = await VideoCacheManager().createSessionCacheDir();
        if (_disposed || gen != _openGeneration) {
          unawaited(VideoCacheManager().clearSessionCache(newSessionDir));
          return;
        }
      }
    }
    _currentSessionCacheDir = newSessionDir;

    await _configureNativePlayerCaching(
      isLocalOrLocalhost: isLocalOrLocalhost,
      sessionCacheDir: newSessionDir,
      availableDiskBytes: availableDiskBytes,
    );
    if (_disposed || gen != _openGeneration) return;

    await videoController.player.open(
      Media(url, start: duration, httpHeaders: video.headers),
    );
    if (previousSessionDir != null) {
      unawaited(VideoCacheManager().clearSessionCache(previousSessionDir));
    }
    if (_disposed || gen != _openGeneration) return;

    _pendingExternalSub = null;
    if (!showSub) {
      subtitleSelectionInProgress = false;
      await resetSubtitle();
    } else if (_englishSubCandidates.isNotEmpty) {
      unawaited(_tryNextEnglishSubtitleCandidate(gen));
    } else {
      subtitleSelectionInProgress = false;
    }

    final externalAudios = (video.audios ?? const <v.Track>[])
        .where((a) => a.file != null && a.file!.trim().isNotEmpty && int.tryParse(a.file!.trim()) == null)
        .toList();
    if (externalAudios.isNotEmpty) {
      // Wait briefly for demuxer track probe before attaching external audio streams.
      Future.delayed(const Duration(milliseconds: 600), () async {
        if (_disposed || gen != _openGeneration) return;
        final hasEmbeddedAudio = videoController.player.state.tracks.audio
            .any((t) => t.id != 'auto' && t.id != 'no');
        if (!hasEmbeddedAudio) {
          final first = externalAudios.first;
          try {
            await setAudio(
              first.file!.trim(),
              first.label ?? 'Audio',
              true,
            );
          } catch (_) {}
        }
      });
    }
  }

  @override
  Future<void> switchTorrentFile(int fileId) async {
    final addon = Get.find<AddonManager>().get<LibtorrentAddon>();
    final streamUrl = await addon.switchFile(fileId);
    final updatedVideo = v.Video(
      _lastVideo?.title ?? 'Torrent Stream',
      streamUrl,
      _lastVideo?.quality ?? 'Default',
      headers: _lastVideo?.headers,
      subtitles: _lastVideo?.subtitles,
      audios: _lastVideo?.audios,
      timeStamps: _lastVideo?.timeStamps,
    );
    await open(
      updatedVideo,
      Duration.zero,
      episodeNumber: _lastEpisodeNumber,
    );
  }

  Future<void> _tryNextEnglishSubtitleCandidate(int openGen) async {
    if (_disposed ||
        openGen != _openGeneration ||
        _manualSubSelected ||
        _autoFailoverRunning) {
      return;
    }
    _autoFailoverRunning = true;
    subtitleSelectionInProgress = true;
    try {
      final video = _lastVideo;
      final sessionId = _subSessionId;
      if (video == null || sessionId == null) return;

      // Wait for libmpv to finish opening the file so `sub-add` isn't dropped during probe.
      final deadline = DateTime.now().add(const Duration(milliseconds: 6000));
      while (!_disposed &&
          openGen == _openGeneration &&
          !_manualSubSelected &&
          maxTime.value == Duration.zero &&
          !isPlaying.value &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }

      for (final candidate in _englishSubCandidates.take(10)) {
        if (_disposed || openGen != _openGeneration || _manualSubSelected) {
          return;
        }
        final origUri = candidate.file?.trim() ?? '';
        final key = v.canonicalSubtitleKey(origUri);
        if (origUri.isEmpty || _failedSubUris.contains(key)) continue;

        final resolved = await SubtitleFetcher.fetchAndNormalize(
          uri: origUri,
          label: candidate.label,
          videoUrl: video.url,
          videoHeaders: video.headers,
          trackHeaders: candidate.headers,
          sessionId: sessionId,
          timeout: const Duration(seconds: 7),
        );
        if (_disposed || openGen != _openGeneration || _manualSubSelected) {
          return;
        }
        if (resolved == null) {
          _failedSubUris.add(key);
          continue;
        }

        final label = candidate.label ?? 'Subtitle';
        try {
          if (player.platform is NativePlayer) {
            await _trySetNativeProperty("sub-visibility", "yes");
            await _trySetNativeProperty("secondary-sub-visibility", "yes");
          }
          _activeExternalLocalPath = resolved.localPath;
          _activeExternalOriginalUri = resolved.originalUri;
          _activeExternalLabel = label;
          currentSubtitleUri.value = resolved.originalUri;
          currentSubtitleLanguage.value = label;
          await videoController.player.setSubtitleTrack(
            SubtitleTrack.uri(
              resolved.localPath,
              title: label,
              language: resolved.language,
            ),
          );
          return;
        } catch (e) {
          debugPrint('MPV failed to attach subtitle candidate $origUri: $e');
          _failedSubUris.add(key);
          _activeExternalLocalPath = null;
          _activeExternalOriginalUri = null;
          _activeExternalLabel = null;
          currentSubtitleUri.value = null;
          currentSubtitleLanguage.value = null;
        }
      }

      // All external English candidates failed -> fallback to embedded English track if available.
      final embeddedEng =
          BaseVideoPlayer.selectPreferredEmbeddedEnglishTrack(subtitles);
      if (embeddedEng != null &&
          !_disposed &&
          openGen == _openGeneration &&
          !_manualSubSelected) {
        _activeExternalLocalPath = null;
        _activeExternalOriginalUri = null;
        _activeExternalLabel = null;
        if (player.platform is NativePlayer) {
          await _trySetNativeProperty("sub-visibility", "yes");
          await _trySetNativeProperty("secondary-sub-visibility", "yes");
        }
        await videoController.player.setSubtitleTrack(embeddedEng);
      }
    } finally {
      _autoFailoverRunning = false;
      subtitleSelectionInProgress = false;
    }
  }

  @override
  Future<void> setSubtitleOffsetMs(int offsetMs) async {
    final clamped = offsetMs.clamp(-30000, 30000);
    subtitleOffsetMs.value = clamped;
    if (player.platform is NativePlayer) {
      await _trySetNativeProperty(
        "sub-delay",
        (clamped / 1000.0).toStringAsFixed(3),
      );
    }
  }

  @override
  Future<void> setSubtitle(String subtitleUri, String language, bool isUri) async {
    final switchGen = ++_subSwitchGeneration;
    _manualSubSelected = true;
    subtitleSelectionInProgress = false;
    final cleanUri = subtitleUri.trim();
    if (cleanUri.isEmpty) return;

    if (player.platform is NativePlayer) {
      await _trySetNativeProperty("sub-visibility", "yes");
      await _trySetNativeProperty("secondary-sub-visibility", "yes");
    }

    if (!isUri) {
      _activeExternalLocalPath = null;
      _activeExternalOriginalUri = null;
      _activeExternalLabel = null;
      currentSubtitleUri.value = cleanUri;
      currentSubtitleLanguage.value = language;
      await videoController.player.setSubtitleTrack(
        SubtitleTrack(
          cleanUri,
          language,
          language,
          uri: false,
          data: false,
        ),
      );
      return;
    }

    final sessionId =
        _subSessionId ??= '${DateTime.now().microsecondsSinceEpoch}_$_openGeneration';
    final trackHeaders = _lastVideo?.subtitles
        ?.firstWhereOrNull(
          (t) => v.canonicalSubtitleKey(t.file) == v.canonicalSubtitleKey(cleanUri),
        )
        ?.headers;
    final loadingToastTimer = Timer(const Duration(milliseconds: 450), () {
      if (!_disposed && switchGen == _subSwitchGeneration) {
        snackString('Loading subtitle...');
      }
    });
    ResolvedSubtitle? resolved;
    try {
      resolved = await SubtitleFetcher.fetchAndNormalize(
        uri: cleanUri,
        label: language,
        videoUrl: _lastVideo?.url,
        videoHeaders: _lastVideo?.headers,
        trackHeaders: trackHeaders,
        sessionId: sessionId,
      );
    } finally {
      loadingToastTimer.cancel();
    }
    if (_disposed || switchGen != _subSwitchGeneration) return;

    if (resolved == null) {
      _activeExternalLocalPath = null;
      _activeExternalOriginalUri = null;
      _activeExternalLabel = null;
      currentSubtitleUri.value = null;
      currentSubtitleLanguage.value = null;
      clearSubtitles();
      snackString('Subtitle failed to load');
      return;
    }

    _activeExternalLocalPath = resolved.localPath;
    _activeExternalOriginalUri = cleanUri;
    _activeExternalLabel = language;
    currentSubtitleUri.value = cleanUri;
    currentSubtitleLanguage.value = language;
    try {
      await videoController.player.setSubtitleTrack(
        SubtitleTrack.uri(
          resolved.localPath,
          title: language,
          language: resolved.language,
        ),
      );
    } catch (e) {
      debugPrint('MPV manual setSubtitle failed: $e');
      _activeExternalLocalPath = null;
      _activeExternalOriginalUri = null;
      _activeExternalLabel = null;
      currentSubtitleUri.value = null;
      currentSubtitleLanguage.value = null;
      snackString('Subtitle failed to load');
    }
  }

  @override
  Future<void> resetSubtitle() async {
    _subSwitchGeneration++;
    _manualSubSelected = true;
    subtitleSelectionInProgress = false;
    _activeExternalLocalPath = null;
    _activeExternalOriginalUri = null;
    _activeExternalLabel = null;
    currentSubtitleUri.value = null;
    currentSubtitleLanguage.value = null;
    clearSubtitles();
    await videoController.player.setSubtitleTrack(SubtitleTrack.no());
  }

  @override
  Future<void> setAudio(String audioUri, String language, bool isUri) =>
      videoController.player.setAudioTrack(
        isUri
            ? AudioTrack.uri(audioUri, title: language)
            : AudioTrack(audioUri, language, language, uri: false),
      );

  final List<StreamSubscription<dynamic>> _playerSubscriptions = [];

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _openGeneration++;
    _pendingExternalSub = null;
    for (final sub in _playerSubscriptions) {
      sub.cancel();
    }
    _playerSubscriptions.clear();
    final sessionDir = _currentSessionCacheDir;
    _currentSessionCacheDir = null;
    final subSession = _subSessionId;
    _subSessionId = null;
    super.dispose();
    final disposeFuture = player.dispose();
    unawaited(SubtitleFetcher.clearSessionDir(subSession));
    scheduleTorrentCleanup();
    unawaited(
      disposeFuture
          .catchError((_) {})
          .whenComplete(() => VideoCacheManager().clearSessionCache(sessionDir)),
    );
  }

  Future<void> _handlePlayerError(String error) async {
    if (_disposed) return;
    final lowerErr = error.toLowerCase();
    final activeLocal = _activeExternalLocalPath?.toLowerCase();
    final isSubtitleErr =
        (activeLocal != null && activeLocal.isNotEmpty && lowerErr.contains(activeLocal)) ||
        lowerErr.contains('weebverse_subs') ||
        lowerErr.contains('cannot load subtitle') ||
        lowerErr.contains('error loading external subtitle') ||
        (lowerErr.contains('subtitle') &&
            (lowerErr.contains('fail') || lowerErr.contains('error') || lowerErr.contains('cannot')));
    if (isSubtitleErr) {
      final failedOrig = _activeExternalOriginalUri;
      if (failedOrig != null && failedOrig.isNotEmpty) {
        _failedSubUris.add(v.canonicalSubtitleKey(failedOrig));
      }
      _activeExternalLocalPath = null;
      _activeExternalOriginalUri = null;
      _activeExternalLabel = null;
      if (!_manualSubSelected &&
          ((settings is PlayerSettings) ? settings.showSubtitle : true)) {
        unawaited(_tryNextEnglishSubtitleCandidate(_openGeneration));
      } else {
        currentSubtitleUri.value = null;
        currentSubtitleLanguage.value = null;
        clearSubtitles();
        snackString('Subtitle failed to load');
      }
      return;
    }

    final action = classifyMpvError(error);
    if (action == MpvErrorAction.ignore) return;

    if (action == MpvErrorAction.fallbackToSoftware &&
        !_swFallbackAttempted &&
        currentDecoder.value?.id != 'sw' &&
        _lastVideo != null &&
        player.platform is NativePlayer) {
      final swDecoder = supportedDecoders?.firstWhereOrNull((d) => d.id == 'sw');
      if (swDecoder != null) {
        _swFallbackAttempted = true;
        final resumeAt = currentTime.value;
        try {
          await useDecoder(swDecoder);
          await _openInternal(
            _lastVideo!,
            resumeAt,
            episodeNumber: _lastEpisodeNumber,
            isRetry: true,
          );
          return;
        } catch (e) {
          debugPrint('MPV software decoder fallback failed: $e');
        }
      }
    }

    if (action == MpvErrorAction.fatal && !_fatalErrorReported) {
      _fatalErrorReported = true;
      isBuffering.value = false;
      isPlaying.value = false;
      debugPrint('MPV playback error: $error');
      onPlaybackError?.call('MPV_ERROR', error);
    }
  }

  @override
  void listenToPlayerStream() {
    for (final sub in _playerSubscriptions) {
      sub.cancel();
    }
    _playerSubscriptions.clear();
    _playerSubscriptions.addAll([
      videoController.player.stream.position.listen(currentTime.call),
      videoController.player.stream.duration.listen(maxTime.call),
      videoController.player.stream.buffer.listen(bufferingTime.call),
      videoController.player.stream.buffering.listen((buffering) {
        if (!_disposed) {
          isBuffering.value = buffering;
        }
      }),
      videoController.player.stream.completed.listen(isCompleted.call),
      videoController.player.stream.playing.listen(isPlaying.call),
      videoController.player.stream.subtitle.listen(
        (lines) => updateSubtitleCues(lines),
      ),
      videoController.player.stream.rate.listen(currentSpeed.call),
      videoController.player.stream.error.listen((err) {
        unawaited(_handlePlayerError(err));
      }),
      videoController.player.stream.tracks.listen((e) {
      subtitles.value = e.subtitle;
      audios.value = e.audio;

      final currentTrack = videoController.player.state.track.subtitle;
      final showSub = (settings is PlayerSettings) ? settings.showSubtitle : true;
      if (showSub &&
          _pendingExternalSub == null &&
          !subtitleSelectionInProgress &&
          (currentTrack == SubtitleTrack.auto() || currentTrack == SubtitleTrack.no()) &&
          (currentSubtitleUri.value == null || currentSubtitleUri.value!.isEmpty)) {
        final validTracks = e.subtitle.where(
          (t) => t != SubtitleTrack.auto() && t != SubtitleTrack.no(),
        );
        bool isEng(SubtitleTrack t) => BaseVideoPlayer.isEnglishSubtitleMeta(
              label: t.title,
              lang: t.language,
              uri: t.uri ? t.id : null,
            );

        final preferredTrack = validTracks.firstWhereOrNull(
              (t) => isEng(t) && !((t.title ?? '').toLowerCase().contains('sign')),
            ) ??
            validTracks.firstWhereOrNull((t) => isEng(t));
        if (preferredTrack != null) {
          videoController.player.setSubtitleTrack(preferredTrack);
        }
      }

      if (_pendingExternalSub == null) {
        _updateSubtitleTrack(videoController.player.state.track.subtitle);
      }
      }),
      videoController.player.stream.track.listen((e) {
        if (_pendingExternalSub == null) {
          _updateSubtitleTrack(e.subtitle);
        }
      }),
    ]);

    // media_kit already observes `paused-for-cache` and `demuxer-cache-time` internally
    // (feeding stream.buffering / stream.buffer); re-observing them throws ArgumentError.
    if (!_chapterObserverAttached && videoController.player.platform is NativePlayer) {
      _chapterObserverAttached = true;
      observeNativePropertyInt("chapter-list/count", (value) async {
        final futures = List.generate(value, (i) async {
          try {
            final title = await getNativePropertyString("chapter-list/$i/title");
            final startRaw = await getNativePropertyString("chapter-list/$i/time");
            final startTime = double.tryParse(startRaw) ?? 0.0;
            return Chapter(title: title, startTime: startTime);
          } catch (_) {
            return null;
          }
        });

        final resolved = await Future.wait(futures);
        if (!_disposed) {
          chapters.value = resolved.whereType<Chapter>().toList();
        }
      }).catchError((Object e) {
        _chapterObserverAttached = false;
        debugPrint("MPV chapter observer skipped: $e");
      });
    }
  }

  //TODO: add some actual user interface to change decoder
  Future<void> useDecoder(MPVDecoder decoder) {
    if (supportedDecoders == null || !supportedDecoders!.contains(decoder)) {
      throw ArgumentError('Decoder ${decoder.id} is not supported');
    }

    return setNativePropertyString(
      "hwdec",
      decoder.getDecoderForPlatform(),
    ).then((_) {
      currentDecoder.value = decoder;
    });
  }

  void _updateSubtitleTrack(SubtitleTrack track) {
    if (track == SubtitleTrack.no()) {
      if (_activeExternalLocalPath == null) {
        currentSubtitleLanguage.value = null;
        currentSubtitleUri.value = null;
      }
    } else if (track == SubtitleTrack.auto()) {
      if (_activeExternalOriginalUri != null) {
        currentSubtitleUri.value = _activeExternalOriginalUri;
        currentSubtitleLanguage.value = _activeExternalLabel;
        return;
      }
      final validTracks = subtitles.where(
        (element) =>
            element != SubtitleTrack.auto() &&
            element != SubtitleTrack.no(),
      );
      bool isEng(SubtitleTrack t) => BaseVideoPlayer.isEnglishSubtitleMeta(
            label: t.title,
            lang: t.language,
            uri: t.uri ? t.id : null,
          );

      final preferred = validTracks.firstWhereOrNull(
            (t) => isEng(t) && !((t.title ?? '').toLowerCase().contains('sign')),
          ) ??
          validTracks.firstWhereOrNull((t) => isEng(t)) ??
          validTracks.firstOrNull;

      currentSubtitleLanguage.value = preferred?.title ?? preferred?.language;
      currentSubtitleUri.value = preferred?.id;
    } else if (_activeExternalLocalPath != null &&
        (track.id == _activeExternalLocalPath ||
            track.id.contains('weebverse_subs'))) {
      currentSubtitleLanguage.value = _activeExternalLabel ?? track.title;
      currentSubtitleUri.value = _activeExternalOriginalUri;
    } else {
      currentSubtitleLanguage.value = track.title;
      currentSubtitleUri.value = track.id;
    }
  }

  @override
  Widget playerWidget() {
    return Video(
      filterQuality: FilterQuality.medium,
      subtitleViewConfiguration: const SubtitleViewConfiguration(
        visible: false,
      ),
      controller: videoController,
      controls: null,
      fit: resizeMode.value,
    );
  }

  Future<String> _getNativeProperty(String property) {
    assert(videoController.player.platform is NativePlayer);

    return (videoController.player.platform as NativePlayer).getProperty(
      property,
    );
  }

  Future<void> _setNativeProperty(String property, String value) {
    assert(videoController.player.platform is NativePlayer);

    return (videoController.player.platform as NativePlayer).setProperty(
      property,
      value,
    );
  }

  Future<void> _observeNativeProperty(
    String property,
    Future<void> Function(String) listener, {
    bool waitForInitialization = true,
  }) {
    assert(videoController.player.platform is NativePlayer);

    return (videoController.player.platform as NativePlayer).observeProperty(
      property,
      listener,
      waitForInitialization: waitForInitialization,
    );
  }

  Future<String> getNativePropertyString(String property) =>
      _getNativeProperty(property);

  Future<double> getNativePropertyDouble(String property) =>
      _getNativeProperty(property).then((value) => double.parse(value));

  Future<int> getNativePropertyInt(String property) =>
      _getNativeProperty(property).then((value) => int.parse(value));

  Future<bool> getNativePropertyBool(String property) =>
      _getNativeProperty(property).then((value) => value == 'yes');

  Future<void> setNativePropertyString(String property, String value) =>
      _setNativeProperty(property, value);

  Future<void> setNativePropertyDouble(String property, double value) =>
      _setNativeProperty(property, value.toString());

  Future<void> setNativePropertyInt(String property, int value) =>
      _setNativeProperty(property, value.toString());

  Future<void> setNativePropertyBool(String property, bool value) =>
      _setNativeProperty(property, value ? 'yes' : 'no');

  Future<void> observeNativePropertyString(
    String property,
    Future<void> Function(String) listener, {
    bool waitForInitialization = true,
  }) => _observeNativeProperty(
    property,
    listener,
    waitForInitialization: waitForInitialization,
  );

  Future<void> observeNativePropertyDouble(
    String property,
    Future<void> Function(double) listener, {
    bool waitForInitialization = true,
  }) => _observeNativeProperty(
    property,
    (value) => listener(double.parse(value)),
    waitForInitialization: waitForInitialization,
  );

  Future<void> observeNativePropertyInt(
    String property,
    Future<void> Function(int) listener, {
    bool waitForInitialization = true,
  }) => _observeNativeProperty(
    property,
    (value) => listener(int.parse(value)),
    waitForInitialization: waitForInitialization,
  );

  Future<void> observeNativePropertyBool(
    String property,
    Future<void> Function(bool) listener, {
    bool waitForInitialization = true,
  }) => _observeNativeProperty(
    property,
    (value) => listener(value == 'yes'),
    waitForInitialization: waitForInitialization,
  );

  Future<void> unobserveNativeProperty(
    String property, {
    bool waitForInitialization = true,
  }) {
    assert(videoController.player.platform is NativePlayer);

    return (videoController.player.platform as NativePlayer).unobserveProperty(
      property,
      waitForInitialization: waitForInitialization,
    );
  }

  Future<void> nativeCommand(
    List<String> command, {
    bool waitForInitialization = true,
  }) {
    assert(videoController.player.platform is NativePlayer);

    return (videoController.player.platform as NativePlayer).command(
      command,
      waitForInitialization: waitForInitialization,
    );
  }
}
