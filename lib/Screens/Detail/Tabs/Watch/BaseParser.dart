import 'dart:async';

import 'package:async/async.dart';
import 'package:weebverse/Downloader/AnimeLocalSource.dart';
import 'package:weebverse/Theme/LanguageSwitcher.dart';
import 'package:weebverse_extension_bridge/weebverse_extension_bridge.dart';
import 'package:flutter/cupertino.dart';
import 'package:fuzzywuzzy/fuzzywuzzy.dart';
import 'package:get/get.dart';

import '../../../../Adaptor/Episode/EpisodeAdaptor.dart';
import '../../../../DataClass/Media.dart';
import '../../../../Preferences/IsarDataClasses/ShowResponse/ShowResponse.dart';
import '../../../../Preferences/PrefManager.dart';
import '../../../../Services/ApiCacheManager.dart';
import '../../../../Widgets/CustomBottomDialog.dart';
import '../../../Settings/language.dart';
import 'Functions/CloudflareHelper.dart';
import 'Functions/MediaNameAdapter.dart';
import 'Widgets/WrongTitle.dart';

abstract class BaseParser extends GetxController {
  var selectedMedia = Rxn<DMedia?>(null);
  var status = Rxn<String>(null);
  var source = Rxn<Source>(null);
  var error = Rxn<ParserError>();

  var scanlator = Rxn<List<String>>(null);

  var toggledScanlators = Rxn<List<bool>>(null);
  final Rx<List<Source>> sourceList = Rx([]);
  final RxBool sourcesLoaded = false.obs;

  StreamSubscription<List<Source>>? _sourceListSubscription;
  Worker? _managerWorker;
  Worker? _languageWorker;

  static ItemType itemTypeForMedia(Media media) {
    if (media.simkl) return ItemType.movie;
    if (media.anime != null) return ItemType.anime;
    if (isNovelMedia(media)) return ItemType.novel;
    return ItemType.manga;
  }

  void initSourceList(Media media) {
    final itemType = itemTypeForMedia(media);

    final extensionManager = Get.find<ExtensionManager>();
    String orderKey =
        '${extensionManager[itemType].name}_${itemType.name}_order';

    void updateSourceList(List<Source> sources) {
      final selectedLanguages = extensionManager[itemType]
          .state(itemType)
          .selectedLanguages;
      final filteredSources = selectedLanguages.isEmpty
          ? sources
          : sources.where((source) {
              final lang = source.lang?.toLowerCase() ?? '';
              return selectedLanguages.contains(lang);
            }).toList();

      final sortedSources = [
        ...applySavedOrder(List<Source>.from(filteredSources), orderKey),
        if (itemType == ItemType.anime) AnimeLocalSource(),
      ];

      sourceList.value = sortedSources;

      final nonLocalSources =
          sortedSources.where((s) => s is! AnimeLocalSource).toList();

      final currentSourceExists = source.value != null &&
          sortedSources.any(
            (s) =>
                s.id == source.value!.id &&
                s.managerId == source.value!.managerId,
          );
      final isCurrentlyLocalOnly =
          source.value == null || source.value is AnimeLocalSource;
      final hasRealSources = nonLocalSources.isNotEmpty;

      if (!sourcesLoaded.value || !currentSourceExists || (isCurrentlyLocalOnly && hasRealSources)) {
        if (nonLocalSources.isEmpty && sources.isEmpty) {
          sourcesLoaded.value = true;
          final fallback = sortedSources.firstOrNull;
          source.value = fallback;
          if (fallback != null) {
            clearMediaContent();
            searchMedia(fallback, media);
          }
          return;
        }

        String nameAndLang(Source source) {
          final isDuplicateName =
              sortedSources.where((s) => s.name == source.name).length > 1;

          return isDuplicateName
              ? '${source.name!} - ${completeLanguageName((source.lang ?? 'all').toLowerCase())}'
              : source.name!;
        }

        var lastUsedSource = media.settings.lastUsedSource;
        if (lastUsedSource == null ||
            !sortedSources.any((e) => nameAndLang(e) == lastUsedSource)) {
          final firstCandidate = nonLocalSources.isNotEmpty
              ? nonLocalSources.first
              : sortedSources.first;
          lastUsedSource = nameAndLang(firstCandidate);
        }

        final selectedSource =
            sortedSources.firstWhereOrNull(
              (e) => nameAndLang(e) == lastUsedSource,
            ) ??
            (nonLocalSources.isNotEmpty
                ? nonLocalSources.first
                : sortedSources.first);

        source.value = selectedSource;
        clearMediaContent();
        searchMedia(selectedSource, media);
        sourcesLoaded.value = true;
      }
    }

    void subscribeToCurrentManager({bool isSwitch = false}) {
      _sourceListSubscription?.cancel();
      _languageWorker?.dispose();

      if (isSwitch) {
        _currentOperation?.cancel();
        sourcesLoaded.value = false;
        source.value = null;
        clearMediaContent();
      }

      final manager = extensionManager[itemType];
      final state = manager.state(itemType);

      if (state.installed.value.isEmpty) {
        if (itemType == ItemType.anime) {
          manager.fetchInstalledAnimeExtensions();
        } else if (itemType == ItemType.manga) {
          manager.fetchInstalledMangaExtensions();
        } else if (itemType == ItemType.novel) {
          manager.fetchInstalledNovelExtensions();
        } else if (itemType == ItemType.movie) {
          manager.fetchInstalledMovieExtensions();
        }
      }

      updateSourceList(state.installed.value);

      _sourceListSubscription = state.installed.listen(updateSourceList);

      _languageWorker = ever<Set<String>>(
        state.selectedLanguages,
        (_) => updateSourceList(state.installed.value),
      );
    }

    _sourceListSubscription?.cancel();
    _managerWorker?.dispose();

    subscribeToCurrentManager();

    _managerWorker = ever(extensionManager.current, (_) {
      subscribeToCurrentManager(isSwitch: true);
    });
  }

  void clearMediaContent() {
    selectedMedia.value = null;
    error.value = null;
    status.value = null;
  }

  void switchManager(ItemType itemType, String managerId, Media media) {
    final extensionManager = Get.find<ExtensionManager>();
    if (extensionManager[itemType].id == managerId) return;

    _currentOperation?.cancel();
    sourcesLoaded.value = false;
    source.value = null;
    clearMediaContent();

    extensionManager.switchManager(itemType, managerId);
  }

  List<Source> applySavedOrder(List<Source> list, String orderKey) {
    final saved = loadCustomData<List<String>>(
      orderKey,
      defaultValue: const [],
    );

    if (saved == null || saved.isEmpty) return list;

    final order = <String, int>{
      for (var i = 0; i < saved.length; i++) saved[i]: i,
    };

    list.sort((a, b) {
      final ai = order[a.id] ?? 1 << 30;
      final bi = order[b.id] ?? 1 << 30;
      return ai.compareTo(bi);
    });

    return list;
  }

  @override
  void dispose() {
    _currentOperation?.cancel();
    _sourceListSubscription?.cancel();
    _managerWorker?.dispose();
    _languageWorker?.dispose();
    super.dispose();
  }

  CancelableOperation? _currentOperation;
  bool _usedCachedShowResponse = false;
  bool _usedDirectSyncMatch = false;
  int _searchGeneration = 0;

  bool get usedCachedShowResponse => _usedCachedShowResponse;
  bool get usedDirectSyncMatch => _usedDirectSyncMatch;
  int get searchGeneration => _searchGeneration;
  int advanceSearchGeneration() => ++_searchGeneration;

  Future<void> searchMedia(
    Source source,
    Media mediaData, {
    Function(DMedia? response)? onFinish,
    bool bypassDirectSync = false,
  }) async {
    final gen = advanceSearchGeneration();
    _currentOperation?.cancel();

    _currentOperation = CancelableOperation.fromFuture(
      _performSearch(
        source,
        mediaData,
        onFinish,
        generation: gen,
        bypassDirectSync: bypassDirectSync,
      ),
      onCancel: () {
        if (gen == _searchGeneration) {
          status.value = "Search canceled";
        }
      },
    );

    await _currentOperation?.valueOrCancellation();
  }

  Future<void> _performSearch(
    Source source,
    Media mediaData,
    Function(DMedia? response)? onFinish, {
    required int generation,
    bool bypassDirectSync = false,
  }) async {
    bool isStale() => generation != _searchGeneration;
    try {
      if (isStale()) return;
      _usedCachedShowResponse = false;
      _usedDirectSyncMatch = false;
      selectedMedia.value = null;
      status.value = "Searching...";
      var saved = _loadShowResponse(source, mediaData);
      if (isStale()) return;
      if (saved != null) {
        final savedMemo = _loadShowMemo(source, mediaData);
        var response = DMedia(
          title: saved.name,
          cover: saved.coverUrl,
          url: saved.link,
          memo: savedMemo,
        );
        if (isStale()) return;
        selectedMedia.value = response;
        _usedCachedShowResponse = true;
        _saveShowResponse(mediaData, response, source, selected: true);
        onFinish?.call(response);
        return;
      }
      final targetTitles = <String>{
        mediaData.mainName().trim(),
        mediaData.nameRomaji.trim(),
        MediaNameAdapter.stripSubtitle(mediaData.mainName()).trim(),
        if (mediaData.nameRomaji.trim().isNotEmpty)
          MediaNameAdapter.stripSubtitle(mediaData.nameRomaji).trim(),
        ...mediaData.synonyms.map((s) => s.trim()),
      }.where((t) => t.isNotEmpty).toList();

      DMedia? bestMatch;
      double bestScore = 0.0;
      Object? lastSearchError;
      Object? cloudflareError;
      final attemptedQueries = <String>{};

      if (!bypassDirectSync) {
        final methods = source.methods;
        if (methods is CloudStreamSourceMethods) {
          final syncTargets = <MapEntry<String, String>>[];
          if (mediaData.simkl) {
            if (mediaData.idImdb != null && mediaData.idImdb!.isNotEmpty) {
              syncTargets.add(MapEntry('Imdb', mediaData.idImdb!));
            }
            if (mediaData.id > 0) {
              syncTargets.add(MapEntry('Simkl', mediaData.id.toString()));
            }
          } else if (mediaData.anime != null) {
            final anilistId = mediaData.idAnilist ??
                (!mediaData.mal && !mediaData.kitsu ? mediaData.id : null);
            if (anilistId != null && anilistId > 0) {
              syncTargets.add(MapEntry('Anilist', anilistId.toString()));
            }
            final malId = mediaData.idMAL ??
                (mediaData.mal && !mediaData.kitsu ? mediaData.id : null);
            if (malId != null && malId > 0) {
              syncTargets.add(MapEntry('MyAnimeList', malId.toString()));
            }
            if (mediaData.idKitsu != null && mediaData.idKitsu!.isNotEmpty) {
              syncTargets.add(MapEntry('Kitsu', mediaData.idKitsu!));
            }
          }

          for (final entry in syncTargets) {
            final directUrl = await methods.getLoadUrl(entry.key, entry.value);
            if (isStale()) return;
            if (directUrl != null && directUrl.isNotEmpty) {
              bestMatch = DMedia(
                title: mediaData.mainName(),
                cover: mediaData.cover,
                url: directUrl,
              );
              bestScore = 1.0;
              _usedDirectSyncMatch = true;
              break;
            }
          }
        }
      }

      double scoreCandidate(DMedia m) {
        var score = MediaNameAdapter.scoreAgainstTitles(
          m.title,
          targetTitles,
          ratio,
          mediaData.format,
        );
        final targetYear = mediaData.startDate?.year;
        if (targetYear != null && m.year != null) {
          if (m.year == targetYear) {
            score += mediaData.simkl ? 0.12 : 0.08;
          } else if ((m.year! - targetYear).abs() > 2) {
            score -= mediaData.simkl ? 0.12 : 0.08;
          }
        }
        if (mediaData.simkl) {
          if (m.isMovie != null) {
            score += (m.isMovie == mediaData.isSimklMovie) ? 0.10 : -0.15;
          } else if (m.tvType != null) {
            final t = m.tvType!.toLowerCase();
            final looksMovie = t.contains('movie');
            final looksSeries = t.contains('series') || t.contains('tv');
            if (mediaData.isSimklMovie && looksMovie) score += 0.10;
            if (!mediaData.isSimklMovie && looksSeries) score += 0.10;
          }
        } else if (mediaData.anime != null) {
          final isAnimeMovie = mediaData.format?.toUpperCase() == 'MOVIE';
          if (m.isMovie != null) {
            score += (m.isMovie == isAnimeMovie) ? 0.08 : -0.10;
          } else if (m.tvType != null) {
            final t = m.tvType!.toLowerCase();
            final looksMovie = t.contains('movie');
            final looksSeries =
                t.contains('anime') && !looksMovie || t.contains('ova');
            if (isAnimeMovie && looksMovie) score += 0.08;
            if (!isAnimeMovie && looksSeries) score += 0.08;
          }
        }
        return score.clamp(0.0, 1.5);
      }

      Future<bool> searchCandidate(String queryText) async {
        if (isStale()) return false;
        final cleanQuery = queryText.trim();
        if (cleanQuery.isEmpty) return true;
        if (!attemptedQueries.add(cleanQuery.toLowerCase())) return true;
        status.value = "Searching : $cleanQuery";
        try {
          final res = await source.methods.search(cleanQuery, 1, []);
          if (isStale()) return false;
          final validList = res.list
              .where((m) => m.title != null && m.title!.trim().isNotEmpty)
              .toList();
          if (validList.isEmpty) return true;

          validList.sort((a, b) => scoreCandidate(b).compareTo(scoreCandidate(a)));

          final top = validList.first;
          final topScore = scoreCandidate(top);
          if (bestMatch == null || topScore > bestScore) {
            bestMatch = top;
            bestScore = topScore;
          }
          return true;
        } catch (e) {
          lastSearchError = e;
          debugPrint('Search candidate "$cleanQuery" failed: $e');
          if (CloudflareHelper.isCloudflareError(e)) {
            cloudflareError = e;
            return false;
          }
          return true;
        }
      }

      if (bestMatch == null) {
        // Phase 1: Preferred / English title
        final mainName = mediaData.mainName();
        var shouldContinue = await searchCandidate(mainName);

        // Phase 2: Romaji title if different and not yet exact
        final romajiName = mediaData.nameRomaji;
        if (shouldContinue &&
            (bestMatch == null || bestScore < 0.95) &&
            romajiName.isNotEmpty &&
            romajiName != mainName) {
          shouldContinue = await searchCandidate(romajiName);
        }

        // Phase 3: Stripped / simplified title (drops subtitle/tags)
        if (shouldContinue && (bestMatch == null || bestScore < 0.85)) {
          final strippedMain = MediaNameAdapter.stripSubtitle(mainName);
          if (strippedMain.isNotEmpty &&
              strippedMain != mainName &&
              strippedMain != romajiName) {
            shouldContinue = await searchCandidate(strippedMain);
          }
          if (shouldContinue &&
              (bestMatch == null || bestScore < 0.85) &&
              romajiName.isNotEmpty) {
            final strippedRomaji = MediaNameAdapter.stripSubtitle(romajiName);
            if (strippedRomaji.isNotEmpty &&
                strippedRomaji != romajiName &&
                strippedRomaji != strippedMain &&
                strippedRomaji != mainName) {
              shouldContinue = await searchCandidate(strippedRomaji);
            }
          }
        }

        // Phase 4: Synonyms (up to first 4 non-empty unique entries)
        if (shouldContinue && (bestMatch == null || bestScore < 0.80)) {
          int tried = 0;
          for (final rawSynonym in mediaData.synonyms) {
            final synonym = rawSynonym.trim();
            if (synonym.isEmpty ||
                synonym == mainName ||
                synonym == romajiName) {
              continue;
            }
            shouldContinue = await searchCandidate(synonym);
            tried++;
            if (!shouldContinue || bestScore >= 0.92 || tried >= 4) {
              break;
            }
          }
        }

        // Phase 5: Heavy-normalized alphanumeric queries for strict site engines
        if (shouldContinue && (bestMatch == null || bestScore < 0.72)) {
          final heavyMain = MediaNameAdapter.heavyNormalizeQuery(mainName);
          if (heavyMain.isNotEmpty) {
            shouldContinue = await searchCandidate(heavyMain);
          }
          if (shouldContinue &&
              (bestMatch == null || bestScore < 0.80) &&
              romajiName.isNotEmpty) {
            final heavyRomaji = MediaNameAdapter.heavyNormalizeQuery(romajiName);
            if (heavyRomaji.isNotEmpty && heavyRomaji != heavyMain) {
              shouldContinue = await searchCandidate(heavyRomaji);
            }
          }
        }
      }

      if (isStale()) return;
      final response = (bestMatch != null && bestScore >= 0.38) ? bestMatch : null;
      if (response != null) {
        error.value = null;
        _saveShowResponse(mediaData, response, source);
        selectedMedia.value = response;
        onFinish?.call(response);
      } else if (cloudflareError != null) {
        status.value = "Cloudflare verification required";
        error.value = ParserError(
          ErrorType.Cloudflare,
          cloudflareError.toString(),
          challengeUrl: CloudflareHelper.extractChallengeUrl(
            cloudflareError,
            baseUrl: source.baseUrl,
          ),
        );
        onFinish?.call(null);
      } else if (lastSearchError != null) {
        status.value = "Search failed";
        error.value = ParserError(
          ErrorType.Error,
          lastSearchError.toString(),
        );
        onFinish?.call(null);
      } else {
        status.value = "Nothing Found";
        error.value = ParserError(
          ErrorType.NotFound,
          "No matching media found",
        );
        onFinish?.call(response);
      }
    } catch (e, c) {
      if (isStale()) return;
      if (CloudflareHelper.isCloudflareError(e)) {
        status.value = "Cloudflare verification required";
        error.value = ParserError(
          ErrorType.Cloudflare,
          e.toString(),
          challengeUrl: CloudflareHelper.extractChallengeUrl(
            e,
            baseUrl: source.baseUrl,
          ),
        );
      } else {
        status.value = "Error during search";
        error.value = ParserError(ErrorType.Error, e.toString());
      }
      debugPrint("Error during search: $e \n$c");
      onFinish?.call(null);
    }
  }

  static String responseCacheKey(
    Source source,
    int mediaId, {
    bool isSimkl = false,
  }) =>
      "${isSimkl ? 'simkl_' : ''}${source.managerId ?? source.runtimeType}_${source.id ?? source.name}_${mediaId}_source";

  static String legacyResponseCacheKey(Source source, int mediaId) =>
      "${source.name}_${mediaId}_source";

  ShowResponse? _loadShowResponse(Source source, Media mediaData) {
    final key = responseCacheKey(
      source,
      mediaData.id,
      isSimkl: mediaData.simkl,
    );
    final current = loadCustomData<ShowResponse?>(key);
    if (current != null) return current;

    if (!mediaData.simkl) {
      final legacyKey = legacyResponseCacheKey(source, mediaData.id);
      if (legacyKey != key) {
        final legacy = loadCustomData<ShowResponse?>(legacyKey);
        if (legacy != null) {
          saveCustomData<ShowResponse>(key, legacy);
          removeCustomData(legacyKey);
          final legacyMemo = loadCustomData<String>('${legacyKey}_memo');
          if (legacyMemo != null && legacyMemo.isNotEmpty) {
            saveCustomData<String>('${key}_memo', legacyMemo);
            removeCustomData('${legacyKey}_memo');
          }
          return legacy;
        }
      }
    }
    return null;
  }

  String? _loadShowMemo(Source source, Media mediaData) {
    final key = responseCacheKey(
      source,
      mediaData.id,
      isSimkl: mediaData.simkl,
    );
    return loadCustomData<String>('${key}_memo');
  }

  void _saveShowResponse(
    Media mediaData,
    DMedia response,
    Source source, {
    bool selected = false,
  }) {
    final prefix = Get.context != null
        ? (selected ? getString.selected : getString.found)
        : (selected ? 'Selected' : 'Found');
    status.value = "$prefix : ${response.title}";
    var show = ShowResponse(
      name: response.title,
      link: response.url,
      coverUrl: response.cover,
    );
    final key = responseCacheKey(
      source,
      mediaData.id,
      isSimkl: mediaData.simkl,
    );
    saveCustomData<ShowResponse>(key, show);
    final memo = response.memo;
    if (memo != null && memo.isNotEmpty) {
      saveCustomData<String>('${key}_memo', memo);
    } else {
      removeCustomData('${key}_memo');
    }
  }

  void clearResponseCache(
    Source source,
    Media mediaData, {
    bool bypassDirectSync = false,
  }) {
    advanceSearchGeneration();
    _currentOperation?.cancel();

    final key = responseCacheKey(
      source,
      mediaData.id,
      isSimkl: mediaData.simkl,
    );
    final legacyKey = legacyResponseCacheKey(source, mediaData.id);
    removeCustomData<ShowResponse>(key);
    removeCustomData<String>('${key}_memo');
    if (!mediaData.simkl) {
      removeCustomData<ShowResponse>(legacyKey);
      removeCustomData<String>('${legacyKey}_memo');
    }

    clearVideoCacheForSource(source);

    final methods = source.methods;
    if (methods is MangayomiSourceMethods) {
      invalidateExtensionService(source.id);
    } else if (methods is LnReaderSourceMethods) {
      LnReaderSourceMethods.invalidate(source.id);
    }
    if (mediaData.simkl) {
      ApiCacheManager.instance.invalidatePrefix('simkl_episodes_${mediaData.id}');
    }

    mediaData.anime?.episodes = null;
    mediaData.manga?.chapters = null;
    searchMedia(source, mediaData, bypassDirectSync: bypassDirectSync);
  }

  Future<void> retryAfterCloudflare(Media mediaData) async {
    final activeSource = source.value;
    if (activeSource == null) return;
    error.value = null;
    await searchMedia(activeSource, mediaData);
  }

  Future<void> wrongTitle(
    BuildContext context,
    Media mediaData,
    Function(DMedia)? onChange,
  ) async {
    final activeSource = source.value;
    if (activeSource == null) return;
    var dialog = WrongTitleDialog(
      source: activeSource,
      mediaData: mediaData,
      selectedMedia: selectedMedia,
      onChanged: (m) {
        _currentOperation?.cancel();
        _usedCachedShowResponse = false;
        error.value = null;
        selectedMedia.value = m;
        _saveShowResponse(mediaData, m, activeSource, selected: true);
        onChange?.call(m);
      },
    );
    showCustomBottomDialog(context, dialog);
  }
}

class ParserError {
  final ErrorType type;
  final String message;
  final String? challengeUrl;

  ParserError(this.type, this.message, {this.challengeUrl});
}

enum ErrorType { None, NotFound, NoResult, Error, Cloudflare }
