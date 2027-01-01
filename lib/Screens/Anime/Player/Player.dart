import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:weebverse/Functions/Extensions.dart';
import 'package:weebverse/Functions/Function.dart';
import 'package:weebverse/Preferences/IsarDataClasses/DefaultPlayerSettings/DefaultPlayerSettings.dart';
import 'package:weebverse/Preferences/PrefManager.dart';
import 'package:weebverse/Theme/LanguageSwitcher.dart';
import 'package:weebverse_extension_bridge/Models/Video.dart' as v;
import 'package:weebverse_extension_bridge/weebverse_extension_bridge.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:screen_brightness/screen_brightness.dart';
import 'package:volume_controller/volume_controller.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../../../../../Adaptor/Episode/EpisodeAdaptor.dart';
import '../../../../../../DataClass/Media.dart' as m;
import '../../../../../../Widgets/ScrollConfig.dart';
import '../../Detail/Tabs/Watch/Anime/Widget/AnimeCompactSettings.dart';
import '../../Detail/Tabs/Watch/Anime/Widget/BuildChunkSelector.dart';
import '../../Settings/SettingsPlayerScreen.dart';
import 'MediaSessionManager.dart';
import 'Platform/BaseVideoPlayer.dart';
import 'Platform/ExoVideoPlayer.dart';
import 'Platform/MediaKitPlayer.dart';
import 'PlayerController.dart';
import 'SubtitleTextFormatter.dart';
import 'Widgets/Indicator.dart';
import '../../../Api/Simkl/Simkl.dart';
import '../../../Api/Simkl/SimklSyncManager.dart';
import '../../../Services/MediaService.dart';
import '../../../Services/TrackSyncManager.dart';

class MediaPlayer extends StatefulWidget {
  final m.Media media;
  final int index;
  final List<v.Video> videos;
  final DEpisode currentEpisode;
  final Source source;
  @visibleForTesting
  final BaseVideoPlayer? testPlayerController;
  const MediaPlayer({
    super.key,
    required this.media,
    required this.index,
    required this.videos,
    required this.currentEpisode,
    required this.source,
    this.testPlayerController,
  });

  @override
  State<MediaPlayer> createState() => MediaPlayerState();
}

class MediaPlayerState extends State<MediaPlayer>
    with TickerProviderStateMixin {
  late BaseVideoPlayer videoPlayerController;
  late v.Video currentQuality;
  late Rx<BoxFit> resizeMode;
  late PlayerSettings settings;
  late AnimationController _backwardAnimationController;
  late AnimationController _forwardAnimationController;
  late MediaSessionManager mediaSession;
  var showControls = true.obs;
  final controlsFullyHidden = false.obs;
  final isControlsLocked = false.obs;
  var viewType = 0.obs;
  var reverse = false.obs;
  var showEpisodes = false.obs;
  var isMobile = Platform.isAndroid || Platform.isIOS;
  final focusNode = FocusNode();

  @override
  void initState() {
    super.initState();
    focusNode.requestFocus();
    _loadPlayerSettings();
    _initializePlayer();
    mediaSession = MediaSessionManager(
      player: videoPlayerController,
      media: widget.media,
      episode: widget.currentEpisode,
    );

    Future.microtask(mediaSession.initialize);
    _backwardAnimationController = AnimationController(
      duration: const Duration(milliseconds: 1000),
      vsync: this,
    );
    _forwardAnimationController = AnimationController(
      duration: const Duration(milliseconds: 1000),
      vsync: this,
    );
    try {
      WakelockPlus.enable();
    } catch (_) {}
    if (isMobile) {
      _setLandscapeMode(true);
      _handleVolumeAndBrightness();
    }
  }

  static const Duration controlsAutoHideDuration = Duration(seconds: 3);

  Timer? _hideControlsTimer;
  DateTime _lastMouseMoveAt = DateTime.fromMillisecondsSinceEpoch(0);
  int _activeOverlaysCount = 0;
  bool _isScrubbing = false;
  Worker? _playingAutoHideWorker;

  void showControlsTemporarily() {
    controlsFullyHidden.value = false;
    if (!showControls.value) {
      showControls.value = true;
    }
    restartHideControlsTimer();
  }

  void hideControlsImmediately() {
    _hideControlsTimer?.cancel();
    _hideControlsTimer = null;
    if (showControls.value) {
      showControls.value = false;
    }
  }

  void toggleControls() {
    if (showControls.value) {
      hideControlsImmediately();
    } else {
      showControlsTemporarily();
    }
  }

  void restartHideControlsTimer() {
    _hideControlsTimer?.cancel();
    _hideControlsTimer = null;
    if (!mounted ||
        !showControls.value ||
        _activeOverlaysCount > 0 ||
        _isScrubbing ||
        !videoPlayerController.isPlaying.value) {
      return;
    }
    _hideControlsTimer = Timer(controlsAutoHideDuration, () {
      if (!mounted ||
          _activeOverlaysCount > 0 ||
          _isScrubbing ||
          !videoPlayerController.isPlaying.value) {
        return;
      }
      showControls.value = false;
    });
  }

  void pauseAutoHide() {
    _activeOverlaysCount++;
    _hideControlsTimer?.cancel();
    _hideControlsTimer = null;
  }

  void resumeAutoHide() {
    _activeOverlaysCount = max(0, _activeOverlaysCount - 1);
    restartHideControlsTimer();
  }

  void setScrubbing(bool scrubbing) {
    _isScrubbing = scrubbing;
    if (scrubbing) {
      _hideControlsTimer?.cancel();
      _hideControlsTimer = null;
    } else {
      restartHideControlsTimer();
    }
  }

  void _onMouseMoved() {
    final now = DateTime.now();
    if (showControls.value &&
        now.difference(_lastMouseMoveAt) < const Duration(milliseconds: 150)) {
      return;
    }
    _lastMouseMoveAt = now;
    showControlsTemporarily();
  }

  void _attachPlayingAutoHideWorker() {
    _playingAutoHideWorker?.dispose();
    _playingAutoHideWorker = ever<bool>(videoPlayerController.isPlaying, (playing) {
      if (!mounted) return;
      if (playing && showControls.value) {
        restartHideControlsTimer();
      } else if (!playing) {
        _hideControlsTimer?.cancel();
        _hideControlsTimer = null;
      }
    });
  }

  bool _isSwitchingToFallback = false;

  void _onMpvPlaybackError(String code, String msg) {
    if (!mounted) return;
    showControlsTemporarily();
    snackString('Stream error ($code): try switching server');
  }

  void _initializePlayer() {
    currentQuality = widget.videos[widget.index];
    final overrideController = widget.testPlayerController;
    final useExo = Platform.isAndroid && loadData(PrefName.useExoPlayer);
    if (overrideController != null) {
      videoPlayerController = overrideController;
    } else if (useExo) {
      videoPlayerController = ExoVideoPlayer(
        resizeMode,
        settings,
        onRendererFallback: (position, reason) {
          unawaited(_switchToMediaKitFallback(position, reason));
        },
        onPlaybackError: (code, msg) {
          if (!mounted) return;
          showControlsTemporarily();
          snackString(
            'Stream error ($code): try switching server or MPV in settings',
          );
        },
      );
    } else {
      videoPlayerController = MediaKitPlayer(
        resizeMode,
        settings,
        onPlaybackError: _onMpvPlaybackError,
      );
    }
    var sourceName = MediaService.serviceForMedia(
      widget.media,
      context.currentService(listen: false),
    ).getName;
    final epKey = widget.media.episodeProgressKey(widget.currentEpisode);
    var currentProgress = loadCustomData<int>(
      "${widget.media.id}-$epKey-$sourceName-current",
    );
    final maxProgress = loadCustomData<int>(
      "${widget.media.id}-$epKey-$sourceName-max",
    );

    final completed =
        currentProgress != null &&
        maxProgress != null &&
        currentProgress / maxProgress > 0.90;
    final startPos = completed
        ? Duration.zero
        : Duration(seconds: currentProgress ?? 0);

    final initialSubOffsetMs =
        loadCustomData<int>('${widget.media.id}-subtitle-offset-ms') ??
        loadCustomData<int>('default_subtitle_offset_ms') ??
        0;
    videoPlayerController.subtitleOffsetMs.value =
        initialSubOffsetMs.clamp(-30000, 30000);

    (() async {
      try {
        await videoPlayerController.open(
          currentQuality,
          startPos,
          episodeNumber: widget.currentEpisode.episodeNumber,
        );
      } catch (e) {
        if (mounted && videoPlayerController is ExoVideoPlayer) {
          await _switchToMediaKitFallback(startPos, '$e');
          return;
        }
        snackString("Error opening video: $e");
        if (mounted) {
          Navigator.pop(context);
        }
      }
    })();

    _attachPlayingAutoHideWorker();
    showControlsTemporarily();
  }

  Future<void> _switchToMediaKitFallback(
    Duration position,
    String reason,
  ) async {
    if (!mounted ||
        _isSwitchingToFallback ||
        videoPlayerController is MediaKitPlayer) {
      return;
    }
    _isSwitchingToFallback = true;
    try {
      final oldController = videoPlayerController;
      final fallback = MediaKitPlayer(
        resizeMode,
        settings,
        onPlaybackError: _onMpvPlaybackError,
      );
      fallback.subtitleOffsetMs.value =
          videoPlayerController.subtitleOffsetMs.value.clamp(-30000, 30000);
      fallback.listenToPlayerStream();
      setState(() {
        videoPlayerController = fallback;
        mediaSession.dispose();
        mediaSession = MediaSessionManager(
          player: fallback,
          media: widget.media,
          episode: widget.currentEpisode,
        );
        Future.microtask(mediaSession.initialize);
      });
      _attachPlayingAutoHideWorker();
      oldController.disposeWithoutStoppingTorrent();
      try {
        await fallback.open(
          currentQuality,
          position,
          episodeNumber: widget.currentEpisode.episodeNumber,
        );
        if (mounted) {
          snackString("Switched to MPV decoder ($reason)");
        }
      } catch (e) {
        if (mounted) {
          snackString("Error switching to fallback decoder: $e");
          Navigator.pop(context);
        }
      }
    } finally {
      _isSwitchingToFallback = false;
    }
  }

  void _loadPlayerSettings() {
    try {
      final raw = loadData(PrefName.playerSettings);
      if (raw.toString().isNotEmpty) {
        settings = PlayerSettings.fromJson(jsonDecode(raw));
      } else {
        settings = widget.media.settings.playerSettings;
      }
    } catch (_) {
      settings = widget.media.settings.playerSettings;
    }
    widget.media.settings.playerSettings = settings;
    resizeMode = (resizeMap[settings.resizeMode] ?? BoxFit.contain).obs;
    viewType = widget.media.settings.viewType.obs;
    reverse = widget.media.settings.isReverse.obs;
  }

  @override
  void setState(VoidCallback fn) {
    if (!mounted) return;
    super.setState(() {
      fn();
      try {
        final raw = loadData(PrefName.playerSettings);
        if (raw.toString().isNotEmpty) {
          settings = PlayerSettings.fromJson(jsonDecode(raw));
          widget.media.settings.playerSettings = settings;
        }
      } catch (_) {}
    });
  }

  bool keepOrientation = false;
  @override
  void dispose() {
    try {
      _volumeSubscription?.cancel();
    } catch (_) {}
    _volumeSubscription = null;

    try {
      _brightnessSubscription?.cancel();
    } catch (_) {}
    _brightnessSubscription = null;

    try {
      VolumeController.instance.removeListener();
    } catch (_) {}

    _volumeTimer?.cancel();
    _brightnessTimer?.cancel();
    forwardDoubleTapTimeout?.cancel();
    backwardsDoubleTapTimeout?.cancel();

    mediaSession.dispose();
    videoPlayerController.dispose();
    unawaited(videoPlayerController.stopTorrentImmediately());
    if (widget.source.methods is AniyomiSourceMethods && !keepOrientation) {
      unawaited(
        (widget.source.methods as AniyomiSourceMethods).stopHttpServer(),
      );
    }
    _hideControlsTimer?.cancel();
    _hideControlsTimer = null;
    _playingAutoHideWorker?.dispose();
    _playingAutoHideWorker = null;
    _backwardAnimationController.dispose();
    _forwardAnimationController.dispose();
    focusNode.dispose();
    if ((Platform.isAndroid || Platform.isIOS) && !keepOrientation) {
      ScreenBrightness.instance.resetApplicationScreenBrightness();
      _setLandscapeMode(false);
    }
    if (!keepOrientation) {
      try {
        WakelockPlus.disable();
      } catch (_) {}
    }

    updateProgress();
    super.dispose();
  }

  void _setLandscapeMode(bool state) {
    if (state) {
      SystemChrome.setPreferredOrientations([
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    } else {
      SystemChrome.setPreferredOrientations(DeviceOrientation.values);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
  }

  bool _progressUpdated = false;
  bool _progressSyncInFlight = false;

  void updateProgress({bool force = false}) {
    // Never fire a second remote sync for an episode already synced in this player session.
    // `force: true` only bypasses the >80% duration check when `_progressUpdated` is still false.
    if (_progressUpdated || _progressSyncInFlight) return;
    var current = videoPlayerController.currentTime.value.inSeconds;
    var total = videoPlayerController.maxTime.value.inSeconds;
    if (total <= 0 && !force) return;
    var episodeEnd = total > 0 && (current / total) > 0.8;
    if (!episodeEnd && !force) return;

    if (widget.media.simkl) {
      final saveProgress =
          loadCustomData<bool>("${widget.media.id}-simkl-saveProgress") ??
          loadCustomData<bool>("${widget.media.id}-saveProgress") ??
          true;
      if (!saveProgress || Simkl.token.value.isEmpty) {
        _progressUpdated = true;
        return;
      }
      _progressSyncInFlight = true;
      SimklSyncManager.instance
          .syncProgress(
            media: widget.media,
            episode: widget.currentEpisode,
          )
          .then((ok) {
            if (ok) {
              _progressUpdated = true;
            }
          })
          .catchError((_) {})
          .whenComplete(() {
            _progressSyncInFlight = false;
          });
      return;
    }
    _progressSyncInFlight = true;
    TrackSyncManager.instance
        .syncProgress(
          media: widget.media,
          episodeOrChapterNumber: widget.currentEpisode.episodeNumber,
        )
        .then((ok) {
          if (ok) {
            _progressUpdated = true;
          }
        })
        .catchError((_) {})
        .whenComplete(() {
          _progressSyncInFlight = false;
        });
  }

  double? episodePanelWidth;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: LayoutBuilder(
        builder: (context, constraints) {
          const double minWidth = 250;
          final double availableWidth = constraints.maxWidth;

          episodePanelWidth ??= (availableWidth / 3).clamp(
            minWidth,
            availableWidth,
          );

          return StatefulBuilder(
            builder: (context, setState) {
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Builder(
                    builder: (context) {
                      final playerBody = _buildVideoPlayer(
                        availableWidth,
                        episodePanelWidth!,
                      );
                      return Obx(() {
                        return MouseRegion(
                          onHover: (_) => _onMouseMoved(),
                          cursor: showControls.value
                              ? SystemMouseCursors.basic
                              : SystemMouseCursors.none,
                          child: playerBody,
                        );
                      });
                    },
                  ),
                  Obx(() {
                    if (!showEpisodes.value) {
                      return const SizedBox();
                    }
                    return GestureDetector(
                      onHorizontalDragUpdate: (details) {
                        setState(
                          () => episodePanelWidth =
                              (episodePanelWidth! - details.delta.dx).clamp(
                                minWidth,
                                availableWidth,
                              ),
                        );
                      },
                      child: SizedBox(
                        width: episodePanelWidth,
                        height: constraints.maxHeight,
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.all(8.0),
                          child: _buildEpisodeList(),
                        ),
                      ),
                    );
                  }),
                ],
              );
            },
          );
        },
      ),
    );
  }

  Widget _buildVideoPlayer(double availableWidth, double episodePanelWidth) {
    final stack = Stack(
      alignment: Alignment.center,
      children: [
        videoPlayerController.playerWidget(),
        _buildSubtitle(),
        Obx(() {
          if (!videoPlayerController.isResolvingTorrent.value) {
            return const SizedBox.shrink();
          }
          return Positioned(
            top: 24,
            child: Container(
              padding: const EdgeInsets.symmetric(
                horizontal: 14,
                vertical: 8,
              ),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.72),
                borderRadius: BorderRadius.circular(20),
              ),
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  SizedBox(width: 10),
                  Text(
                    'Resolving torrent stream...',
                    style: TextStyle(color: Colors.white, fontSize: 13),
                  ),
                ],
              ),
            ),
          );
        }),
        Obx(() {
          if (!isLongPress.value) {
            return const SizedBox.shrink();
          }
          return AnimatedAlign(
            alignment: Alignment.topCenter,
            duration: const Duration(milliseconds: 300),
            child: Card(
              color: Colors.black.withValues(alpha: 0.5),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
              child: const Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: 8.0,
                  vertical: 4.0,
                ),
                child: Text(
                  '2x',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ),
          );
        }),
        KeyboardListener(
          focusNode: focusNode,
          onKeyEvent: _handleKeyPress,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: toggleControls,
            onDoubleTapDown: (t) => _handleDoubleTap(t),
            onLongPressStart: _handleLongPressStart,
            onLongPressEnd: _handleLongPressEnd,
            onLongPressCancel: _handleLongPressCancel,
            onVerticalDragUpdate: (e) async {
              if (isControlsLocked.value) return;
              final delta = e.delta.dy;
              final Offset position = e.localPosition;
              if (position.dx <= MediaQuery.of(context).size.width / 2) {
                if (!settings.adjustBrightness) return;
                final brightness = _brightnessValue.value - delta / 500;
                final result = brightness.clamp(0.0, 1.0);
                setBrightness(result);
              } else {
                if (!settings.adjustVolume) return;
                final volume = _volumeValue.value - delta / 500;
                final result = volume.clamp(0.0, 1.0);
                setVolume(result);
              }
            },
            child: Obx(
              () => AnimatedOpacity(
                opacity: showControls.value ? 0.5 : 0.0,
                duration: const Duration(milliseconds: 250),
                child: Container(color: Colors.black),
              ),
            ),
          ),
        ),
        IgnorePointer(
          ignoring: true,
          child: Obx(() {
            if (!videoPlayerController.isBuffering.value || showControls.value) {
              return const SizedBox.shrink();
            }
            return const Center(
              child: CircularProgressIndicator(color: Colors.white),
            );
          }),
        ),
        _buildVideoOverlay(),
        _buildBackwardRippleEffect(),
        _buildForwardRippleEffect(),
        IgnorePointer(
          ignoring: true,
          child: Obx(
            () => AnimatedOpacity(
              curve: Curves.easeInOut,
              opacity: _volumeIndicator.value ? 1.0 : 0.0,
              duration: const Duration(milliseconds: 300),
              child: MediaIndicatorBuilder(
                value: _volumeValue,
                isVolumeIndicator: true,
              ),
            ),
          ),
        ),
        IgnorePointer(
          ignoring: true,
          child: Obx(
            () => AnimatedOpacity(
              curve: Curves.easeInOut,
              opacity: _brightnessIndicator.value ? 1.0 : 0.0,
              duration: const Duration(milliseconds: 300),
              child: MediaIndicatorBuilder(
                value: _brightnessValue,
                isVolumeIndicator: false,
              ),
            ),
          ),
        ),
      ],
    );

    return Obx(() {
      return SizedBox(
        width: showEpisodes.value
            ? availableWidth - episodePanelWidth
            : availableWidth,
        child: stack,
      );
    });
  }

  Widget _buildSubtitleBox(List<String> lines, double maxWidth) {
    final weightIndex =
        settings.subtitleWeight.toInt().clamp(0, FontWeight.values.length - 1);
    final outlineColor = settings.subtitleOutlineColor == 0
        ? Colors.black
        : Color(settings.subtitleOutlineColor);
    final backgroundColor = settings.subtitleBackgroundColor == 0
        ? Colors.transparent
        : Color(settings.subtitleBackgroundColor);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(12),
      ),
      child: SubtitleOutlinedText(
        text: lines.join('\n'),
        fontSize: settings.subtitleSize.toDouble(),
        fontWeight: FontWeight.values[weightIndex],
        fontFamily: settings.subtitleFont,
        textColor: Color(settings.subtitleColor),
        outlineColor: outlineColor,
        maxWidth: maxWidth,
      ),
    );
  }

  Widget _buildSubtitle() {
    return Positioned.fill(
      key: const ValueKey('subtitle_overlay_layer'),
      child: IgnorePointer(
        ignoring: true,
        child: SafeArea(
          top: false,
          bottom: false,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final maxTextWidth = (constraints.maxWidth - 48).clamp(
                120.0,
                double.infinity,
              );
              return Stack(
                children: [
                  Obx(() {
                    final bottomMargin = showControls.value
                        ? 100.0
                        : (24.0 + settings.subtitleBottomPadding.toDouble());
                    return AnimatedPadding(
                      duration: const Duration(milliseconds: 180),
                      curve: Curves.easeOutCubic,
                      padding: EdgeInsets.only(
                        left: 24,
                        right: 24,
                        bottom: bottomMargin,
                      ),
                      child: Align(
                        alignment: Alignment.bottomCenter,
                        child: Obx(() {
                          final lines = videoPlayerController.subtitle.toList();
                          if (!settings.showSubtitle || lines.isEmpty) {
                            return const SizedBox.shrink();
                          }
                          return _buildSubtitleBox(lines, maxTextWidth);
                        }),
                      ),
                    );
                  }),
                  Obx(() {
                    final topMargin = showControls.value ? 64.0 : 18.0;
                    return AnimatedPadding(
                      duration: const Duration(milliseconds: 180),
                      curve: Curves.easeOutCubic,
                      padding: EdgeInsets.only(
                        left: 24,
                        right: 24,
                        top: topMargin,
                      ),
                      child: Align(
                        alignment: Alignment.topCenter,
                        child: Obx(() {
                          final lines =
                              videoPlayerController.topSubtitle.toList();
                          if (!settings.showSubtitle || lines.isEmpty) {
                            return const SizedBox.shrink();
                          }
                          return _buildSubtitleBox(lines, maxTextWidth);
                        }),
                      ),
                    );
                  }),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildVideoOverlay() {
    return Positioned.fill(
      child: Obx(() {
        final visible = showControls.value;
        return AnimatedOpacity(
          opacity: visible ? 1.0 : 0.0,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOut,
          onEnd: () {
            if (mounted && !showControls.value) {
              controlsFullyHidden.value = true;
            }
          },
          child: IgnorePointer(
            ignoring: !visible,
            child: Listener(
              behavior: HitTestBehavior.translucent,
              onPointerDown: (_) {
                if (showControls.value) {
                  restartHideControlsTimer();
                }
              },
              child: PlayerController(player: this),
            ),
          ),
        );
      }),
    );
  }

  var _volumeInterceptEventStream = false;
  final _volumeValue = 0.0.obs;
  final _brightnessValue = 0.0.obs;
  StreamSubscription<double>? _volumeSubscription;
  StreamSubscription<double>? _brightnessSubscription;

  Future<void> _handleVolumeAndBrightness() async {
    try {
      VolumeController.instance.showSystemUI = false;
      _volumeValue.value = await VolumeController.instance.getVolume();
      _volumeSubscription?.cancel();
      _volumeSubscription = VolumeController.instance.addListener((value) {
        if (mounted && !_volumeInterceptEventStream) {
          _volumeValue.value = value;
        }
      });
    } catch (e) {
      debugPrint("Volume controller init error: $e");
    }

    try {
      _brightnessValue.value = await ScreenBrightness.instance.application;
      _brightnessSubscription?.cancel();
      _brightnessSubscription =
          ScreenBrightness.instance.onCurrentBrightnessChanged.listen((value) {
        if (mounted) {
          _brightnessValue.value = value;
        }
      });
    } catch (e) {
      debugPrint("Screen brightness init error: $e");
    }
  }

  final _volumeIndicator = false.obs;
  final _brightnessIndicator = false.obs;
  Timer? _volumeTimer;
  Timer? _brightnessTimer;

  Future<void> setVolume(double value) async {
    if (!isMobile) return;
    try {
      VolumeController.instance.setVolume(value);
    } catch (_) {}
    _volumeValue.value = value;
    _volumeIndicator.value = true;
    _volumeInterceptEventStream = true;
    _volumeTimer?.cancel();
    _volumeTimer = Timer(const Duration(milliseconds: 200), () {
      if (mounted) {
        _volumeIndicator.value = false;
        _volumeInterceptEventStream = false;
      }
    });
  }

  Future<void> setBrightness(double value) async {
    if (!isMobile) return;
    try {
      await ScreenBrightness.instance.setApplicationScreenBrightness(value);
    } catch (_) {}
    _brightnessIndicator.value = true;
    _brightnessTimer?.cancel();
    _brightnessTimer = Timer(const Duration(milliseconds: 200), () {
      if (mounted) {
        _brightnessIndicator.value = false;
      }
    });
  }

  final forwardDoubleTapLabel = 0.obs;
  final backwardDoubleTapLabel = 0.obs;
  Timer? forwardDoubleTapTimeout;
  Timer? backwardsDoubleTapTimeout;
  final skipForwardDuration = 0.obs;
  final skipBackwardsDuration = 0.obs;

  void _handleDoubleTap(TapDownDetails details) {
    if (isControlsLocked.value) return;
    final screenWidth = MediaQuery.of(context).size.width;
    final tapPosition = details.globalPosition;
    final isLeft = tapPosition.dx < screenWidth / 2;
    _skipSegments(isLeft ? SkipDirection.backward : SkipDirection.forward);
  }

  double initialSpeed = 1.0;
  RxBool isLongPress = false.obs;

  void _handleLongPressStart(LongPressStartDetails details) {
    if (isControlsLocked.value) return;
    if (!isLongPress.value) {
      initialSpeed = videoPlayerController.currentSpeed.value;
    }
    isLongPress.value = true;
    videoPlayerController.setRate(2.0);
  }

  void _restoreLongPressSpeed() {
    if (!isLongPress.value) return;
    isLongPress.value = false;
    videoPlayerController.setRate(initialSpeed);
  }

  void _handleLongPressEnd(LongPressEndDetails details) {
    _restoreLongPressSpeed();
  }

  void _handleLongPressCancel() {
    _restoreLongPressSpeed();
  }

  void _skipSegments(SkipDirection direction) {
    if (direction == SkipDirection.backward) {
      skipBackwardsDuration.value += 10;
      backwardDoubleTapLabel.value += 10;
    } else {
      skipForwardDuration.value += 10;
      forwardDoubleTapLabel.value += 10;
    }

    direction == SkipDirection.backward
        ? _backwardAnimationController.forward(from: 0)
        : _forwardAnimationController.forward(from: 0);

    final currentPosition = videoPlayerController.currentTime.value;

    if (direction == SkipDirection.backward) {
      backwardsDoubleTapTimeout?.cancel();
      videoPlayerController.seek(
        Duration(seconds: max(0, currentPosition.inSeconds - 10)),
      );
      backwardsDoubleTapTimeout = Timer(const Duration(milliseconds: 900), () {
        _backwardAnimationController.stop();
        backwardDoubleTapLabel.value = 0;
        skipBackwardsDuration.value = 0;
      });
    } else {
      forwardDoubleTapTimeout?.cancel();
      videoPlayerController.seek(
        Duration(seconds: currentPosition.inSeconds + 10),
      );
      forwardDoubleTapTimeout = Timer(const Duration(milliseconds: 900), () {
        _forwardAnimationController.stop();
        forwardDoubleTapLabel.value = 0;
        skipForwardDuration.value = 0;
      });
    }
  }

  Widget _buildRippleEffect({
    required RxInt tapLabel,
    required AnimationController controller,
    required bool isForward,
  }) {
    return Obx(() {
      if (tapLabel.value == 0) return const SizedBox();

      return AnimatedPositioned(
        left: isForward ? MediaQuery.of(context).size.width / 1.5 : 0,
        width: MediaQuery.of(context).size.width / 2.5,
        top: 0,
        bottom: 0,
        duration: const Duration(milliseconds: 1000),
        child: AnimatedBuilder(
          animation: controller,
          builder: (context, child) {
            final scale = Tween<double>(begin: 1.5, end: 1).animate(
              CurvedAnimation(parent: controller, curve: Curves.bounceInOut),
            );

            return GestureDetector(
              onDoubleTapDown: (t) => _handleDoubleTap(t),
              child: Opacity(
                opacity: 1.0 - controller.value,
                child: Container(
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: Colors.white.withOpacity(0.2),
                    borderRadius: BorderRadius.only(
                      topLeft: Radius.circular(isForward ? 500 : 0),
                      topRight: Radius.circular(isForward ? 0 : 500),
                      bottomLeft: Radius.circular(isForward ? 500 : 0),
                      bottomRight: Radius.circular(isForward ? 0 : 500),
                    ),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ScaleTransition(
                        scale: scale,
                        child: Icon(
                          isForward
                              ? Icons.fast_forward_rounded
                              : Icons.fast_rewind_rounded,
                          color: Colors.white,
                          size: 40,
                        ),
                      ),
                      Container(
                        margin: const EdgeInsets.only(top: 20),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16.0,
                          vertical: 8.0,
                        ),
                        child: Text(
                          "${tapLabel.value}s",
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      );
    });
  }

  Widget _buildForwardRippleEffect() => _buildRippleEffect(
    tapLabel: forwardDoubleTapLabel,
    controller: _forwardAnimationController,
    isForward: true,
  );

  Widget _buildBackwardRippleEffect() => _buildRippleEffect(
    tapLabel: backwardDoubleTapLabel,
    controller: _backwardAnimationController,
    isForward: false,
  );

  Widget _buildEpisodeList() {
    var episodeList = widget.media.anime?.episodes ?? {};
    if (episodeList.isEmpty) {
      return const Padding(
        padding: EdgeInsets.all(16.0),
        child: Center(child: Text("No episodes available")),
      );
    }
    var (chunk, initChunkIndex) = buildChunks(
      context,
      episodeList,
      widget.media.userProgress.toString(),
    );

    RxInt selectedChunkIndex = (-1).obs;
    selectedChunkIndex = selectedChunkIndex.value == -1
        ? initChunkIndex
        : selectedChunkIndex;

    return ScrollConfig(
      context,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.start,
        children: [
          _buildTitle(),
          ChunkSelector(context, chunk, selectedChunkIndex, reverse),
          Obx(() {
            var reversed = reverse.value
                ? chunk.map((element) => element.reversed.toList()).toList()
                : chunk;
            if (reversed.isEmpty) {
              return const SizedBox.shrink();
            }
            final safeIdx = selectedChunkIndex.value.clamp(0, reversed.length - 1);
            return EpisodeAdaptor(
              type: viewType.value,
              source: widget.source,
              episodeList: reversed[safeIdx],
              mediaData: widget.media,
              onEpisodeClick: () => Get.back(),
            );
          }),
        ],
      ),
    );
  }

  Widget _buildTitle() {
    return Padding(
      padding: const EdgeInsets.symmetric(),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            getString.episode(widget.media.anime?.episodes?.length ?? 1),
            style: const TextStyle(
              fontFamily: 'Poppins',
              fontWeight: FontWeight.bold,
              fontSize: 16,
            ),
            overflow: TextOverflow.ellipsis,
            maxLines: 1,
          ),
          IconButton(
            onPressed: () => settingsDialog(),
            icon: Icon(
              Icons.menu_rounded,
              color: Theme.of(context).colorScheme.onSurface,
            ),
          ),
        ],
      ),
    );
  }

  void settingsDialog() => AnimeCompactSettings(
    context,
    widget.media,
    widget.source,
    [],
    [],
    (i, t) {
      viewType.value = i.viewType;
      reverse.value = i.isReverse;
    },
  ).showDialog();

  void _handleKeyPress(KeyEvent event) async {
    if (event is KeyDownEvent) {
      final isShiftPressed =
          HardwareKeyboard.instance.logicalKeysPressed.contains(
            LogicalKeyboardKey.shiftLeft,
          ) ||
          HardwareKeyboard.instance.logicalKeysPressed.contains(
            LogicalKeyboardKey.shiftRight,
          ) ||
          HardwareKeyboard.instance.logicalKeysPressed.contains(
            LogicalKeyboardKey.shift,
          );

      if (event.logicalKey == LogicalKeyboardKey.arrowLeft ||
          event.logicalKey == LogicalKeyboardKey.arrowRight) {
        final isRight = event.logicalKey == LogicalKeyboardKey.arrowRight;

        if (isShiftPressed) {
          await videoPlayerController.stepFrame(isRight);
        } else {
          _skipSegments(
            isRight ? SkipDirection.forward : SkipDirection.backward,
          );
        }
      } else if (event.logicalKey == LogicalKeyboardKey.space) {
        await videoPlayerController.playOrPause();
      } else if (event.logicalKey == LogicalKeyboardKey.enter) {
        showEpisodes.value = !showEpisodes.value;
      } else if (RegExp(r'^[0-9]$').hasMatch(event.logicalKey.keyLabel)) {
        final keyNumber = int.parse(event.logicalKey.keyLabel);

        final videoDurationSeconds =
            videoPlayerController.maxTime.value.inSeconds;
        double targetSeconds;

        if (keyNumber == 1) {
          targetSeconds = 0;
        } else if (keyNumber == 0) {
          targetSeconds = videoDurationSeconds.toDouble();
        } else {
          targetSeconds = (keyNumber / 10) * videoDurationSeconds;
        }

        await videoPlayerController.seek(
          Duration(seconds: targetSeconds.toInt()),
        );
      }
    }
  }
}

enum SkipDirection { backward, forward }
