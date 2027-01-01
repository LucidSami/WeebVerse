import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../Extensions/BridgeSourceMethods.dart';
import '../../weebverse_extension_bridge.dart';

List<Video> _parseCloudStreamVideos(List<dynamic> list) {
  final videos = <Video>[];
  for (final e in list) {
    if (e == null) continue;
    try {
      videos.add(Video.fromCs(Map<String, dynamic>.from(e as Map)));
    } catch (err) {
      debugPrint('Skipping malformed CloudStream video entry: $err');
    }
  }
  return videos;
}

class CloudStreamSourceMethods<T extends Source>
    extends BridgeSourceMethods<T> {
  CloudStreamSourceMethods(super.source, super.bridge);

  @override
  bool get isAnime =>
      source.itemType == ItemType.anime || source.itemType == ItemType.movie;

  Map<String, dynamic> _withSourcePlugin(Map<String, dynamic> args) {
    final plugin = source.sourcePlugin?.trim();
    if (plugin != null && plugin.isNotEmpty) {
      args['sourcePlugin'] = plugin;
    }
    return args;
  }

  static bool _isCloudflareError(Object error) {
    final msg = error.toString();
    final lower = msg.toLowerCase();
    return msg.contains('CLOUDFLARE_CHALLENGE:') ||
        lower.contains('cloudflare') ||
        lower.contains('cf_clearance') ||
        lower.contains('just a moment') ||
        RegExp(r'\b(403|503)\b').hasMatch(lower);
  }

  static const _runtimeBridgeChannel = MethodChannel('weebverseRuntimeBridge');
  static const videoStreamChannel =
      EventChannel('cloudstreamExtensionBridge/videoStream');

  @override
  Future<Pages> search(String query, int page, List<dynamic> filters) async {
    final cleanQuery = query.trim();
    if (cleanQuery.isEmpty) {
      return Pages(list: [], hasNextPage: false);
    }
    final result = await bridge.call<Map<String, dynamic>>(
      'search',
      _withSourcePlugin({
        'apiName': source.id,
        'sourceId': source.id,
        'isAnime': isAnime,
        'query': cleanQuery,
        'page': page,
      }),
    );
    return compute(Pages.fromJson, result);
  }

  @override
  Future<Pages> getPopular(int page) async {
    final result = await bridge.call<Map<String, dynamic>>(
      'getPopular',
      _withSourcePlugin({
        'apiName': source.id,
        'sourceId': source.id,
        'isAnime': isAnime,
        'page': page,
      }),
    );
    return compute(Pages.fromJson, result);
  }

  @override
  Future<Pages> getLatestUpdates(int page) async {
    final result = await bridge.call<Map<String, dynamic>>(
      'getLatestUpdates',
      _withSourcePlugin({
        'apiName': source.id,
        'sourceId': source.id,
        'isAnime': isAnime,
        'page': page,
      }),
    );
    return compute(Pages.fromJson, result);
  }

  /// Extracts a clean URL from the bridge's `getLoadUrl` response, which may
  /// arrive as a `Map` (`{"url": "..."}`), a JSON object string, or a plain URL
  /// string. Rejects empty, `"null"`, and malformed stringified map values.
  static String? extractLoadUrl(dynamic result) {
    if (result == null) return null;
    String? candidate;
    if (result is Map) {
      final raw = result['url'];
      candidate = raw?.toString();
    } else if (result is String) {
      final trimmed = result.trim();
      if (trimmed.isEmpty) return null;
      if (trimmed.startsWith('{') && trimmed.endsWith('}')) {
        try {
          final decoded = jsonDecode(trimmed);
          if (decoded is Map) {
            candidate = decoded['url']?.toString();
          } else {
            return null;
          }
        } catch (_) {
          // Reject stringified Dart map literals like "{url: null}"
          return null;
        }
      } else {
        candidate = trimmed;
      }
    } else {
      candidate = result.toString();
    }
    final url = candidate?.trim();
    if (url == null || url.isEmpty || url == 'null' || url.startsWith('{')) {
      return null;
    }
    return url;
  }

  Future<String?> getLoadUrl(String syncName, String id) async {
    try {
      final args = _withSourcePlugin({
        'apiName': source.id,
        'sourceId': source.id,
        'syncName': syncName,
        'id': id,
      });
      final dynamic result = Platform.isAndroid
          ? await const MethodChannel('cloudstreamExtensionBridge')
              .invokeMethod<dynamic>('getLoadUrl', args)
          : await bridge.call<dynamic>('getLoadUrl', args);
      return extractLoadUrl(result);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<DMedia> getDetail(DMedia media) async {
    final result = await bridge.call<Map<String, dynamic>>(
      'getDetail',
      _withSourcePlugin({
        'apiName': source.id,
        'sourceId': source.id,
        'isAnime': isAnime,
        'url': media.url,
        'media': jsonEncode({
          'title': media.title,
          'url': media.url,
          'thumbnail_url': media.cover,
          'description': media.description,
          'author': media.author,
          'artist': media.artist,
          'genre': media.genre,
          if (source.sourcePlugin != null && source.sourcePlugin!.isNotEmpty)
            'sourcePlugin': source.sourcePlugin,
        }),
      }),
    );
    return compute(DMedia.fromCs, result);
  }

  @override
  Future<List<Video>> getVideoList(DEpisode episode) async {
    try {
      final result = await bridge.call<List<dynamic>>(
        'getVideoList',
        _withSourcePlugin({
          'apiName': source.id,
          'sourceId': source.id,
          'isAnime': isAnime,
          'url': episode.url,
          'episode': jsonEncode({
            'name': episode.originalName ?? episode.name,
            'url': episode.url,
            'episode_number':
                episode.originalEpisodeNumber ?? episode.episodeNumber,
            if (source.sourcePlugin != null && source.sourcePlugin!.isNotEmpty)
              'sourcePlugin': source.sourcePlugin,
          }),
        }),
      );
      return await compute(_parseCloudStreamVideos, result);
    } catch (e) {
      if (_isCloudflareError(e)) {
        rethrow;
      }
      debugPrint('CloudStream getVideoList error: $e');
      return [];
    }
  }

  @override
  Stream<List<Video>> getVideoListStream(DEpisode episode) {
    if (!Platform.isAndroid) {
      return Stream.fromFuture(getVideoList(episode));
    }
    final token = 'cs_${DateTime.now().microsecondsSinceEpoch}';
    final controller = StreamController<List<Video>>();
    final emittedVideos = <Video>[];
    final sharedSubtitles = <Track>[];
    final sharedSubKeys = <String>{};
    final pendingNewSubs = <Track>[];
    Timer? pendingSubSyncTimer;
    var hasPendingSubSync = false;

    List<Track> mergeSubs(List<Track>? existing) {
      final merged = deduplicateTracks(existing);
      final seen = merged
          .map((m) => canonicalSubtitleKey(m.file))
          .where((k) => k.isNotEmpty)
          .toSet();
      for (final s in sharedSubtitles) {
        final key = canonicalSubtitleKey(s.file);
        if (key.isNotEmpty && seen.add(key)) {
          merged.add(
            Track(
              file: s.file,
              label: s.label,
              originalName: s.originalName ?? s.label,
              langTag: s.langTag,
              headers: s.headers == null ? null : Map<String, String>.from(s.headers!),
            ),
          );
        }
      }
      return merged;
    }

    void flushSubSync() {
      pendingSubSyncTimer?.cancel();
      pendingSubSyncTimer = null;
      if (!hasPendingSubSync) return;
      hasPendingSubSync = false;
      final newSubs = List<Track>.from(pendingNewSubs);
      pendingNewSubs.clear();
      if (newSubs.isEmpty || emittedVideos.isEmpty || controller.isClosed) {
        return;
      }
      final deltaKeys = newSubs
          .map((s) => canonicalSubtitleKey(s.file))
          .where((k) => k.isNotEmpty)
          .toList();
      final updated = <Video>[];
      var anyVideoUpdated = false;
      for (final v in emittedVideos) {
        final existing = v.subtitles ?? const <Track>[];
        final existingKeys = existing
            .map((t) => canonicalSubtitleKey(t.file))
            .where((k) => k.isNotEmpty)
            .toSet();
        List<Track>? nextSubs;
        for (var i = 0; i < newSubs.length; i++) {
          final key = deltaKeys[i];
          if (existingKeys.add(key)) {
            nextSubs ??= List<Track>.from(existing);
            nextSubs.add(
              Track(
                file: newSubs[i].file,
                label: newSubs[i].label,
                originalName: newSubs[i].originalName ?? newSubs[i].label,
                langTag: newSubs[i].langTag,
                headers: newSubs[i].headers == null
                    ? null
                    : Map<String, String>.from(newSubs[i].headers!),
              ),
            );
          }
        }
        if (nextSubs != null) {
          anyVideoUpdated = true;
          updated.add(
            Video(
              v.title,
              v.url,
              v.quality,
              headers: v.headers,
              subtitles: nextSubs,
              audios: v.audios,
              timeStamps: v.timeStamps,
              extraData: v.extraData,
            ),
          );
        } else {
          updated.add(v);
        }
      }
      if (!anyVideoUpdated) return;
      emittedVideos
        ..clear()
        ..addAll(updated);
      controller.add(List<Video>.unmodifiable(updated));
    }

    final subscription = videoStreamChannel.receiveBroadcastStream({
      'apiName': source.id,
      'url': episode.url,
      'parameters': {
        'token': token,
        if (source.sourcePlugin != null && source.sourcePlugin!.isNotEmpty)
          'sourcePlugin': source.sourcePlugin,
      },
    }).listen(
      (event) {
        try {
          final Map<String, dynamic> data =
              Map<String, dynamic>.from(event as Map);
          if (data['_eventType'] == 'subtitle') {
            final track = Track.fromJson(data);
            final cleanUrl = normalizeSubtitleUrl(track.file);
            final key = canonicalSubtitleKey(cleanUrl);
            if (cleanUrl != null && key.isNotEmpty && sharedSubKeys.add(key)) {
              final rawName = (track.originalName ?? track.label)?.trim() ?? '';
              final realLabel = (rawName.isNotEmpty && rawName.toLowerCase() != 'null')
                  ? rawName
                  : 'Subtitle';
              final normalized = Track(
                file: cleanUrl,
                label: realLabel,
                originalName: realLabel,
                langTag: track.langTag,
                headers: track.headers,
              );
              sharedSubtitles.add(normalized);
              if (emittedVideos.isNotEmpty && !controller.isClosed) {
                pendingNewSubs.add(normalized);
                hasPendingSubSync = true;
                pendingSubSyncTimer ??= Timer(
                  const Duration(milliseconds: 500),
                  flushSubSync,
                );
              }
            }
            return;
          }

          final parsed = Video.fromCs(data);
          final video = Video(
            parsed.title,
            parsed.url,
            parsed.quality,
            headers: parsed.headers,
            subtitles: mergeSubs(parsed.subtitles),
            audios: parsed.audios,
            timeStamps: parsed.timeStamps,
            extraData: parsed.extraData,
          );
          emittedVideos.add(video);
          if (!controller.isClosed) {
            controller.add([video]);
          }
        } catch (e) {
          debugPrint('Error parsing CloudStream video stream event: $e');
        }
      },
      onError: (error) {
        flushSubSync();
        if (!controller.isClosed) {
          controller.addError(error);
        }
      },
      onDone: () {
        flushSubSync();
        if (!controller.isClosed) {
          controller.close();
        }
      },
      cancelOnError: false,
    );

    controller.onCancel = () {
      pendingSubSyncTimer?.cancel();
      pendingSubSyncTimer = null;
      subscription.cancel();
      unawaited(cancelRequest(token));
    };

    return controller.stream;
  }

  @override
  Future<List<PageUrl>> getPageList(DEpisode episode) {
    throw UnimplementedError();
  }

  @override
  Future<String?> getNovelContent(DEpisode episode) async {
    throw UnimplementedError();
  }

  @override
  Future<List<SourcePreference>> getPreference() async => const [];

  @override
  Future<bool> setPreference(SourcePreference pref, dynamic value) async =>
      false;

  Future<bool> openNativeSettings() async {
    if (!Platform.isAndroid) return false;
    final src = source;
    if (src is CSource && !src.hasSettings) return false;
    try {
      final result = await const MethodChannel('cloudstreamExtensionBridge').invokeMethod<bool>('openSettings', {
        'pluginName': source.name ?? source.id ?? '',
        if (source.sourcePlugin != null && source.sourcePlugin!.isNotEmpty)
          'sourcePlugin': source.sourcePlugin,
      });
      return result ?? false;
    } catch (e) {
      return false;
    }
  }

  @override
  Future<void> cancelRequest(String token) async {
    if (!Platform.isAndroid) return;
    try {
      await _runtimeBridgeChannel.invokeMethod('cancelRequest', {'token': token});
    } catch (_) {}
  }
}
