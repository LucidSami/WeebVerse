import 'dart:async';
import 'package:weebverse/Theme/LanguageSwitcher.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';

import '../../DataClass/Media.dart';
import '../../Services/MediaService.dart';
import '../../Services/ServiceSwitcher.dart';

class MediaPageViewModel extends GetxController {
  var dataLoaded = false.obs;

  Media? cacheMediaData;
  Future<Media>? _inFlightDetailsRequest;

  Future<Media> getMediaDetails(Media media, BuildContext context, {bool force = false}) async {
    if (cacheMediaData != null && !force) {
      return cacheMediaData!;
    }
    if (_inFlightDetailsRequest != null && !force) {
      return _inFlightDetailsRequest!;
    }

    final completer = Completer<Media>();
    _inFlightDetailsRequest = completer.future;

    try {
      final activeService = Provider.of<MediaServiceProvider>(context, listen: false).currentService;
      final service = MediaService.serviceForMedia(media, activeService);
      final result = (await service.data.query!.mediaDetails(media, force: force)) ?? media;
      cacheMediaData = result;
      dataLoaded.value = true;
      completer.complete(result);
      return result;
    } catch (e, s) {
      completer.completeError(e, s);
      rethrow;
    } finally {
      _inFlightDetailsRequest = null;
    }
  }

  List<TextSpan> buildMediaDetailsSpans(Media mediaData, BuildContext context) {
    final List<TextSpan> spans = [];
    var theme = Theme.of(context).colorScheme;
    if (mediaData.simkl) {
      if (mediaData.isSimklMovie) {
        final watched = mediaData.userStatus == 'COMPLETED' ||
            (mediaData.userProgress ?? 0) >= 1;
        spans.add(TextSpan(
          text: watched ? 'Watched' : 'Movie',
          style: TextStyle(
            fontWeight: FontWeight.bold,
            color: watched ? theme.secondary : theme.onSurface,
          ),
        ));
        if (mediaData.runtimeMinutes != null && mediaData.runtimeMinutes! > 0) {
          spans.add(TextSpan(text: '  •  ${mediaData.runtimeMinutes}m'));
        }
        if (mediaData.certification != null &&
            mediaData.certification!.isNotEmpty) {
          spans.add(TextSpan(text: '  •  ${mediaData.certification}'));
        }
        return spans;
      }

      if (mediaData.userStatus != null) {
        spans.add(TextSpan(
          text: 'S${mediaData.userSeason ?? 1} E${mediaData.userProgress ?? 0}',
          style: TextStyle(
            fontWeight: FontWeight.bold,
            color: theme.secondary,
          ),
        ));
        spans.add(TextSpan(text: ' ${getString.outOf} '));
      } else {
        spans.add(TextSpan(text: '${getString.totalOf} '));
      }
      final eps = mediaData.anime?.totalEpisodes;
      spans.add(TextSpan(
        text: (eps != null && eps > 0) ? '$eps' : '??',
        style: TextStyle(color: theme.onSurface, fontWeight: FontWeight.bold),
      ));
      if (mediaData.totalSeasons != null && mediaData.totalSeasons! > 0) {
        spans.add(TextSpan(text: '  •  ${mediaData.totalSeasons} Seasons'));
      }
      return spans;
    }

    if (mediaData.userStatus != null) {
      spans.add(TextSpan(
        text: mediaData.anime != null
            ? "${getString.watchStatus} "
            : "${getString.readStatus} ",
      ));
      spans.add(TextSpan(
        text: "${mediaData.userProgress ?? 0}",
        style: TextStyle(
          fontWeight: FontWeight.bold,
          color: theme.secondary,
        ),
      ));
      spans.add(TextSpan(text: " ${getString.outOf} "));
    } else {
      spans.add(TextSpan(text: "${getString.totalOf} "));
    }

    if (mediaData.anime != null) {
      if (mediaData.anime!.nextAiringEpisode != -1 &&
          mediaData.anime!.nextAiringEpisode != null) {
        spans.add(
          TextSpan(
            text: "${mediaData.anime!.nextAiringEpisode}",
            style: TextStyle(
              color: theme.onSurface,
              fontWeight: FontWeight.bold,
            ),
          ),
        );
        spans.add(const TextSpan(
          text: " / ",
        ));
      }
      if (mediaData.anime?.totalEpisodes != null &&
          mediaData.anime?.totalEpisodes != 0) {
        spans.add(TextSpan(
          text: "${mediaData.anime!.totalEpisodes}",
          style: TextStyle(color: theme.onSurface, fontWeight: FontWeight.bold),
        ));
      } else {
        spans.add(TextSpan(
          text: "??",
          style: TextStyle(color: theme.onSurface, fontWeight: FontWeight.bold),
        ));
      }
    } else {
      if (mediaData.manga?.totalChapters != null &&
          mediaData.manga?.totalChapters != 0) {
        spans.add(TextSpan(
          text: "${mediaData.manga!.totalChapters}",
          style: TextStyle(color: theme.onSurface, fontWeight: FontWeight.bold),
        ));
      } else {
        spans.add(TextSpan(
          text: "??",
          style: TextStyle(color: theme.onSurface, fontWeight: FontWeight.bold),
        ));
      }
    }
    return spans;
  }
}
