import 'dart:async';

import 'package:weebverse/Preferences/IsarDataClasses/DefaultPlayerSettings/DefaultPlayerSettings.dart';
import 'package:weebverse_extension_bridge/AddonManager.dart';
import 'package:weebverse_extension_bridge/Engines/TorrentEngine/LibTorrentAddon.dart';
import 'package:weebverse_extension_bridge/Models/Video.dart' as v;
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:media_kit/media_kit.dart' show AudioTrack, SubtitleTrack;

import 'BaseVideoPlayer.dart';

/// Android Media3 (ExoPlayer) engine rendered onto a native `SurfaceView` via
/// Hybrid Composition for direct Hardware Composer scanout, pure HW decoding,
/// and LTPO frame-rate matching (`Surface.setFrameRate`).
class ExoVideoPlayer extends BaseVideoPlayer {
  final void Function(Duration position, String reason)? onRendererFallback;
  final void Function(String code, String message)? onPlaybackError;

  ExoVideoPlayer(
    super.resizeMode,
    PlayerSettings super.settings, {
    this.onRendererFallback,
    this.onPlaybackError,
  }) {
    _resizeWorker = ever<BoxFit>(resizeMode, (fit) {
      _sendResizeMode(_boxFitToMode(fit));
    });
  }

  final Completer<int> _viewIdCompleter = Completer<int>();
  int? _viewId;
  MethodChannel? _methodChannel;
  EventChannel? _eventChannel;
  StreamSubscription<dynamic>? _eventSubscription;
  Worker? _resizeWorker;
  bool _streamListening = false;
  bool _disposed = false;
  bool _fallbackTriggered = false;
  v.Video? _lastVideo;
  String? _lastEpisodeNumber;

  int _boxFitToMode(BoxFit fit) {
    return switch (fit) {
      BoxFit.cover => 1,
      BoxFit.fill => 2,
      BoxFit.fitWidth => 3,
      BoxFit.fitHeight => 4,
      _ => 0,
    };
  }

  Future<MethodChannel?> _ensureChannel() async {
    if (_disposed) return null;
    if (_methodChannel != null) return _methodChannel;
    final id = await _viewIdCompleter.future;
    if (_disposed) return null;
    _methodChannel ??= MethodChannel('weebverse/exo_player_$id');
    _eventChannel ??= EventChannel('weebverse/exo_player_events_$id');
    return _methodChannel;
  }

  void _onPlatformViewCreated(int id) {
    _viewId = id;
    _methodChannel ??= MethodChannel('weebverse/exo_player_$id');
    _eventChannel ??= EventChannel('weebverse/exo_player_events_$id');
    if (!_viewIdCompleter.isCompleted) {
      _viewIdCompleter.complete(id);
    }
    if (_streamListening && _eventSubscription == null) {
      _attachEventStream();
    }
  }

  @override
  Widget playerWidget() {
    const viewType = 'weebverse/exo_player_view';
    return IgnorePointer(
      child: PlatformViewLink(
        viewType: viewType,
        surfaceFactory: (context, controller) {
          return AndroidViewSurface(
            controller: controller as AndroidViewController,
            gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
            hitTestBehavior: PlatformViewHitTestBehavior.transparent,
          );
        },
        onCreatePlatformView: (params) {
          final controller = PlatformViewsService.initExpensiveAndroidView(
            id: params.id,
            viewType: viewType,
            layoutDirection: TextDirection.ltr,
            creationParamsCodec: const StandardMessageCodec(),
            onFocus: () => params.onFocusChanged(true),
          );
          controller.addOnPlatformViewCreatedListener(
            params.onPlatformViewCreated,
          );
          controller.addOnPlatformViewCreatedListener(_onPlatformViewCreated);
          controller.create();
          return controller;
        },
      ),
    );
  }

  @override
  void listenToPlayerStream() {
    _streamListening = true;
    if (_viewId != null && _eventSubscription == null) {
      _attachEventStream();
    }
  }

  void _attachEventStream() {
    final eventChannel = _eventChannel;
    if (eventChannel == null || _disposed || _eventSubscription != null) return;

    _eventSubscription = eventChannel.receiveBroadcastStream().listen(
      (rawEvent) {
        if (_disposed || rawEvent is! Map) return;
        final event = Map<String, dynamic>.from(rawEvent);
        final type = event['type']?.toString();
        switch (type) {
          case 'progress':
            final posMs = (event['positionMs'] as num?)?.toInt() ?? 0;
            final durMs = (event['durationMs'] as num?)?.toInt() ?? 0;
            final bufMs = (event['bufferedMs'] as num?)?.toInt() ?? 0;
            final fps = (event['fps'] as num?)?.toDouble() ?? 0.0;
            currentTime.value = Duration(milliseconds: posMs);
            if (durMs > 0) {
              maxTime.value = Duration(milliseconds: durMs);
            }
            bufferingTime.value = Duration(milliseconds: bufMs);
            if (event['isPlaying'] is bool) {
              isPlaying.value = event['isPlaying'] as bool;
            }
            if (event['isBuffering'] is bool) {
              isBuffering.value = event['isBuffering'] as bool;
            }
            if (fps > 0) {
              videoFps.value = fps;
            }
            break;

          case 'state':
            if (event['isPlaying'] is bool) {
              isPlaying.value = event['isPlaying'] as bool;
            }
            if (event['isBuffering'] is bool) {
              isBuffering.value = event['isBuffering'] as bool;
            }
            if (event['isCompleted'] is bool) {
              isCompleted.value = event['isCompleted'] as bool;
            }
            if (event['speed'] is num) {
              currentSpeed.value = (event['speed'] as num).toDouble();
            }
            break;

          case 'tracks':
            final rawSubs = (event['subtitles'] as List?) ?? const [];
            final parsedSubs = rawSubs
                .whereType<Map>()
                .map((m) => SubtitleTrack(
                      m['id']?.toString() ?? '',
                      m['title']?.toString(),
                      m['language']?.toString(),
                      uri: false,
                      data: false,
                    ))
                .where((t) => t.id.isNotEmpty)
                .toList();
            subtitles.value = parsedSubs;

            final rawAudios = (event['audios'] as List?) ?? const [];
            final parsedAudios = rawAudios
                .whereType<Map>()
                .map((m) => AudioTrack(
                      m['id']?.toString() ?? '',
                      m['title']?.toString(),
                      m['language']?.toString(),
                      uri: false,
                    ))
                .where((t) => t.id.isNotEmpty)
                .toList();
            audios.value = parsedAudios;
            break;

          case 'cues':
            final lines = ((event['lines'] as List?) ?? const [])
                .map((e) => e.toString())
                .toList();
            final topLines = ((event['topLines'] as List?) ?? const [])
                .map((e) => e.toString())
                .toList();
            updateSubtitleCues(lines, rawTop: topLines);
            break;

          case 'error':
            final code = event['code']?.toString() ?? 'UNKNOWN';
            final msg = event['message']?.toString() ?? 'ExoPlayer playback error';
            final isRendererError = event['isRendererError'] == true;
            if (isRendererError && !_fallbackTriggered && onRendererFallback != null) {
              _fallbackTriggered = true;
              onRendererFallback!(currentTime.value, msg);
            } else {
              isBuffering.value = false;
              isPlaying.value = false;
              debugPrint('ExoPlayer error ($code): $msg');
              onPlaybackError?.call(code, msg);
            }
            break;
        }
      },
      onError: (Object err) {
        debugPrint('ExoPlayer EventChannel error: $err');
      },
      cancelOnError: false,
    );
  }

  @override
  Future<void> open(
    v.Video video,
    Duration duration, {
    String? episodeNumber,
  }) async {
    _lastVideo = video;
    _lastEpisodeNumber = episodeNumber;
    _fallbackTriggered = false;
    currentSubtitleUri.value = null;
    currentSubtitleLanguage.value = null;
    isBuffering.value = true;
    isCompleted.value = false;
    clearSubtitles();

    final resolvedUrl = await resolvePlaybackUrl(
      video,
      episodeNumber: episodeNumber,
    );
    final channel = await _ensureChannel();
    if (channel == null || _disposed) return;

    final showSub = (settings as PlayerSettings).showSubtitle;
    final preferredSub = showSub
        ? BaseVideoPlayer.selectPreferredExternalSubtitle(video.subtitles)
        : null;
    final sidecarSubs = preferredSub != null
        ? [
            {
              'uri': preferredSub.file!.trim(),
              'label': preferredSub.label ?? 'Subtitle',
            },
          ]
        : const <Map<String, String>>[];

    final externalAudios = (video.audios ?? const <v.Track>[])
        .where((a) => a.file != null && a.file!.trim().isNotEmpty && int.tryParse(a.file!.trim()) == null)
        .map((a) => {
              'uri': a.file!.trim(),
              'label': a.label ?? 'Audio',
            })
        .toList();

    final initialSpeed =
        double.tryParse((settings as PlayerSettings).speed.replaceAll('x', '')) ??
        1.0;

    final lowerUrl = resolvedUrl.toLowerCase();
    final extraType = video.extraData?['type'];
    final extraTypeStr = extraType?.toString().trim().toUpperCase();
    String? mimeType;
    if (video.extraData?['isM3u8'] == true ||
        extraType == 1 ||
        extraTypeStr == 'M3U8' ||
        lowerUrl.contains('.m3u8')) {
      mimeType = 'application/x-mpegURL';
    } else if (video.extraData?['isDash'] == true ||
        extraType == 2 ||
        extraTypeStr == 'DASH' ||
        lowerUrl.contains('.mpd')) {
      mimeType = 'application/dash+xml';
    }

    if (preferredSub != null) {
      currentSubtitleUri.value = preferredSub.file!.trim();
      currentSubtitleLanguage.value = preferredSub.label ?? 'Subtitle';
    }

    await channel.invokeMethod('open', {
      'url': resolvedUrl,
      'mimeType': ?mimeType,
      'headers': video.headers ?? const <String, String>{},
      'startMs': duration.inMilliseconds,
      'speed': initialSpeed,
      'resizeMode': _boxFitToMode(resizeMode.value),
      'subtitles': sidecarSubs,
      'audios': externalAudios,
    });
    if (!showSub) {
      await resetSubtitle();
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

  Future<void> _sendResizeMode(int mode) async {
    try {
      await _methodChannel?.invokeMethod('setResizeMode', {'mode': mode});
    } catch (_) {}
  }

  @override
  Future<void> play() async {
    final ch = await _ensureChannel();
    await ch?.invokeMethod('play');
  }

  @override
  Future<void> pause() async {
    final ch = await _ensureChannel();
    await ch?.invokeMethod('pause');
  }

  @override
  Future<void> playOrPause() async {
    final ch = await _ensureChannel();
    await ch?.invokeMethod('playOrPause');
  }

  @override
  Future<void> seek(Duration duration) async {
    final ch = await _ensureChannel();
    await ch?.invokeMethod('seek', {
      'positionMs': duration.inMilliseconds,
      'fast': false,
    });
  }

  @override
  Future<void> seekFast(Duration duration) async {
    final ch = await _ensureChannel();
    await ch?.invokeMethod('seek', {
      'positionMs': duration.inMilliseconds,
      'fast': true,
    });
  }

  @override
  Future<void> setRate(double rate) async {
    final ch = await _ensureChannel();
    await ch?.invokeMethod('setRate', {'rate': rate});
  }

  @override
  Future<void> setVolume(double volume) async {
    final ch = await _ensureChannel();
    await ch?.invokeMethod('setVolume', {'volume': (volume / 100.0).clamp(0.0, 1.0)});
  }

  @override
  Future<void> setSubtitle(String subtitleUri, String language, bool isUri) async {
    currentSubtitleUri.value = subtitleUri;
    currentSubtitleLanguage.value = language;
    final ch = await _ensureChannel();
    await ch?.invokeMethod('setSubtitle', {
      'uri': subtitleUri,
      'language': language,
      'isUri': isUri,
    });
  }

  @override
  Future<void> resetSubtitle() async {
    currentSubtitleUri.value = null;
    currentSubtitleLanguage.value = null;
    clearSubtitles();
    final ch = await _ensureChannel();
    await ch?.invokeMethod('resetSubtitle');
  }

  @override
  Future<void> setAudio(String audioUri, String language, bool isUri) async {
    final ch = await _ensureChannel();
    await ch?.invokeMethod('setAudio', {
      'uri': audioUri,
      'language': language,
      'isUri': isUri,
    });
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _resizeWorker?.dispose();
    _resizeWorker = null;
    if (!_viewIdCompleter.isCompleted) {
      _viewIdCompleter.complete(-1);
    }
    try {
      _eventSubscription?.cancel();
    } catch (_) {}
    _eventSubscription = null;
    try {
      _methodChannel?.invokeMethod('dispose');
    } catch (_) {}
    _methodChannel = null;
    _eventChannel = null;
    scheduleTorrentCleanup();
    // Native WeebVerseExoPlayerView.dispose() removes ONLY this player's session keys,
    // preventing races with a newly pushed episode player.
    super.dispose();
  }
}
