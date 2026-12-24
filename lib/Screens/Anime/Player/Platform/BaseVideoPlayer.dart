import 'dart:async';

import 'package:weebverse_extension_bridge/AddonManager.dart';
import 'package:weebverse_extension_bridge/Engines/TorrentEngine/LibTorrentAddon.dart';
import 'package:weebverse_extension_bridge/Models/Video.dart' as v;
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:media_kit/media_kit.dart';

import '../SubtitleTextFormatter.dart';

class Chapter {
  final String title;
  final double startTime;

  Chapter({required this.title, required this.startTime});
}

/// Shared abstraction for video player engines (`ExoVideoPlayer` on Android
/// with Media3 pure HW + LTPO VRR, and `MediaKitPlayer` for MPV / desktop / Hi10p fallback).
abstract class BaseVideoPlayer extends GetxController {
  Rx<BoxFit> resizeMode;
  dynamic settings;

  BaseVideoPlayer(this.resizeMode, this.settings);

  Rx<Duration> currentTime = Duration.zero.obs;
  Rx<Duration> maxTime = Duration.zero.obs;
  Rx<Duration> bufferingTime = Duration.zero.obs;
  RxBool isBuffering = true.obs;
  RxBool isPlaying = false.obs;
  RxBool isCompleted = false.obs;
  RxList<SubtitleTrack> subtitles = <SubtitleTrack>[].obs;
  RxList<AudioTrack> audios = <AudioTrack>[].obs;
  RxList<String> subtitle = <String>[].obs;
  RxList<String> topSubtitle = <String>[].obs;
  RxList<Chapter> chapters = <Chapter>[].obs;

  void updateSubtitleCues(
    List<String> rawBottom, {
    List<String> rawTop = const [],
  }) {
    final parsed = SubtitleTextFormatter.parseLines(
      rawBottom,
      rawTopLines: rawTop,
    );
    if (!subtitleLinesEqual(subtitle, parsed.bottomLines)) {
      subtitle.value = List<String>.from(parsed.bottomLines);
    }
    if (!subtitleLinesEqual(topSubtitle, parsed.topLines)) {
      topSubtitle.value = List<String>.from(parsed.topLines);
    }
  }

  void clearSubtitles() {
    if (subtitle.isNotEmpty) {
      subtitle.clear();
    }
    if (topSubtitle.isNotEmpty) {
      topSubtitle.clear();
    }
  }

  static final RegExp _engWordRegex = RegExp(
    r'(?:^|[^a-z])(english|eng|en(?:[-_](?:us|gb|au|ca|nz|ie|in|ph|sg))?)(?:$|[^a-z])',
  );

  /// Word-boundary English detector shared by ExoPlayer, MPV, and subtitle sorting
  /// so non-English tracks like "Bengali", "Avengers", or "Challenge" never false-match.
  static bool isEnglishSubtitleMeta({
    String? label,
    String? lang,
    String? uri,
  }) {
    final l = (label ?? '').toLowerCase().trim();
    final lg = (lang ?? '').toLowerCase().trim();
    if (_engWordRegex.hasMatch(l) || _engWordRegex.hasMatch(lg)) {
      return true;
    }
    final rawUri = (uri ?? '').toLowerCase().trim();
    if (rawUri.isEmpty) return false;
    final pathOnly = rawUri.split('#').first.split('?').first;
    final fileName = pathOnly.contains('/') ? pathOnly.substring(pathOnly.lastIndexOf('/') + 1) : pathOnly;
    return RegExp(
      r'(?:^|[._\-/])(english|eng|en)(?:[._\-]?(?:cc|sdh|forced|hi|us|gb))?\.(?:vtt|srt|ass|ssa|ttml|sub|sbv)$',
    ).hasMatch(fileName);
  }

  static bool isEnglishTrack(v.Track? element) {
    if (element == null) return false;
    return isEnglishSubtitleMeta(
      label: element.label,
      uri: element.file,
    );
  }

  static bool _isExternalTrack(v.Track t) {
    final f = t.file?.trim();
    return f != null && f.isNotEmpty && int.tryParse(f) == null;
  }

  /// Picks at most one preferred external subtitle track to attach at player open
  /// so multi-host aggregators with 50–200+ subtitles don't stall playback startup.
  static v.Track? selectPreferredExternalSubtitle(List<v.Track>? tracks) {
    if (tracks == null || tracks.isEmpty) return null;
    final externalTracks = tracks.where(_isExternalTrack).toList();
    if (externalTracks.isEmpty) return null;

    return externalTracks.firstWhereOrNull((element) {
          final label = (element.label ?? '').toLowerCase().trim();
          return isEnglishTrack(element) &&
              !label.contains('sign') &&
              !label.contains('song');
        }) ??
        externalTracks.firstWhereOrNull(isEnglishTrack);
  }

  /// Orders subtitles with English non-sign tracks first, then other English
  /// tracks, then remaining tracks while preserving relative order.
  static List<v.Track> sortSubtitlesForDisplay(List<v.Track> tracks) {
    if (tracks.length <= 1) return List<v.Track>.from(tracks);
    final engPrimary = <v.Track>[];
    final engOther = <v.Track>[];
    final rest = <v.Track>[];
    for (final t in tracks) {
      if (isEnglishTrack(t)) {
        final label = (t.label ?? '').toLowerCase();
        if (!label.contains('sign') && !label.contains('song')) {
          engPrimary.add(t);
        } else {
          engOther.add(t);
        }
      } else {
        rest.add(t);
      }
    }
    return [...engPrimary, ...engOther, ...rest];
  }
  Rx<double> currentSpeed = 1.0.obs;
  Rx<String?> currentSubtitleLanguage = Rx<String?>(null);
  Rx<String?> currentSubtitleUri = Rx<String?>(null);
  Rx<double> videoFps = 0.0.obs;
  RxBool isResolvingTorrent = false.obs;

  Future<void> open(
    v.Video video,
    Duration duration, {
    String? episodeNumber,
  });

  void listenToPlayerStream();

  Widget playerWidget();

  Future<void> play();

  Future<void> pause();

  Future<void> playOrPause();

  Future<void> seek(Duration duration);

  Future<void> seekFast(Duration duration) => seek(duration);

  Future<void> stepFrame(bool forward) async {}

  Future<void> setRate(double rate);

  Future<void> setVolume(double volume);

  Future<void> setSubtitle(String subtitleUri, String language, bool isUri);

  Future<void> resetSubtitle();

  Future<void> setAudio(String audioUri, String language, bool isUri);

  /// Switches the active file in a currently streaming multi-file torrent.
  Future<void> switchTorrentFile(int fileId) async {}

  bool isTorrentUrl(String url) {
    final lower = url.toLowerCase();
    return lower.startsWith('magnet:') ||
        lower.endsWith('.torrent') ||
        lower.contains('.torrent?');
  }

  bool isTorrServerStreamUrl(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null) return false;
    final host = uri.host.toLowerCase();
    final isLocalHost = host == '127.0.0.1' ||
        host == 'localhost' ||
        host == '::1' ||
        host == '0.0.0.0';
    if (!isLocalHost) return false;
    final path = uri.path.toLowerCase();
    return uri.port == 8090 ||
        uri.port == 41001 ||
        path == '/stream' ||
        path.startsWith('/stream/');
  }

  Future<String> resolvePlaybackUrl(
    v.Video video, {
    String? episodeNumber,
  }) async {
    var url = video.url;
    if (isTorrentUrl(url)) {
      isResolvingTorrent.value = true;
      try {
        final addon = Get.find<AddonManager>().get<LibtorrentAddon>();
        final fileIndex = int.tryParse(
          video.headers?['fileId'] ?? video.headers?['file_index'] ?? '',
        );
        url = await addon.startStream(
          url: url,
          fileIndex: fileIndex,
          episodeNumber: episodeNumber,
        );
      } finally {
        isResolvingTorrent.value = false;
      }
    } else if (isTorrServerStreamUrl(url)) {
      try {
        final addon = Get.find<AddonManager>().get<LibtorrentAddon>();
        await addon.ensureStarted();
      } catch (_) {}
    } else {
      unawaited(stopTorrentImmediately());
    }
    return url;
  }

  Future<void> stopTorrentImmediately() async {
    if (!Get.isRegistered<AddonManager>()) return;
    try {
      final addon = Get.find<AddonManager>().get<LibtorrentAddon>();
      if (addon.activeHash != null || addon.isRunning) {
        await addon.stop();
      }
    } catch (_) {}
  }

  void scheduleTorrentCleanup() {
    unawaited(stopTorrentImmediately());
  }
}
