import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../Extensions/SourceMethods.dart';
import '../../Models/DEpisode.dart';
import '../../Models/DMedia.dart';
import '../../Models/Page.dart';
import '../../Models/Pages.dart';
import '../../Models/SourcePreference.dart' as s;
import '../../Models/Video.dart';
import 'Eval/dart/model/m_manga.dart';
import 'Eval/dart/model/m_pages.dart';
import 'Eval/dart/model/source_preference.dart';
import 'Models/Source.dart';
import '../../Logger.dart';
import 'Util/ChapterRecognition.dart';
import 'Util/extension_preferences_providers.dart';
import 'Util/get_source_preference.dart';
import 'Util/lib.dart';
import 'Eval/dart/model/filter.dart';

class MangayomiSourceMethods implements SourceMethods {
  @override
  final MSource source;

  MangayomiSourceMethods(this.source);

  static bool _isCloudflareError(Object error) {
    final msg = error.toString();
    final lower = msg.toLowerCase();
    return msg.contains('CLOUDFLARE_CHALLENGE:') ||
        lower.contains('cloudflare') ||
        lower.contains('cf_clearance') ||
        lower.contains('just a moment') ||
        RegExp(r'\b(403|503)\b').hasMatch(lower);
  }

  @override
  Future<DMedia> getDetail(DMedia media) async {
    final service = getExtensionService(source);
    final MManga data;
    try {
      data = await service.getDetail(media.url!);
    } finally {
      releaseExtensionService(source, service);
    }

    DMedia createMediaData(Map<String, dynamic> args) {
      final media = args['media'] as DMedia;
      final data = args['data'] as MManga;

      final rawChapters = data.chapters
          ?.where((e) => e.name != null && e.url != null)
          .toList();

      final episodes = <DEpisode>[];
      if (rawChapters != null) {
        for (var i = 0; i < rawChapters.length; i++) {
          final e = rawChapters[i];
          final parsedNum = ChapterRecognition.parseChapterNumber(
            media.title ?? '',
            e.name!,
          );
          String epNumStr;
          if (parsedNum is num && parsedNum > 0) {
            epNumStr = parsedNum % 1 == 0
                ? parsedNum.toInt().toString()
                : parsedNum.toString();
          } else if (parsedNum == 0 &&
              RegExp(r'\b0(?:\.0+)?\b').hasMatch(e.name!)) {
            epNumStr = '0';
          } else {
            final m = RegExp(
              r'(?:episode|ep\.?|ch\.?|chapter)?\s*(\d+(?:\.\d+)?)',
              caseSensitive: false,
            ).firstMatch(e.name!);
            if (m != null) {
              epNumStr = m.group(1)!;
            } else {
              epNumStr = (i + 1).toString();
            }
          }
          episodes.add(
            DEpisode(
              name: e.name!,
              originalName: e.name!,
              url: e.url!,
              episodeNumber: epNumStr,
              originalEpisodeNumber: epNumStr,
              dateUpload: e.dateUpload,
              scanlator: e.scanlator,
            ),
          );
        }
      }
      return DMedia(
        title: (data.name?.trim().isNotEmpty == true) ? data.name : media.title,
        url: media.url,
        cover: (data.imageUrl?.trim().isNotEmpty == true)
            ? data.imageUrl
            : media.cover,
        description: data.description,
        artist: data.artist,
        author: data.author,
        genre: data.genre,
        episodes: episodes,
      );
    }

    final mediaData = await compute(createMediaData, {
      'media': media,
      'data': data,
    });
    return mediaData;
  }

  @override
  Future<Pages> getLatestUpdates(int page) async {
    final service = getExtensionService(source);
    final MPages data;
    try {
      data = await service.getLatestUpdates(page);
    } finally {
      releaseExtensionService(source, service);
    }

    return Pages(hasNextPage: data.hasNextPage, list: _mapMediaList(data.list));
  }

  @override
  Future<Pages> getPopular(int page) async {
    final service = getExtensionService(source);
    final MPages data;
    try {
      data = await service.getPopular(page);
    } finally {
      releaseExtensionService(source, service);
    }

    return Pages(hasNextPage: data.hasNextPage, list: _mapMediaList(data.list));
  }

  @override
  Future<Pages> search(String query, int page, List<dynamic> filters) async {
    final service = getExtensionService(source);
    final MPages data;
    try {
      List<dynamic> activeFilters = filters;
      if (filters.isNotEmpty && filters.first is Map) {
        try {
          final filterList = service.getFilterList();
          _applyMangayomiFilters(filterList.filters, filters);
          activeFilters = filterList.filters;
        } catch (e) {
          Logger.log('MangayomiSourceMethods apply filters error: $e');
        }
      }
      data = await service.search(query, page, activeFilters);
    } finally {
      releaseExtensionService(source, service);
    }

    return Pages(hasNextPage: data.hasNextPage, list: _mapMediaList(data.list));
  }

  @override
  Future<List<PageUrl>> getPageList(DEpisode episode) async {
    final service = getExtensionService(source);
    List<dynamic>? data;
    try {
      data = await service.getPageList(episode.url!);
    } catch (e) {
      if (_isCloudflareError(e)) {
        rethrow;
      }
      Logger.log('MangayomiSourceMethods getPageList error: $e');
    } finally {
      releaseExtensionService(source, service);
    }
    if (data == null) return [];
    return data.map((e) => PageUrl(e.url, headers: e.headers)).toList();
  }

  @override
  Future<List<Video>> getVideoList(DEpisode episode) async {
    final service = getExtensionService(source);
    try {
      final data = await service.getVideoList(episode.url!);
      if (data.isEmpty) return [];

      return data.map((e) {
        final q = (e.quality.trim().isNotEmpty) ? e.quality.trim() : 'Default';
        final u = e.url.trim();
        return Video(
          q,
          u,
          q,
          headers: normalizeHeaders(e.headers),
          audios: deduplicateTracks(
            e.audios?.map((a) => Track(file: a.file, label: a.label)),
          ),
          subtitles: deduplicateTracks(
            e.subtitles?.map((s) => Track(file: s.file, label: s.label)),
          ),
        );
      }).toList();
    } catch (e, st) {
      if (_isCloudflareError(e)) {
        rethrow;
      }
      Logger.log('MangayomiSourceMethods getVideoList error: $e\n$st');
      return [];
    } finally {
      releaseExtensionService(source, service);
    }
  }

  @override
  Future<String?> getNovelContent(DEpisode episode) async {
    final service = getExtensionService(source);
    try {
      final data = await service.getHtmlContent(
        episode.name ?? "",
        episode.url ?? "",
      );

      if (data.isEmpty) return null;

      var result = data;
      final trimmed = result.trim();
      if (trimmed.length >= 2 &&
          trimmed.startsWith('"') &&
          trimmed.endsWith('"')) {
        try {
          final decoded = jsonDecode(trimmed);
          if (decoded is String) {
            result = decoded;
          }
        } catch (_) {}
      }

      try {
        final cleaned = await service.cleanHtmlContent(result);
        if (cleaned.trim().isNotEmpty) {
          result = cleaned;
        }
      } catch (_) {
        // Sources that don't override cleanHtmlContent throw unimplemented.
      }

      return result;
    } catch (e, st) {
      if (_isCloudflareError(e)) {
        rethrow;
      }
      Logger.log('MangayomiSourceMethods getNovelContent error: $e\n$st');
      return null;
    } finally {
      releaseExtensionService(source, service);
    }
  }

  @override
  Future<List<s.SourcePreference>> getPreference() async {
    String getType(SourcePreference pref) {
      if (pref.checkBoxPreference != null) {
        return "checkbox";
      } else if (pref.listPreference != null) {
        return "list";
      } else if (pref.multiSelectListPreference != null) {
        return "multi_select";
      } else if (pref.switchPreferenceCompat != null) {
        return "switch";
      } else if (pref.editTextPreference != null) {
        return "text";
      } else {
        return "other";
      }
    }

    try {
      final sourceId = source.id;
      if (sourceId == null) return [];
      final data = getSourcePreference(
        source: source,
      )
          .where((e) => e.key != null)
          .map((e) => getSourcePreferenceEntry(e.key!, sourceId))
          .whereType<SourcePreference>()
          .toList();
      return data
          .map(
            (p) => s.SourcePreference.fromJson(p.toJson())..type = getType(p),
          )
          .toList();
    } catch (e) {
      return [];
    }
  }

  @override
  Future<bool> setPreference(s.SourcePreference pref, value) async {
    var data = SourcePreference.fromJson(pref.toJson())
      ..sourceId = extractSourceId(source.id!);
    if (data.listPreference != null) {
      data.listPreference?.valueIndex = data.listPreference?.entryValues
          ?.indexOf(value ?? '');
    } else if (data.checkBoxPreference != null) {
      data.checkBoxPreference?.value = value;
    } else if (data.switchPreferenceCompat != null) {
      data.switchPreferenceCompat?.value = value;
    } else if (data.editTextPreference != null) {
      data.editTextPreference?.value = value;
    } else if (data.multiSelectListPreference != null) {
      data.multiSelectListPreference?.values = value is List
          ? value.map((e) => e.toString()).toList()
          : const [];
    }
    setPreferenceSetting(data, source);
    return true;
  }

  List<DMedia> _mapMediaList(List<dynamic> list) {
    final results = <DMedia>[];
    for (final e in list) {
      if (e == null) continue;
      final title = e.name?.toString();
      final url = e.link?.toString();
      if ((title == null || title.trim().isEmpty) &&
          (url == null || url.trim().isEmpty)) {
        continue;
      }
      results.add(
        DMedia(
          title: title,
          url: url,
          cover: e.imageUrl?.toString(),
          description: e.description?.toString(),
          artist: e.artist?.toString(),
        ),
      );
    }
    return results;
  }
  @override
  Stream<List<Video>> getVideoListStream(DEpisode episode) {
    return const Stream.empty();
  }

  @override
  void cancelRequest(String token) {}

  @override
  Future<List<dynamic>> getFilterList() async {
    dynamic service;
    try {
      service = getExtensionService(source);
      final filterList = service.getFilterList();
      return filterList.filters.map((f) => _mapMangayomiFilter(f)).toList();
    } catch (e) {
      Logger.log('MangayomiSourceMethods getFilterList error: $e');
      return [];
    } finally {
      if (service != null) {
        releaseExtensionService(source, service);
      }
    }
  }

  Map<String, dynamic> _mapMangayomiFilter(dynamic filter) {
    if (filter is HeaderFilter) {
      return {
        'name': filter.name,
        'type': 'Header',
        'state': null,
      };
    } else if (filter is SeparatorFilter) {
      return {
        'name': '',
        'type': 'Separator',
        'state': null,
      };
    } else if (filter is CheckBoxFilter) {
      return {
        'name': filter.name,
        'type': 'CheckBox',
        'state': filter.state,
      };
    } else if (filter is TriStateFilter) {
      return {
        'name': filter.name,
        'type': 'TriState',
        'state': filter.state,
      };
    } else if (filter is SelectFilter) {
      return {
        'name': filter.name,
        'type': 'Select',
        'state': filter.state,
        'values': filter.values
            .map((v) => v is SelectFilterOption ? v.name : v.toString())
            .toList(),
      };
    } else if (filter is SortFilter) {
      return {
        'name': filter.name,
        'type': 'Sort',
        'state': {
          'index': filter.state.index,
          'ascending': filter.state.ascending,
        },
        'values': filter.values
            .map((v) => v is SelectFilterOption ? v.name : v.toString())
            .toList(),
      };
    } else if (filter is TextFilter) {
      return {
        'name': filter.name,
        'type': 'Text',
        'state': filter.state,
      };
    } else if (filter is GroupFilter) {
      return {
        'name': filter.name,
        'type': 'Group',
        'state': filter.state.map((sub) => _mapMangayomiFilter(sub)).toList(),
      };
    } else {
      if (filter is Map) {
        return Map<String, dynamic>.from(filter);
      }
      return {
        'name': filter.toString(),
        'type': 'Unknown',
        'state': null,
      };
    }
  }

  void _applyMangayomiFilters(List<dynamic> filterList, List<dynamic> uiFilters) {
    for (var i = 0; i < filterList.length && i < uiFilters.length; i++) {
      final filter = filterList[i];
      final uiFilter = uiFilters[i];
      if (uiFilter is! Map) continue;

      final state = uiFilter['state'];
      if (state == null) continue;

      if (filter is CheckBoxFilter) {
        if (state is bool) filter.state = state;
      } else if (filter is TriStateFilter) {
        if (state is int) filter.state = state;
      } else if (filter is SelectFilter) {
        if (state is int) filter.state = state;
      } else if (filter is SortFilter) {
        if (state is Map) {
          filter.state = SortState(
            state['index'] as int? ?? filter.state.index,
            state['ascending'] as bool? ?? filter.state.ascending,
            'SortState',
          );
        }
      } else if (filter is TextFilter) {
        if (state is String) filter.state = state;
      } else if (filter is GroupFilter) {
        if (state is List) {
          _applyMangayomiFilters(filter.state, state);
        }
      }
    }
  }
}
