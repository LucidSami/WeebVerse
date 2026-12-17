import 'package:weebverse/Theme/ThemeProvider.dart';
import 'package:weebverse/Widgets/CachedNetworkImage.dart';
import 'package:weebverse_extension_bridge/weebverse_extension_bridge.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../DataClass/Media.dart';
import '../../Theme/Colors.dart';
import 'Widget/HandleProgress.dart';

class EpisodeCardView extends StatelessWidget {
  final DEpisode episode;
  final Media mediaData;
  final bool isWatched;

  EpisodeCardView({
    super.key,
    required this.episode,
    required this.mediaData,
  }) : isWatched = mediaData.isEpisodeWatched(episode);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).colorScheme;

    Color cardColor = isWatched
        ? theme.surface.withOpacity(0.5)
        : theme.surfaceContainerHighest;

    return Card(
      margin: const EdgeInsets.all(8),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
      ),
      clipBehavior: Clip.antiAlias,
      elevation: 4,
      color: cardColor,
      child: Stack(
        alignment: Alignment.bottomCenter,
        children: [
          _buildBackgroundImage(context),
          _buildEpisodeInfo(context),
          if (isWatched) _buildWatchedOverlay(context),
          if (isWatched) _buildWatchedIcon(context),
          if (episode.filler ?? false) _fillerColor(context),
          _buildNumber(context),
          handleProgress(
            context: context,
            mediaId: mediaData.id,
            ep: mediaData.episodeProgressKey(episode),
            width: double.infinity,
          )
        ],
      ),
    );
  }

  Widget _fillerColor(BuildContext context) {
    final themeManager = Provider.of<ThemeNotifier>(context);
    final isDark = themeManager.isDarkMode;
    return Positioned(
      child: Container(
        color: isDark ? fillerDark : fillerLight,
      ),
    );
  }

  Widget _buildNumber(BuildContext context) {
    var theme = Theme.of(context).colorScheme;
    return Align(
      alignment: Alignment.bottomRight,
      child: Transform.translate(
        offset: const Offset(0, 6),
        child: Padding(
          padding: const EdgeInsets.only(right: 8, bottom: 0),
          child: Text(
            episode.episodeNumber.toString(),
            style: TextStyle(
                fontFamily: 'Poppins',
                fontWeight: FontWeight.bold,
                color: theme.onSurface.withOpacity(0.6),
                fontSize: 42),
          ),
        ),
      ),
    );
  }

  Widget _buildBackgroundImage(BuildContext context) {
    final theme = Theme.of(context).colorScheme;
    return ClipRRect(
      borderRadius: BorderRadius.circular(16),
      child: cachedNetworkImage(
        width: double.infinity,
        height: 120,
        imageUrl: episode.thumbnail ?? '',
        fit: BoxFit.cover,
        placeholder: (context, url) => Container(
          color: Colors.white12,
          width: 180,
          height: 120,
          child: const Center(
            child: SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(strokeWidth: 2.0),
            ),
          ),
        ),
        errorWidget: (context, url, error) => Container(
          color: theme.surfaceContainerLowest,
          width: double.infinity,
          height: 120,
          child: Center(
            child: Icon(
              Icons.movie_outlined,
              color: theme.onSurface.withOpacity(0.3),
              size: 36,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildEpisodeInfo(BuildContext context) {
    final formattedRating = DEpisode.formatRating(episode.rating);
    final hasRating = formattedRating != null;
    return Align(
      alignment: Alignment.topLeft,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (episode.name != null)
              Text(
                episode.name!,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontFamily: 'Poppins',
                  fontWeight: FontWeight.bold,
                  color: Colors.white,
                ),
              ),
            if (hasRating) ...[
              const SizedBox(height: 4),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.star_rounded, size: 14, color: Colors.amber),
                  const SizedBox(width: 2),
                  Flexible(
                    child: Text(
                      formattedRating,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontFamily: 'Poppins',
                        fontWeight: FontWeight.bold,
                        fontSize: 11,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildWatchedOverlay(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.black.withOpacity(0.55),
        borderRadius: BorderRadius.circular(16),
      ),
    );
  }

  Widget _buildWatchedIcon(BuildContext context) {
    return Align(
      alignment: Alignment.bottomLeft,
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Icon(
          Icons.remove_red_eye,
          color: Theme.of(context).colorScheme.onBackground,
        ),
      ),
    );
  }
}
