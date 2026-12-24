import 'dart:async';
import 'dart:io';
import 'package:collection/collection.dart';
import 'package:weebverse/Preferences/IsarDataClasses/DefaultPlayerSettings/DefaultPlayerSettings.dart';
import 'package:weebverse/Preferences/PrefManager.dart';
import '../MpvConfig.dart';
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

class MediaKitPlayer extends BaseVideoPlayer {
  late Player player;
  late VideoController videoController;

  late final List<MPVDecoder>? supportedDecoders;
  Rx<MPVDecoder?> currentDecoder = Rx<MPVDecoder?>(null);

  VideoControllerConfiguration getPlatformConfig() {
    return const VideoControllerConfiguration();
  }

  MediaKitPlayer(super.resizeMode, PlayerSettings super.settings) {
    player = Player(
      configuration: const PlayerConfiguration(
        logLevel: kDebugMode ? MPVLogLevel.warn : MPVLogLevel.error,
        bufferSize: 1024 * 1024 * 64,
      ),
    );

    videoController = VideoController(
      player,
      configuration: getPlatformConfig(),
    );

    if (player.platform is NativePlayer) {
      final auto = MPVDecoder(
        id: "auto",
        name: "Auto",
        androidDecoder: "auto",
        iosDecoder: "auto",
        desktopDecoder: "auto",
      );
      final autoSafe = MPVDecoder(
        id: "auto-safe",
        name: "Auto Safe",
        androidDecoder: "auto-safe",
        iosDecoder: "auto-safe",
        desktopDecoder: "auto-safe",
      );
      final sw = MPVDecoder(
        id: "sw",
        name: "Software",
        androidDecoder: "no",
        iosDecoder: "no",
        desktopDecoder: "no",
      );
      final hw = MPVDecoder(
        id: "hw",
        name: "Hardware",
        androidDecoder: "mediacodec-copy",
        iosDecoder: "videotoolbox-copy",
        desktopDecoder: "auto-copy",
      );
      final hwPlus = MPVDecoder(
        id: "hw-plus",
        name: "Hardware Plus",
        androidDecoder: "mediacodec",
        iosDecoder: "videotoolbox",
        desktopDecoder: "auto",
      );

      supportedDecoders = [autoSafe, auto, sw, hw, hwPlus];
      // Saikou fork: auto-safe hardware decoder with copy prevents blank screen in Flutter texture
      useDecoder(Platform.isAndroid ? autoSafe : auto);
    }
  }

  String? _currentSessionCacheDir;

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
  }) async {
    if (player.platform is! NativePlayer) return;
    await _trySetNativeProperty("profile", "fast");
    await _trySetNativeProperty("video-sync", "audio");
    await _trySetNativeProperty("initial-audio-sync", "yes");
    await _trySetNativeProperty("demuxer-thread", "yes");
    await _trySetNativeProperty("network-timeout", "30");
    await _trySetNativeProperty(
      "stream-lavf-o",
      "reconnect=1,reconnect_streamed=1,reconnect_delay_max=5,rw_timeout=30000000",
    );
    await _trySetNativeProperty("cache-pause", "yes");
    await _trySetNativeProperty("cache-pause-initial", "yes");
    await _trySetNativeProperty("cache-pause-wait", "2");

    if (isLocalOrLocalhost) {
      // Avoid double disk caching for TorrServer / Aniyomi localhost / local files.
      await _trySetNativeProperty("cache", "auto");
      await _trySetNativeProperty("cache-on-disk", "no");
      await _trySetNativeProperty("demuxer-readahead-secs", "60");
      await _trySetNativeProperty("cache-secs", "60");
      await _trySetNativeProperty("demuxer-max-bytes", "67108864"); // 64 MB
      await _trySetNativeProperty("demuxer-max-back-bytes", "33554432"); // 32 MB
    } else {
      // Aggressive full-episode disk-backed preloading with bounded RAM metadata.
      await _trySetNativeProperty("cache", "yes");
      await _trySetNativeProperty("cache-on-disk", "yes");
      if (!Platform.isWindows) {
        await _trySetNativeProperty("demuxer-cache-unlink-files", "immediate");
      }
      if (sessionCacheDir != null && sessionCacheDir.isNotEmpty) {
        try {
          await _setNativeProperty("demuxer-cache-dir", sessionCacheDir);
        } catch (_) {
          await _trySetNativeProperty("cache-dir", sessionCacheDir);
        }
      }
      await _trySetNativeProperty("demuxer-readahead-secs", "3600");
      await _trySetNativeProperty("cache-secs", "3600");
      await _trySetNativeProperty("demuxer-max-bytes", "1073741824"); // 1 GiB disk cache
      await _trySetNativeProperty("demuxer-max-back-bytes", "268435456"); // 256 MiB seek-back
    }

    await _trySetNativeProperty("framedrop", "vo");
    await _trySetNativeProperty("vd-lavc-framedrop", "nonkey");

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

        // Filter out properties that break Flutter texture on Android
        final lowerKey = key.toLowerCase();
        if (lowerKey == 'vo' || lowerKey == 'hwdec' || lowerKey == 'gpu-context') {
          debugPrint("Skipping unsafe custom mpv config key: $key");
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

  v.Video? _lastVideo;
  String? _lastEpisodeNumber;

  @override
  Future<void> open(
    v.Video video,
    Duration duration, {
    String? episodeNumber,
  }) async {
    _lastVideo = video;
    _lastEpisodeNumber = episodeNumber;
    clearSubtitles();
    final url = await resolvePlaybackUrl(video, episodeNumber: episodeNumber);
    final isLocalOrLocalhost = _isLocalOrLocalhostUrl(url);
    final previousSessionDir = _currentSessionCacheDir;
    _currentSessionCacheDir = isLocalOrLocalhost
        ? null
        : await VideoCacheManager().createSessionCacheDir();

    await _configureNativePlayerCaching(
      isLocalOrLocalhost: isLocalOrLocalhost,
      sessionCacheDir: _currentSessionCacheDir,
    );
    await videoController.player.open(
      Media(url, start: duration, httpHeaders: video.headers),
    );
    if (previousSessionDir != null) {
      unawaited(VideoCacheManager().clearSessionCache(previousSessionDir));
    }
    final externalAudios = (video.audios ?? const <v.Track>[])
        .where((a) => a.file != null && a.file!.trim().isNotEmpty && int.tryParse(a.file!.trim()) == null)
        .toList();
    if (externalAudios.isNotEmpty) {
      // Wait briefly for demuxer track probe before attaching external audio streams.
      Future.delayed(const Duration(milliseconds: 600), () async {
        final hasEmbeddedAudio = videoController.player.state.tracks.audio
            .any((t) => t.id != 'auto' && t.id != 'no');
        if (!hasEmbeddedAudio) {
          final first = externalAudios.first;
          await setAudio(
            first.file!.trim(),
            first.label ?? 'Audio',
            true,
          );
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

  @override
  Future<void> setSubtitle(String subtitleUri, String language, bool isUri) =>
      videoController.player.setSubtitleTrack(
        isUri
            ? SubtitleTrack.uri(subtitleUri, title: language)
            : SubtitleTrack(
                subtitleUri,
                language,
                language,
                uri: false,
                data: false,
              ),
      );

  @override
  Future<void> resetSubtitle() async {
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
    for (final sub in _playerSubscriptions) {
      sub.cancel();
    }
    _playerSubscriptions.clear();
    final sessionDir = _currentSessionCacheDir;
    _currentSessionCacheDir = null;
    super.dispose();
    final disposeFuture = player.dispose();
    scheduleTorrentCleanup();
    unawaited(
      disposeFuture
          .catchError((_) {})
          .whenComplete(() => VideoCacheManager().clearSessionCache(sessionDir)),
    );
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
      videoController.player.stream.completed.listen(isCompleted.call),
      videoController.player.stream.playing.listen(isPlaying.call),
      videoController.player.stream.subtitle.listen(
        (lines) => updateSubtitleCues(lines),
      ),
      videoController.player.stream.rate.listen(currentSpeed.call),
      videoController.player.stream.tracks.listen((e) {
      subtitles.value = e.subtitle;
      audios.value = e.audio;

      final currentTrack = videoController.player.state.track.subtitle;
      final showSub = (settings is PlayerSettings) ? settings.showSubtitle : true;
      if (showSub && (currentTrack == SubtitleTrack.auto() || currentTrack == SubtitleTrack.no())) {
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

      _updateSubtitleTrack(videoController.player.state.track.subtitle);
      }),
      videoController.player.stream.track.listen((e) {
        _updateSubtitleTrack(e.subtitle);
      }),
    ]);

    if (videoController.player.platform is NativePlayer) {
      var pausedForCache = false;
      observeNativePropertyBool("paused-for-cache", (value) async {
        pausedForCache = value;
        isBuffering.value = value;
      });
      observeNativePropertyDouble("demuxer-cache-time", (v) async {
        final dur = maxTime.value;
        final pos = currentTime.value;
        final nearEof = dur > Duration.zero && (dur - pos) <= const Duration(seconds: 5);
        if (v < 1.0 && !nearEof) {
          isBuffering.value = true;
        } else if (!pausedForCache && (v >= 1.5 || nearEof) && isBuffering.value) {
          isBuffering.value = false;
        }
      });

      observeNativePropertyInt("chapter-list/count", (value) async {
        final futures = List.generate(value, (i) async {
          final title = await getNativePropertyString("chapter-list/$i/title");
          final startTime = await getNativePropertyDouble(
            "chapter-list/$i/time",
          );

          return Chapter(title: title, startTime: startTime);
        });

        chapters.value = await Future.wait(futures);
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
      currentSubtitleLanguage.value = null;
      currentSubtitleUri.value = null;
    } else if (track == SubtitleTrack.auto()) {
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
