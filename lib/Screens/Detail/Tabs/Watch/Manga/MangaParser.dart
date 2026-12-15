import 'package:weebverse_extension_bridge/weebverse_extension_bridge.dart';
import 'package:flutter/cupertino.dart';
import 'package:get/get_rx/src/rx_types/rx_types.dart';

import '../../../../../DataClass/Media.dart';
import '../../../../../Preferences/IsarDataClasses/MediaSettings/MediaSettings.dart';
import '../BaseParser.dart';
import '../Functions/CloudflareHelper.dart';
import 'Widget/MangaCompactSettings.dart';

import '../Functions/ChapterOrdering.dart';

class MangaParser extends BaseParser {
  var unModifiedChapterList = Rxn<List<DEpisode>>(null);
  var chapterList = Rxn<List<DEpisode>>(null);
  var dataLoaded = false.obs;
  Media? currentMedia;

  void init(Media mediaData) async {
    currentMedia = mediaData;
    viewType.value = mediaData.settings.viewType;
    reversed.value = mediaData.settings.isReverse;
  }

  var viewType = 0.obs;
  var reversed = false.obs;

  void settingsDialog(BuildContext context, Media media) =>
      MangaCompactSettings(
        context,
        media,
        source.value,
        scanlator.value,
        toggledScanlators.value,
        (s, t) {
          viewType.value = s.viewType;
          reversed.value = s.isReverse;
          toggledScanlators.value = t;
          if (unModifiedChapterList.value != null) {
            chapterList.value = unModifiedChapterList.value!.where((element) {
              final scanlator = element.scanlator;
              if (scanlator == null) return true;
              final index = this.scanlator.value?.indexOf(scanlator) ?? -1;
              if (index < 0) return false;
              final toggled = toggledScanlators.value;
              if (toggled == null || index >= toggled.length) return true;
              return toggled[index];
            }).toList();
          }
          MediaSettings.saveMediaSettings(
            media
              ..settings.viewType = s.viewType
              ..settings.isReverse = s.isReverse,
          );
        },
      ).showDialog();

  @override
  Future<void> wrongTitle(context, mediaData, onChange) async {
    final activeSource = source.value;
    if (activeSource == null) return;
    super.wrongTitle(context, mediaData, (m) {
      unModifiedChapterList.value = null;
      chapterList.value = null;
      scanlator.value = null;
      toggledScanlators.value = null;
      getChapter(m, source.value ?? activeSource);
      onChange?.call(m);
    });
  }

  @override
  void clearMediaContent() {
    super.clearMediaContent();
    unModifiedChapterList.value = null;
    chapterList.value = null;
    scanlator.value = null;
    toggledScanlators.value = null;
    dataLoaded.value = false;
  }

  @override
  Future<void> searchMedia(
    Source source,
    Media mediaData, {
    Function(DMedia? response)? onFinish,
    bool bypassDirectSync = false,
  }) async {
    currentMedia = mediaData;
    clearMediaContent();
    await super.searchMedia(
      source,
      mediaData,
      bypassDirectSync: bypassDirectSync,
      onFinish: (r) => getChapter(r, source),
    );
  }

  @override
  Future<void> retryAfterCloudflare(Media mediaData) async {
    final activeSource = source.value;
    if (activeSource == null) return;
    currentMedia = mediaData;
    error.value = null;
    final matched = selectedMedia.value;
    if (matched != null && matched.url != null) {
      chapterList.value = null;
      getChapter(matched, activeSource);
    } else {
      await searchMedia(activeSource, mediaData);
    }
  }

  void getChapter(DMedia? media, Source source) async {
    final gen = searchGeneration;
    if (media == null || media.url == null) {
      chapterList.value = <DEpisode>[];
      error.value ??= ParserError(ErrorType.NotFound, "Media or URL is missing");
      return;
    }
    final wasCachedMatch = usedCachedShowResponse;

    DMedia? m;
    try {
      m = await source.methods.getDetail(media);
    } catch (e, c) {
      if (gen != searchGeneration) return;
      Object detailErr = e;
      if (!CloudflareHelper.isCloudflareError(e) &&
          media.url != null &&
          !media.url!.startsWith('http://') &&
          !media.url!.startsWith('https://') &&
          !media.url!.startsWith('/')) {
        try {
          final fixedMedia = DMedia(
            title: media.title,
            cover: media.cover,
            url: '/${media.url}',
            author: media.author,
            artist: media.artist,
            description: media.description,
            genre: media.genre,
            memo: media.memo,
          );
          m = await source.methods.getDetail(fixedMedia);
        } catch (e2) {
          detailErr = e2;
        }
      }
      if (gen != searchGeneration) return;
      if (m == null) {
        if (CloudflareHelper.isCloudflareError(detailErr)) {
          error.value = ParserError(
            ErrorType.Cloudflare,
            detailErr.toString(),
            challengeUrl: CloudflareHelper.extractChallengeUrl(
              detailErr,
              fallbackUrl: media.url,
              baseUrl: source.baseUrl,
            ),
          );
          chapterList.value = <DEpisode>[];
          return;
        }
        if (wasCachedMatch && currentMedia != null) {
          debugPrint(
            'getDetail failed for cached manga/novel match; clearing stale ShowResponse and re-searching',
          );
          clearResponseCache(source, currentMedia!);
          return;
        }
        debugPrint("$detailErr\n$c");
        error.value = ParserError(ErrorType.NoResult, detailErr.toString());
        chapterList.value = <DEpisode>[];
        return;
      }
    }

    if (gen != searchGeneration) return;
    error.value = null;
    dataLoaded.value = true;

    if (m.episodes == null || m.episodes!.isEmpty) {
      if (wasCachedMatch && currentMedia != null) {
        debugPrint(
          'Empty chapters for cached match; clearing stale ShowResponse and re-searching',
        );
        clearResponseCache(source, currentMedia!);
        return;
      }
      chapterList.value = <DEpisode>[];
      error.value = ParserError(ErrorType.NoResult, "No chapters available");
      return;
    }

    // Dedup, orient oldest -> newest (without re-sorting the source order)
    // and repair numbering so chunks / progress / navigation are accurate.
    final episodes = ChapterOrdering.normalize(
      List<DEpisode>.from(m.episodes!),
      mediaTitle: m.title ?? media.title ?? '',
    );

    chapterList.value = episodes;
    unModifiedChapterList.value = chapterList.value;

    var uniqueScanlators = {
      for (var element in chapterList.value!)
        if (element.scanlator != null && element.scanlator!.trim().isNotEmpty)
          element.scanlator!.trim(),
    };

    scanlator.value = uniqueScanlators.toList();
    toggledScanlators.value = List<bool>.filled(uniqueScanlators.length, true);

    error.value = null;
  }
}
