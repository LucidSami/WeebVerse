import 'package:weebverse/DataClass/Media.dart';
import 'package:flutter/material.dart';
import 'package:skeletonizer/skeletonizer.dart';

import '../../Widgets/CachedNetworkImage.dart';
import 'Widgets/MediaCountdownPill.dart';
import 'Widgets/MediaReleaseingIndicator.dart';
import 'Widgets/MediaScoreBadge.dart';

class MediaViewHolder extends StatelessWidget {
  final Media mediaInfo;
  final bool isLarge;
  final String tag;

  const MediaViewHolder({
    super.key,
    required this.mediaInfo,
    required this.tag,
    this.isLarge = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).colorScheme;
    final isSkeleton = Skeletonizer.of(context).enabled;

    return RepaintBoundary(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildCoverImage(context, isSkeleton),
          if (isLarge && mediaInfo.relation != null && !isSkeleton)
            _buildRelationRow(theme),
          const SizedBox(height: 8),
          _buildMediaTitle(isSkeleton),
          if (mediaInfo.minimal != true) ...[
            const SizedBox(height: 2),
            _buildProgressInfo(theme),
          ],
        ],
      ),
    );
  }

  Widget _buildCoverImage(BuildContext context, bool isSkeleton) {
    return Stack(
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(16.0),
          child: isSkeleton
              ? Container(
                  color: Colors.white12,
                  width: 108,
                  height: 160,
                )
              : Hero(
                  tag: tag,
                  child: cachedNetworkImage(
                    imageUrl: mediaInfo.cover ?? '',
                    fit: BoxFit.cover,
                    width: 108,
                    height: 160,
                    placeholder: (context, url) => Container(
                      color: Colors.white12,
                      width: 108,
                      height: 160,
                      child: const Center(
                        child: CircularProgressIndicator(),
                      ),
                    ),
                    errorWidget: (context, url, error) => Container(
                      color: Colors.white12,
                      width: 108,
                      height: 160,
                      child: const Icon(
                        Icons.error,
                        color: Colors.red,
                        size: 32,
                      ),
                    ),
                  ),
                ),
        ),
        if (mediaInfo.minimal != true) ...[
          if (mediaInfo.status == 'RELEASING') ReleasingIndicator(),
          if (mediaInfo.cameFromContinue == true || mediaInfo.cameFromHome == true)
            MediaCountdownPill(mediaInfo: mediaInfo),
          ScoreBadge(context, mediaInfo),
        ],
      ],
    );
  }

  Widget _buildRelationRow(ColorScheme theme) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            mediaInfo.anime != null
                ? Icons.movie_filter_rounded
                : Icons.import_contacts,
            size: 16,
            color: theme.onSurface.withValues(alpha: 0.58),
          ),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              mediaInfo.relation?.replaceAll("_", " ") ?? "",
              style: TextStyle(
                fontFamily: 'Poppins',
                fontSize: 12,
                fontWeight: FontWeight.w400,
                fontStyle: FontStyle.italic,
                color: theme.onSurface.withValues(alpha: 0.58),
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMediaTitle(bool isSkeleton) {
    return SizedBox(
      width: 108,
      child: Text(
        isSkeleton ? 'Loading title' : mediaInfo.userPreferredName,
        style: const TextStyle(
          fontFamily: 'Poppins',
          fontSize: 14,
          fontWeight: FontWeight.w400,
        ),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }

  Widget _buildProgressInfo(ColorScheme theme) {
    if (mediaInfo.simkl) {
      if (mediaInfo.isSimklMovie) {
        final watched = mediaInfo.userStatus == 'COMPLETED' ||
            (mediaInfo.userProgress ?? 0) >= 1;
        return Text(
          watched
              ? 'Watched'
              : (mediaInfo.runtimeMinutes != null &&
                      mediaInfo.runtimeMinutes! > 0)
                  ? '${mediaInfo.runtimeMinutes}m'
                  : 'Movie',
          style: TextStyle(
            fontFamily: 'Poppins',
            color: watched ? theme.secondary : Colors.grey,
            fontSize: 13,
            fontWeight: watched ? FontWeight.w600 : FontWeight.normal,
          ),
        );
      }

      final hasProgress =
          (mediaInfo.userProgress != null && mediaInfo.userProgress! > 0) ||
          mediaInfo.cameFromContinue == true;
      final totalEps = mediaInfo.anime?.totalEpisodes;
      final totalLabel = (totalEps != null && totalEps > 0) ? '$totalEps' : '~';
      return RichText(
        text: TextSpan(
          children: [
            if (hasProgress) ...[
              TextSpan(
                text: 'S${mediaInfo.userSeason ?? 1} E${mediaInfo.userProgress ?? 0}',
                style: TextStyle(
                  fontFamily: 'Poppins',
                  color: theme.secondary,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const TextSpan(
                text: ' | ',
                style: TextStyle(
                  fontFamily: 'Poppins',
                  color: Colors.grey,
                  fontSize: 13,
                ),
              ),
            ],
            TextSpan(
              text: totalLabel,
              style: const TextStyle(
                fontFamily: 'Poppins',
                color: Colors.grey,
                fontSize: 13,
              ),
            ),
          ],
        ),
      );
    }

    final bool showUserProgress =
        (mediaInfo.userProgress != null && mediaInfo.userProgress! > 0) ||
        mediaInfo.cameFromContinue == true;
    return RichText(
      text: TextSpan(
        children: [
          if (showUserProgress) ...[
            TextSpan(
              text: '${mediaInfo.userProgress ?? 0}',
              style: TextStyle(
                fontFamily: 'Poppins',
                color: theme.secondary,
                fontSize: 14,
              ),
            ),
            const TextSpan(
              text: ' | ',
              style: TextStyle(
                fontFamily: 'Poppins',
                color: Colors.grey,
                fontSize: 14,
              ),
            ),
          ],
          TextSpan(
            text: mediaInfo.anime == null
                ? mediaInfo.manga?.totalChapters != 0
                    ? "${mediaInfo.manga?.totalChapters ?? "~"}"
                    : "~"
                : formatMediaInfo(mediaInfo),
            style: const TextStyle(
              fontFamily: 'Poppins',
              color: Colors.grey,
              fontSize: 14,
            ),
          ),
        ],
      ),
    );
  }
}

String formatMediaInfo(Media media) {
  final nextAiringEpisode = media.anime?.nextAiringEpisode;
  final totalEpisodes = "${media.anime?.totalEpisodes ?? "~"}";
  return nextAiringEpisode != null && nextAiringEpisode > 0
      ? "$nextAiringEpisode | $totalEpisodes"
      : totalEpisodes;
}
