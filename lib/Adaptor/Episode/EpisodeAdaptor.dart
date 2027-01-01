import 'dart:async';
import 'dart:io';

import 'package:weebverse/Functions/Function.dart';
import 'package:weebverse/Preferences/IsarDataClasses/MediaSettings/MediaSettings.dart';
import 'package:weebverse/Preferences/PrefManager.dart';
import 'package:weebverse_extension_bridge/weebverse_extension_bridge.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_staggered_grid_view/flutter_staggered_grid_view.dart';
import 'package:string_similarity/string_similarity.dart';

import '../../Animation/ScaleAnimation.dart';
import '../../DataClass/Media.dart';
import '../../Screens/Anime/Player/Player.dart';
import '../../Screens/Detail/Tabs/Watch/Functions/CloudflareHelper.dart';
import '../../Screens/Extensions/ExtensionSettings/SourcePreferenceScreen.dart';
import '../../Widgets/CustomBottomDialog.dart';
import 'EpisodeCompactViewHolder.dart';
import 'EpisodeGridViewHolder.dart';
import 'EpisodeListViewHolder.dart';

class EpisodeAdaptor extends StatefulWidget {
  final int type;
  final Source source;
  final List<DEpisode> episodeList;
  final Media mediaData;
  final VoidCallback? onEpisodeClick;

  const EpisodeAdaptor({
    super.key,
    required this.type,
    required this.source,
    required this.episodeList,
    required this.mediaData,
    this.onEpisodeClick,
  });

  @override
  EpisodeAdaptorState createState() => EpisodeAdaptorState();
}

class EpisodeAdaptorState extends State<EpisodeAdaptor> {
  late List<DEpisode> episodeList;

  @override
  void initState() {
    super.initState();
    episodeList = widget.episodeList;
  }

  @override
  void didUpdateWidget(EpisodeAdaptor oldWidget) {
    super.didUpdateWidget(oldWidget);
    setState(() {
      episodeList = widget.episodeList;
    });
  }

  @override
  Widget build(BuildContext context) {
    switch (widget.type) {
      case 0:
        return _buildListLayout();
      case 1:
        return _buildGridLayout();
      case 2:
        return _buildCompactView();
      default:
        return _buildListLayout();
    }
  }

  Widget _buildListLayout() {
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 500),
      child: Container(
        constraints: const BoxConstraints(maxHeight: double.infinity),
        child: ListView.builder(
          physics: const NeverScrollableScrollPhysics(),
          shrinkWrap: true,
          itemCount: episodeList.length,
          itemBuilder: (context, index) {
            return SlideAndScaleAnimation(
              initialScale: 0.0,
              finalScale: 1.0,
              initialOffset: const Offset(1.0, 0.0),
              finalOffset: Offset.zero,
              duration: const Duration(milliseconds: 200),
              child: GestureDetector(
                onTap: () => onEpisodeClick(
                  context,
                  episodeList[index],
                  widget.source,
                  widget.mediaData,
                  widget.onEpisodeClick,
                ),
                child: SizedBox(
                  width: double.infinity,
                  child: EpisodeListView(
                    episode: episodeList[index],
                    mediaData: widget.mediaData,
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildGridLayout() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final parentWidth = constraints.maxWidth;
        var crossAxisCount = (parentWidth / 180).floor();
        if (crossAxisCount < 1) crossAxisCount = 1;
        return AnimatedSwitcher(
          duration: const Duration(milliseconds: 500),
          child: Padding(
            padding:
                const EdgeInsets.symmetric(vertical: 16.0, horizontal: 16.0),
            child: StaggeredGrid.count(
              crossAxisCount: crossAxisCount,
              children: List.generate(
                episodeList.length,
                (index) {
                  return SlideAndScaleAnimation(
                    initialScale: 0.0,
                    finalScale: 1.0,
                    initialOffset: const Offset(1.0, 0.0),
                    finalOffset: Offset.zero,
                    duration: const Duration(milliseconds: 200),
                    child: GestureDetector(
                      onTap: () => onEpisodeClick(
                        context,
                        episodeList[index],
                        widget.source,
                        widget.mediaData,
                        widget.onEpisodeClick,
                      ),
                      onLongPress: () {},
                      child: SizedBox(
                        width: 180,
                        height: 120,
                        child: EpisodeCardView(
                          episode: episodeList[index],
                          mediaData: widget.mediaData,
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildCompactView() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final parentWidth = constraints.maxWidth;
        var crossAxisCount = (parentWidth / 82).floor();
        if (crossAxisCount < 1) crossAxisCount = 1;
        return AnimatedSwitcher(
          duration: const Duration(milliseconds: 500),
          child: Padding(
            padding:
                const EdgeInsets.symmetric(vertical: 16.0, horizontal: 16.0),
            child: StaggeredGrid.count(
              crossAxisCount: crossAxisCount,
              children: List.generate(
                episodeList.length,
                (index) {
                  return SlideAndScaleAnimation(
                    initialScale: 0.0,
                    finalScale: 1.0,
                    initialOffset: const Offset(1.0, 0.0),
                    finalOffset: Offset.zero,
                    duration: const Duration(milliseconds: 200),
                    child: GestureDetector(
                      onTap: () => onEpisodeClick(
                        context,
                        episodeList[index],
                        widget.source,
                        widget.mediaData,
                        widget.onEpisodeClick,
                      ),
                      onLongPress: () {},
                      child: SizedBox(
                        width: 82,
                        height: 82,
                        child: EpisodeCompactView(
                          episode: episodeList[index],
                          mediaData: widget.mediaData,
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        );
      },
    );
  }
}

class _CachedVideosEntry {
  final List<Video> videos;
  final DateTime cachedAt;
  _CachedVideosEntry(this.videos, this.cachedAt);
}

const _kVideoCacheTtl = Duration(minutes: 15);
const int _kMaxVideoCacheEntries = 60;
final Map<String, _CachedVideosEntry> _videoCache = {};

void _putVideoCache(String key, List<Video> videos) {
  _videoCache.remove(key);
  _videoCache[key] = _CachedVideosEntry(videos, DateTime.now());
  while (_videoCache.length > _kMaxVideoCacheEntries) {
    _videoCache.remove(_videoCache.keys.first);
  }
}

void clearVideoCacheForSource(Source source) {
  final prefix = '${source.managerId ?? source.runtimeType}:${source.id ?? source.name}:';
  _videoCache.removeWhere((k, _) => k.startsWith(prefix));
}

bool _isLocalhostVideoUrl(String rawUrl) {
  final uri = Uri.tryParse(rawUrl.trim());
  final host = uri?.host.toLowerCase();
  return host == 'localhost' || host == '127.0.0.1' || host == '::1';
}

bool _isVideoPreferred(Video v) => v.extraData?['preferred'] == true;

int _extractResolutionScore(Video v) {
  final explicitRes = v.extraData?['resolution'];
  if (explicitRes is int && explicitRes > 0) return explicitRes;
  if (explicitRes is num && explicitRes > 0) return explicitRes.toInt();
  final haystack = '${v.quality} ${v.title ?? ''}'.toLowerCase();
  if (haystack.contains('2160') || haystack.contains('4k')) return 2160;
  if (haystack.contains('1440') || haystack.contains('2k')) return 1440;
  if (haystack.contains('1080')) return 1080;
  if (haystack.contains('720')) return 720;
  if (haystack.contains('480')) return 480;
  if (haystack.contains('360')) return 360;
  return 0;
}

void _mergeSubtitlesAcrossVideos(List<Video> videos) {
  // Group by sibling prefix (e.g. "[DUB]" vs "[SUB]") so unrelated sibling
  // tracks don't bleed subtitles across one another.
  final groups = <String, List<Video>>{};
  for (final video in videos) {
    final title = video.title?.trim() ?? '';
    final match = RegExp(r'^\[([^\]]+)\]').firstMatch(title);
    final groupKey = match != null ? match.group(1)!.trim().toLowerCase() : '';
    groups.putIfAbsent(groupKey, () => []).add(video);
  }

  for (final groupVideos in groups.values) {
    final allSubtitles = deduplicateTracks(
      groupVideos.expand((v) => v.subtitles ?? const <Track>[]),
    );
    if (allSubtitles.isEmpty) continue;
    for (final video in groupVideos) {
      video.subtitles = deduplicateTracks([
        ...(video.subtitles ?? const <Track>[]),
        ...allSubtitles,
      ]);
    }
  }
}

String _scopedEpisodePrefKey(Media media, Source source, String suffix) =>
    "${media.simkl ? 'simkl-' : ''}${media.id}-${source.managerId ?? 'ext'}-${source.id ?? source.name}-$suffix";

T? _loadScopedEpisodePref<T>(
  Media media,
  Source source,
  String suffix, {
  T? defaultValue,
}) {
  final scoped = _scopedEpisodePrefKey(media, source, suffix);
  final current = loadCustomData<T>(scoped);
  if (current != null) return current;
  final legacyKey = "${media.id}-${source.name}-$suffix";
  return loadCustomData<T>(legacyKey, defaultValue: defaultValue);
}

String _episodeVideoCacheKey(Source source, DEpisode episode) =>
    "${source.managerId ?? 'ext'}:${source.id ?? source.name}:${episode.url ?? episode.episodeNumber}";

List<Video> _tagVideosWithGroup(
  List<Video> batch,
  String? groupLabel, {
  required bool hasSiblings,
}) {
  final cleanGroup = groupLabel?.trim() ?? '';
  if (!hasSiblings || cleanGroup.isEmpty) return batch;
  final lowerGroup = cleanGroup.toLowerCase();
  return batch.map((v) {
    final baseLabel = (v.title?.trim().isNotEmpty == true)
        ? v.title!.trim()
        : v.quality.trim();
    if (baseLabel.toLowerCase().contains(lowerGroup)) {
      return v;
    }
    return Video(
      '[$cleanGroup] $baseLabel',
      v.url,
      v.quality,
      headers: v.headers == null ? null : Map<String, String>.from(v.headers!),
      subtitles: v.subtitles == null ? null : List<Track>.from(v.subtitles!),
      audios: v.audios == null ? null : List<Track>.from(v.audios!),
      timeStamps: v.timeStamps,
      extraData: v.extraData,
    );
  }).toList();
}

Future<List<Video>> _collectVideosForEpisode(
  Source source,
  DEpisode episode, {
  Duration timeout = const Duration(seconds: 60),
}) async {
  // Prefer streaming video resolution on CloudStream and Aniyomi on Android
  // (collects hosters incrementally instead of blocking until the slowest server).
  final supportsStream =
      Platform.isAndroid &&
      (source.methods is CloudStreamSourceMethods ||
          source.methods is AniyomiSourceMethods);

  if (supportsStream) {
    final streamed = <Video>[];
    final streamedByKey = <String, Video>{};
    final completer = Completer<void>();
    Timer? overallTimer;
    Timer? idleTimer;
    StreamSubscription<List<Video>>? sub;
    Object? streamError;
    bool streamCompleted = false;

    void finish() {
      overallTimer?.cancel();
      idleTimer?.cancel();
      if (!completer.isCompleted) {
        completer.complete();
      }
    }

    overallTimer = Timer(timeout, finish);

    try {
      sub = source.methods.getVideoListStream(episode).listen(
        (batch) {
          for (final v in batch) {
            final u = v.url.trim();
            if (u.isEmpty || u.toLowerCase() == 'null') continue;
            final key = _videoDedupeKey(v);
            final existing = streamedByKey[key];
            if (existing == null) {
              streamedByKey[key] = v;
              streamed.add(v);
            } else if (v.subtitles != null && v.subtitles!.isNotEmpty) {
              existing.subtitles = deduplicateTracks([
                ...(existing.subtitles ?? const <Track>[]),
                ...v.subtitles!,
              ]);
            }
          }
          if (streamed.isNotEmpty) {
            idleTimer?.cancel();
            idleTimer = Timer(const Duration(seconds: 15), finish);
          }
        },
        onError: (Object err) {
          streamError ??= err;
          finish();
        },
        onDone: () {
          streamCompleted = true;
          finish();
        },
        cancelOnError: false,
      );

      await completer.future;
    } catch (e) {
      streamError ??= e;
    } finally {
      overallTimer.cancel();
      idleTimer?.cancel();
      try {
        await sub?.cancel();
      } catch (_) {}
    }

    if (streamed.isEmpty &&
        streamError != null &&
        CloudflareHelper.isCloudflareError(streamError)) {
      throw streamError!;
    }

    if (streamed.isNotEmpty) {
      return streamed;
    }
    // Avoid double-running a full 60s loadLinks when the stream already completed cleanly with 0 links.
    if (streamCompleted && streamError == null) {
      return const <Video>[];
    }
  }

  return source.methods.getVideoList(episode).timeout(
        timeout,
        onTimeout: () => <Video>[],
      );
}

Future<List<Video>> getCombinedVideoList(Source source, DEpisode episode) async {
  if (episode.servers != null && episode.servers!.isNotEmpty) {
    return episode.servers!;
  }
  final cacheKey = _episodeVideoCacheKey(source, episode);
  final cachedEntry = _videoCache[cacheKey];
  if (cachedEntry != null &&
      cachedEntry.videos.isNotEmpty &&
      DateTime.now().difference(cachedEntry.cachedAt) < _kVideoCacheTtl &&
      !cachedEntry.videos.any((v) => _isLocalhostVideoUrl(v.url))) {
    episode.servers = cachedEntry.videos;
    return cachedEntry.videos;
  }
  if (cachedEntry != null) {
    _videoCache.remove(cacheKey);
  }

  final combinedVideos = <Video>[];
  final videosByKey = <String, Video>{};
  Object? cloudflareError;
  final hasSiblings =
      episode.siblings != null && episode.siblings!.isNotEmpty;

  void addVideos(List<Video> list, String? groupLabel) {
    final tagged = _tagVideosWithGroup(
      list,
      groupLabel,
      hasSiblings: hasSiblings,
    );
    for (final v in tagged) {
      final cleanUrl = v.url.trim();
      if (cleanUrl.isEmpty || cleanUrl.toLowerCase() == 'null') continue;
      final key = _videoDedupeKey(v);
      final existing = videosByKey[key];
      if (existing == null) {
        v.subtitles = deduplicateTracks(v.subtitles);
        videosByKey[key] = v;
        combinedVideos.add(v);
      } else if (v.subtitles != null && v.subtitles!.isNotEmpty) {
        existing.subtitles = deduplicateTracks([
          ...(existing.subtitles ?? const <Track>[]),
          ...v.subtitles!,
        ]);
      }
    }
  }

  // Primary episode fetch with generous timeout for JS scrapers and hosters
  try {
    final primaryResults = await _collectVideosForEpisode(
      source,
      episode,
      timeout: const Duration(seconds: 60),
    );
    addVideos(primaryResults, episode.scanlator);
  } catch (e) {
    if (CloudflareHelper.isCloudflareError(e)) {
      cloudflareError ??= e;
    }
    debugPrint("Error fetching videos for episode ${episode.episodeNumber}: $e");
  }

  // Fetch siblings sequentially so QuickJS / bridge is never hammered concurrently
  final siblings = episode.siblings;
  if (siblings != null && siblings.isNotEmpty) {
    for (final sib in siblings) {
      try {
        final sibResults = await _collectVideosForEpisode(
          source,
          sib,
          timeout: const Duration(seconds: 30),
        );
        addVideos(sibResults, sib.scanlator);
      } catch (e) {
        if (CloudflareHelper.isCloudflareError(e)) {
          cloudflareError ??= e;
        }
        debugPrint(
            "Error fetching sibling videos for episode ${sib.episodeNumber}: $e");
      }
    }
  }

  if (combinedVideos.isEmpty && cloudflareError != null) {
    throw cloudflareError;
  }

  if (combinedVideos.isNotEmpty) {
    if (source.methods is CloudStreamSourceMethods) {
      _mergeSubtitlesAcrossVideos(combinedVideos);
    }
    final isAniyomi = source.methods is AniyomiSourceMethods;
    final indexed = combinedVideos.asMap().entries.toList();
    indexed.sort((a, b) {
      final prefA = _isVideoPreferred(a.value) ? 1 : 0;
      final prefB = _isVideoPreferred(b.value) ? 1 : 0;
      if (prefA != prefB) return prefB.compareTo(prefA);
      if (!isAniyomi) {
        final scoreDiff =
            _extractResolutionScore(b.value).compareTo(_extractResolutionScore(a.value));
        if (scoreDiff != 0) return scoreDiff;
      }
      return a.key.compareTo(b.key);
    });
    final sortedVideos = indexed.map((e) => e.value).toList();
    final hasLocalhostUrl = sortedVideos.any((v) => _isLocalhostVideoUrl(v.url));
    if (!hasLocalhostUrl) {
      _putVideoCache(cacheKey, sortedVideos);
      episode.servers = sortedVideos;
    }
    return sortedVideos;
  }

  return combinedVideos;
}

void onEpisodeClick(
  BuildContext context,
  DEpisode episode,
  Source source,
  Media mediaData,
  VoidCallback? onTapCallback, {
  List<Video>? servers,
}) async {
  if (mediaData.nameRomaji == "Local files") {
    onTapCallback?.call();
    navigateToPage(
      context,
      MediaPlayer(
        media: mediaData,
        index: 0,
        videos: [Video(episode.name, episode.url!, "Media")],
        currentEpisode: episode,
        source: source,
      ),
    );
    return;
  }
  servers ??= episode.servers;
  final lastSourceKey = _scopedEpisodePrefKey(mediaData, source, "lastSource");
  final autoKey = _scopedEpisodePrefKey(mediaData, source, "autoSource");

  final autoSourceMatch =
      AutoSourceMatch.fromJson(loadData(PrefName.autoSourceMatch));

  String? lastSelectedSource =
      _loadScopedEpisodePref<String>(mediaData, source, "lastSource");
  bool autoSelect =
      _loadScopedEpisodePref<bool>(mediaData, source, "autoSource", defaultValue: false) ??
          false;

  if (servers != null && servers.isNotEmpty) {
    if (!autoSelect || lastSelectedSource == null) {
      openSourceSelectionSheet(
        context,
        episode,
        source,
        mediaData,
        onTapCallback,
      );
      return;
    }
    final index = findBestSourceIndex(
      servers,
      lastSelectedSource,
      autoSourceMatch,
    );

    if (index == null) {
      saveCustomData(lastSourceKey, null);
      openSourceSelectionSheet(
        context,
        episode,
        source,
        mediaData,
        onTapCallback,
      );
      return;
    }

    onTapCallback?.call();
    navigateToPage(
      context,
      MediaPlayer(
        media: mediaData,
        index: index,
        videos: servers,
        currentEpisode: episode,
        source: source,
      ),
    );
    return;
  }

  if (!autoSelect || lastSelectedSource == null) {
    openSourceSelectionSheet(
        context, episode, source, mediaData, onTapCallback);
    return;
  }

  final navigator = Navigator.of(context);
  showAutoSelectingDialog(context, mediaData, autoKey, lastSourceKey);

  List<Video> videos = const [];
  Object? fetchErr;
  try {
    videos = await getCombinedVideoList(source, episode);
  } catch (e) {
    fetchErr = e;
  }

  if (!context.mounted) return;
  if (navigator.canPop()) {
    navigator.pop();
  }

  final stillAuto =
      _loadScopedEpisodePref<bool>(mediaData, source, "autoSource", defaultValue: false) ??
          false;
  if (!stillAuto) {
    return;
  }

  if (fetchErr != null || videos.isEmpty) {
    openSourceSelectionSheet(
        context, episode, source, mediaData, onTapCallback);
    return;
  }

  final index =
      findBestSourceIndex(videos, lastSelectedSource, autoSourceMatch);

  if (index == null) {
    saveCustomData(lastSourceKey, null);
    openSourceSelectionSheet(
        context, episode, source, mediaData, onTapCallback);
    return;
  }

  onTapCallback?.call();
  navigator.push(
    MaterialPageRoute(
      builder: (_) => MediaPlayer(
        media: mediaData,
        index: index,
        videos: videos,
        currentEpisode: episode,
        source: source,
      ),
    ),
  );
}

void showAutoSelectingDialog(
  BuildContext context,
  Media mediaData,
  String autoKey,
  String lastSourceKey,
) {
  final dialog = CustomBottomDialog(
    viewList: [
      Row(
        children: [
          const SizedBox(width: 16),
          const SizedBox(
            height: 28,
            width: 28,
            child: CircularProgressIndicator(strokeWidth: 3),
          ),
          const SizedBox(width: 16),
          const Text(
            "Auto selecting...",
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
          ),
          const Spacer(),
          TextButton(
            onPressed: () {
              saveCustomData(autoKey, false);
              Navigator.pop(context);
            },
            child: const Text("Cancel"),
          ),
        ],
      ),
    ],
  );
  showCustomBottomDialog(context, dialog);
}

int? findBestSourceIndex(
  List<Video> videos,
  String lastSource,
  AutoSourceMatch autoSourceMatch,
) {
  if (autoSourceMatch == AutoSourceMatch.Exact) {
    final index = videos.indexWhere(
      (v) => (v.title ?? v.quality) == lastSource,
    );
    return index == -1 ? null : index;
  }

  var bestScore = 0.0;
  var bestIndex = -1;

  for (var i = 0; i < videos.length; i++) {
    final title = videos[i].title ?? videos[i].quality;
    final score = lastSource.similarityTo(title);
    if (score > bestScore) {
      bestScore = score;
      bestIndex = i;
    }
  }

  return (bestIndex >= 0 && bestScore >= 0.35) ? bestIndex : null;
}


String _videoDedupeKey(Video v) {
  final headers = v.headers;
  final headerStr = (headers == null || headers.isEmpty)
      ? ''
      : (headers.entries.toList()
            ..sort((a, b) => a.key.toLowerCase().compareTo(b.key.toLowerCase())))
            .map((e) => '${e.key.toLowerCase()}=${e.value}')
            .join('&');
  return '${v.url.trim()}|${v.quality.trim()}|$headerStr';
}

Stream<List<Video>> _streamVideosForEpisode(
  Source source,
  DEpisode episode,
) {
  final controller = StreamController<List<Video>>();
  StreamSubscription<List<Video>>? activeSub;
  var cancelled = false;

  controller.onCancel = () async {
    cancelled = true;
    await activeSub?.cancel();
  };

  Future<void> run() async {
    final targets = <DEpisode>[episode, ...?episode.siblings];
    final hasSiblings = targets.length > 1;
    final supportsStream =
        Platform.isAndroid &&
        (source.methods is CloudStreamSourceMethods ||
            source.methods is AniyomiSourceMethods);

    for (var i = 0; i < targets.length; i++) {
      if (cancelled) break;
      final item = targets[i];
      final itemTimeout = i == 0
          ? (source.methods is CloudStreamSourceMethods
                ? const Duration(seconds: 90)
                : const Duration(seconds: 60))
          : const Duration(seconds: 30);
      var itemEmitted = false;
      Object? itemStreamError;

      if (supportsStream) {
        final done = Completer<void>();
        final timer = Timer(itemTimeout, () {
          if (!done.isCompleted) done.complete();
        });
        try {
          activeSub = source.methods
              .getVideoListStream(item)
              .listen(
                (batch) {
                  if (!cancelled && batch.isNotEmpty) {
                    itemEmitted = true;
                    controller.add(
                      _tagVideosWithGroup(
                        batch,
                        item.scanlator,
                        hasSiblings: hasSiblings,
                      ),
                    );
                  }
                },
                onError: (Object err, StackTrace st) {
                  itemStreamError ??= err;
                  if (!cancelled) controller.addError(err, st);
                },
                onDone: () {
                  if (!done.isCompleted) done.complete();
                },
                cancelOnError: false,
              );
          await done.future;
        } catch (err, st) {
          itemStreamError ??= err;
          if (!cancelled) controller.addError(err, st);
        } finally {
          timer.cancel();
          try {
            await activeSub?.cancel();
          } catch (_) {}
          activeSub = null;
        }
      }

      if (!cancelled && !itemEmitted && itemStreamError == null && !supportsStream) {
        try {
          final list = await source.methods
              .getVideoList(item)
              .timeout(itemTimeout, onTimeout: () => <Video>[]);
          if (!cancelled && list.isNotEmpty) {
            controller.add(
              _tagVideosWithGroup(
                list,
                item.scanlator,
                hasSiblings: hasSiblings,
              ),
            );
          }
        } catch (err, st) {
          if (!cancelled) controller.addError(err, st);
        }
      }
    }

    if (!cancelled && !controller.isClosed) {
      await controller.close();
    }
  }

  unawaited(run());
  return controller.stream;
}

void openSourceSelectionSheet(
  BuildContext context,
  DEpisode episode,
  Source source,
  Media mediaData,
  VoidCallback? onTapCallback, {
  @visibleForTesting Stream<List<Video>>? testVideoStream,
}) {
  final dialog = CustomBottomDialog(
    title: "Select Source",
    body: _SourceSelectionSheet(
      episode: episode,
      source: source,
      mediaData: mediaData,
      onTapCallback: onTapCallback,
      testVideoStream: testVideoStream,
    ),
  );

  showCustomBottomDialog(context, dialog);
}

class _SourceSelectionSheet extends StatefulWidget {
  final DEpisode episode;
  final Source source;
  final Media mediaData;
  final VoidCallback? onTapCallback;
  final Stream<List<Video>>? testVideoStream;

  const _SourceSelectionSheet({
    required this.episode,
    required this.source,
    required this.mediaData,
    this.onTapCallback,
    this.testVideoStream,
  });

  @override
  State<_SourceSelectionSheet> createState() => _SourceSelectionSheetState();
}

String _videoGroupKey(Video video) {
  final title = video.title?.trim() ?? '';
  final match = RegExp(r'^\[([^\]]+)\]').firstMatch(title);
  return match != null ? match.group(1)!.trim().toLowerCase() : '';
}

class _SourceSelectionSheetState extends State<_SourceSelectionSheet> {
  static const Duration _uiThrottleInterval = Duration(milliseconds: 250);
  static const double _estimatedSourceCardHeight = 82.0;

  late bool _autoSelect;
  late final String _autoKey;
  late final String _lastSourceKey;
  late final String _cacheKey;

  StreamSubscription<List<Video>>? _subscription;
  Timer? _uiThrottleTimer;
  bool _pendingUiRefresh = false;
  final List<Video> _videos = [];
  final List<String> _videoKeys = [];
  final Map<String, Video> _videoByKey = {};
  final Map<String, List<Track>> _sharedSubtitlesByGroup = {};
  final Map<String, Set<String>> _sharedSubtitleKeysByGroup = {};
  bool _isLoading = true;
  Object? _cloudflareError;
  bool _autoOpened = false;
  bool _isOpeningPlayer = false;
  bool _userHasScrolled = false;

  @override
  void initState() {
    super.initState();
    _autoKey = _scopedEpisodePrefKey(
      widget.mediaData,
      widget.source,
      "autoSource",
    );
    _lastSourceKey = _scopedEpisodePrefKey(
      widget.mediaData,
      widget.source,
      "lastSource",
    );
    _cacheKey = _episodeVideoCacheKey(widget.source, widget.episode);
    _autoSelect = _loadScopedEpisodePref<bool>(
          widget.mediaData,
          widget.source,
          "autoSource",
          defaultValue: false,
        ) ??
        false;
    _startExtraction();
  }

  @override
  void dispose() {
    _uiThrottleTimer?.cancel();
    _uiThrottleTimer = null;
    unawaited(_subscription?.cancel());
    super.dispose();
  }

  void _scheduleUiRefresh({bool immediate = false}) {
    if (!mounted) return;
    if (immediate) {
      _uiThrottleTimer?.cancel();
      _uiThrottleTimer = null;
      _pendingUiRefresh = false;
      setState(() {});
      return;
    }
    _pendingUiRefresh = true;
    _uiThrottleTimer ??= Timer(_uiThrottleInterval, () {
      _uiThrottleTimer = null;
      if (!mounted || !_pendingUiRefresh) return;
      _pendingUiRefresh = false;
      setState(() {});
    });
  }

  void _collectSubtitlesForGroup(Video video, List<Track>? tracks) {
    if (tracks == null || tracks.isEmpty) return;
    final groupKey = _videoGroupKey(video);
    final seen = _sharedSubtitleKeysByGroup.putIfAbsent(groupKey, () => <String>{});
    final collected = _sharedSubtitlesByGroup.putIfAbsent(groupKey, () => <Track>[]);
    for (final track in tracks) {
      final cleanUrl = normalizeSubtitleUrl(track.file);
      if (cleanUrl == null) continue;
      final subKey = canonicalSubtitleKey(cleanUrl);
      if (subKey.isNotEmpty && seen.add(subKey)) {
        final rawName = (track.originalName ?? track.label)?.trim() ?? '';
        final realLabel = (rawName.isNotEmpty && rawName.toLowerCase() != 'null')
            ? rawName
            : 'Subtitle';
        collected.add(
          Track(
            file: cleanUrl,
            label: realLabel,
            originalName: realLabel,
            nameSuffix: track.nameSuffix,
            langTag: track.langTag,
            headers: track.headers == null
                ? null
                : Map<String, String>.from(track.headers!),
          ),
        );
      }
    }
  }

  void _applySharedSubtitlesToVideo(Video video) {
    final shared = _sharedSubtitlesByGroup[_videoGroupKey(video)];
    if (shared == null || shared.isEmpty) return;
    video.subtitles = deduplicateTracks([
      ...(video.subtitles ?? const <Track>[]),
      ...shared,
    ]);
  }

  void _sortVideosStable() {
    if (_videos.length <= 1) return;
    final isAniyomi = widget.source.methods is AniyomiSourceMethods;
    final indexed = List.generate(
      _videos.length,
      (i) => (index: i, video: _videos[i], key: _videoKeys[i]),
    );
    indexed.sort((a, b) {
      final prefA = _isVideoPreferred(a.video) ? 1 : 0;
      final prefB = _isVideoPreferred(b.video) ? 1 : 0;
      if (prefA != prefB) return prefB.compareTo(prefA);
      if (!isAniyomi) {
        final scoreDiff = _extractResolutionScore(
          b.video,
        ).compareTo(_extractResolutionScore(a.video));
        if (scoreDiff != 0) return scoreDiff;
      }
      return a.index.compareTo(b.index);
    });
    _videos
      ..clear()
      ..addAll(indexed.map((e) => e.video));
    _videoKeys
      ..clear()
      ..addAll(indexed.map((e) => e.key));
  }

  void _startExtraction({bool clearCache = false}) {
    _uiThrottleTimer?.cancel();
    _uiThrottleTimer = null;
    _pendingUiRefresh = false;
    unawaited(_subscription?.cancel());
    if (clearCache) {
      _videoCache.remove(_cacheKey);
      widget.episode.servers = null;
    }

    setState(() {
      _videos.clear();
      _videoKeys.clear();
      _videoByKey.clear();
      _sharedSubtitlesByGroup.clear();
      _sharedSubtitleKeysByGroup.clear();
      _cloudflareError = null;
      _autoOpened = false;
      _isOpeningPlayer = false;
      _userHasScrolled = false;
      _isLoading = true;
    });

    if (widget.testVideoStream == null) {
      if (widget.episode.servers != null && widget.episode.servers!.isNotEmpty) {
        _applyVideos(widget.episode.servers!);
        _finalizeExtraction();
        return;
      }

      final cachedEntry = _videoCache[_cacheKey];
      if (cachedEntry != null &&
          cachedEntry.videos.isNotEmpty &&
          DateTime.now().difference(cachedEntry.cachedAt) < _kVideoCacheTtl &&
          !cachedEntry.videos.any((v) => _isLocalhostVideoUrl(v.url))) {
        widget.episode.servers = cachedEntry.videos;
        _applyVideos(cachedEntry.videos);
        _finalizeExtraction();
        return;
      }
      if (cachedEntry != null) {
        _videoCache.remove(_cacheKey);
      }
    }

    final stream = widget.testVideoStream ??
        _streamVideosForEpisode(
          widget.source,
          widget.episode,
        );
    _subscription = stream.listen(
      (batch) {
        if (!mounted) return;
        final wasEmpty = _videos.isEmpty;
        final addedNewVideo = _applyVideos(batch);
        if (addedNewVideo) {
          _scheduleUiRefresh(immediate: wasEmpty);
        }
      },
      onError: (Object err) {
        if (!mounted) return;
        if (CloudflareHelper.isCloudflareError(err)) {
          _cloudflareError ??= err;
        }
      },
      onDone: _finalizeExtraction,
      cancelOnError: false,
    );
  }

  bool _applyVideos(List<Video> batch) {
    final isCloudStream = widget.source.methods is CloudStreamSourceMethods;
    var addedNewVideo = false;
    for (final v in batch) {
      final cleanUrl = v.url.trim();
      if (cleanUrl.isEmpty || cleanUrl.toLowerCase() == 'null') continue;
      final dedupeKey = _videoDedupeKey(v);
      final existing = _videoByKey[dedupeKey];
      if (existing == null) {
        if (isCloudStream) {
          _collectSubtitlesForGroup(v, v.subtitles);
        }
        v.subtitles = deduplicateTracks(v.subtitles);
        _videoByKey[dedupeKey] = v;
        _videoKeys.add(dedupeKey);
        _videos.add(v);
        addedNewVideo = true;
      } else if (v.subtitles != null && v.subtitles!.isNotEmpty) {
        if (isCloudStream) {
          _collectSubtitlesForGroup(existing, v.subtitles);
        }
        // Only append unseen tracks during live streaming; full dedupe happens on finalize/open.
        final curSubs = existing.subtitles ?? const <Track>[];
        if (v.subtitles!.length > curSubs.length) {
          final seen = curSubs
              .map((t) => canonicalSubtitleKey(t.file))
              .where((k) => k.isNotEmpty)
              .toSet();
          List<Track>? nextSubs;
          for (final t in v.subtitles!) {
            final clean = normalizeSubtitleUrl(t.file);
            if (clean == null) continue;
            final key = canonicalSubtitleKey(clean);
            if (key.isNotEmpty && seen.add(key)) {
              nextSubs ??= List<Track>.from(curSubs);
              final rawName = (t.originalName ?? t.label)?.trim() ?? '';
              final realLabel =
                  (rawName.isNotEmpty && rawName.toLowerCase() != 'null')
                      ? rawName
                      : 'Subtitle';
              nextSubs.add(
                Track(
                  file: clean,
                  label: realLabel,
                  originalName: realLabel,
                  nameSuffix: t.nameSuffix,
                  langTag: t.langTag,
                  headers: t.headers == null
                      ? null
                      : Map<String, String>.from(t.headers!),
                ),
              );
            }
          }
          if (nextSubs != null) {
            existing.subtitles = nextSubs;
          }
        }
      }
    }
    return addedNewVideo;
  }

  void _finalizeExtraction() {
    if (!mounted) return;
    _uiThrottleTimer?.cancel();
    _uiThrottleTimer = null;
    _pendingUiRefresh = false;
    if (widget.source.methods is CloudStreamSourceMethods && _videos.isNotEmpty) {
      for (final video in _videos) {
        _applySharedSubtitlesToVideo(video);
      }
    }
    if (!_userHasScrolled) {
      _sortVideosStable();
    }
    if (widget.testVideoStream == null &&
        _videos.isNotEmpty &&
        !_videos.any((v) => _isLocalhostVideoUrl(v.url))) {
      _putVideoCache(_cacheKey, List<Video>.from(_videos));
      widget.episode.servers = List<Video>.from(_videos);
    }

    setState(() {
      _isLoading = false;
    });

    if (_videos.length == 1 && !_autoOpened) {
      _autoOpened = true;
      _openPlayer(0);
    }
  }

  void _openPlayer(int index) {
    if (!mounted || _isOpeningPlayer || index < 0 || index >= _videos.length) {
      return;
    }
    _isOpeningPlayer = true;
    unawaited(_subscription?.cancel());
    if (widget.source.methods is CloudStreamSourceMethods) {
      for (final video in _videos) {
        _applySharedSubtitlesToVideo(video);
      }
    }
    final selected = _videos[index];
    saveCustomData(
      _lastSourceKey,
      selected.title ?? selected.quality,
    );
    final videosSnapshot = List<Video>.from(_videos);
    final navigator = Navigator.of(context);
    Future.microtask(() {
      if (!mounted) return;
      if (navigator.canPop()) {
        navigator.pop();
      }
      widget.onTapCallback?.call();
      navigator.push(
        MaterialPageRoute(
          builder: (_) => MediaPlayer(
            media: widget.mediaData,
            index: index,
            videos: videosSnapshot,
            currentEpisode: widget.episode,
            source: widget.source,
          ),
        ),
      );
    });
  }

  Future<void> _verifyCloudflareAndRetry() async {
    final challengeUrl = CloudflareHelper.extractChallengeUrl(
      _cloudflareError,
      fallbackUrl: widget.episode.url,
      baseUrl: widget.source.baseUrl,
    );
    if (challengeUrl == null || challengeUrl.isEmpty) {
      snackString('No site URL available for Cloudflare verification');
      return;
    }
    final solved = await CloudflareHelper.openBypass(
      context,
      url: challengeUrl,
      title: widget.source.name,
    );
    if (solved && mounted) {
      _startExtraction(clearCache: true);
    }
  }

  Widget _buildSourceList(ColorScheme theme) {
    return Flexible(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final maxHeight = constraints.maxHeight.isFinite
              ? constraints.maxHeight
              : MediaQuery.sizeOf(context).height * 0.65;
          final targetHeight = (_videos.length * _estimatedSourceCardHeight) + 16.0;
          final listHeight = targetHeight < maxHeight ? targetHeight : maxHeight;
          return SizedBox(
            height: listHeight,
            child: NotificationListener<UserScrollNotification>(
              onNotification: (notification) {
                if (!_userHasScrolled &&
                    notification.direction != ScrollDirection.idle) {
                  _userHasScrolled = true;
                }
                return false;
              },
              child: ListView.builder(
                physics: const ClampingScrollPhysics(),
                cacheExtent: 240,
                padding: const EdgeInsets.only(bottom: 8),
                itemCount: _videos.length,
                itemBuilder: (context, index) {
                  final item = _videos[index];
                  return RepaintBoundary(
                    key: ValueKey(_videoKeys[index]),
                    child: Card(
                      margin: const EdgeInsets.symmetric(
                        vertical: 6,
                        horizontal: 16,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      elevation: 2,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () => _openPlayer(index),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 14,
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Expanded(
                                child: Text(
                                  item.title ?? item.quality,
                                  maxLines: 3,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Icon(
                                Icons.play_arrow,
                                size: 24,
                                color: theme.primary,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).colorScheme;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              Checkbox(
                value: _autoSelect,
                onChanged: (checked) {
                  _autoSelect = checked ?? false;
                  saveCustomData(_autoKey, _autoSelect);
                  if (!_autoSelect) {
                    saveCustomData(_lastSourceKey, null);
                  }
                  setState(() {});
                },
              ),
              const Text(
                "Auto Select Source",
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
            ],
          ),
        ),
        if (_isLoading)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
            child: Column(
              children: [
                const LinearProgressIndicator(minHeight: 3),
                if (_videos.isEmpty)
                  const Padding(
                    padding: EdgeInsets.only(top: 16),
                    child: Center(
                      child: Text('Extracting available servers...'),
                    ),
                  ),
              ],
            ),
          ),
        if (!_isLoading && _videos.isEmpty && _cloudflareError != null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 20),
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: theme.surfaceContainerHighest.withValues(alpha: 0.6),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: theme.outline.withValues(alpha: 0.3)),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.shield_outlined, size: 40, color: theme.primary),
                  const SizedBox(height: 10),
                  const Text(
                    "Cloudflare Verification Required",
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    "Complete the security check for ${widget.source.name} to load video servers.",
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 13,
                      color: theme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 14),
                  FilledButton.icon(
                    onPressed: _verifyCloudflareAndRetry,
                    icon: const Icon(Icons.verified_user_rounded),
                    label: const Text("Verify Cloudflare & Retry"),
                  ),
                ],
              ),
            ),
          )
        else if (!_isLoading && _videos.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 32, horizontal: 24),
            child: Center(
              child: Builder(
                builder: (context) {
                  final src = widget.source;
                  final hasNativeSettings = src is CSource &&
                      src.hasSettings &&
                      src.methods is CloudStreamSourceMethods;
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.error_outline,
                        size: 48,
                        color: theme.error,
                      ),
                      const SizedBox(height: 12),
                      const Text(
                        "No stream servers found for this episode.",
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                      ),
                      if (hasNativeSettings) ...[
                        const SizedBox(height: 8),
                        Text(
                          "This extension has configurable settings (such as login or cookies) that may be required to load servers.",
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 13,
                            color: theme.onSurfaceVariant,
                          ),
                        ),
                      ],
                      const SizedBox(height: 16),
                      Wrap(
                        spacing: 12,
                        runSpacing: 8,
                        alignment: WrapAlignment.center,
                        children: [
                          if (hasNativeSettings)
                            FilledButton.tonalIcon(
                              onPressed: () =>
                                  openExtensionSettings(context, widget.source),
                              icon: const Icon(Icons.settings_rounded),
                              label: const Text("Extension Settings"),
                            ),
                          ElevatedButton.icon(
                            onPressed: () => _startExtraction(clearCache: true),
                            icon: const Icon(Icons.refresh),
                            label: const Text("Retry"),
                          ),
                        ],
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        if (_videos.isNotEmpty) _buildSourceList(theme),
      ],
    );
  }
}
