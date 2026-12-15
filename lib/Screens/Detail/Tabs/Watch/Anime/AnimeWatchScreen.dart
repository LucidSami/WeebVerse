import 'package:collection/collection.dart';
import 'package:weebverse/DataClass/Media.dart';
import 'package:weebverse/Screens/Detail/Tabs/Watch/BaseParser.dart';
import 'package:weebverse/Screens/Detail/Tabs/Watch/BaseWatchScreen.dart';
import 'package:weebverse_extension_bridge/weebverse_extension_bridge.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../../../Adaptor/Episode/EpisodeAdaptor.dart';
import '../../../../../Adaptor/Episode/Widget/HandleProgress.dart';
import '../../../../../Theme/LanguageSwitcher.dart';
import '../../../../../Widgets/CachedNetworkImage.dart';
import 'AnimeParser.dart';
import 'Widget/BuildChunkSelector.dart';
import 'Widget/ContinueCard.dart';

class AnimeWatchScreen extends StatefulWidget {
  final Media mediaData;

  const AnimeWatchScreen({super.key, required this.mediaData});

  @override
  AnimeWatchScreenState createState() => AnimeWatchScreenState();
}

class AnimeWatchScreenState extends BaseWatchScreen<AnimeWatchScreen> {
  late AnimeParser _viewModel;
  final RxInt _selectedChunkIndex = (-1).obs;
  Map<String, DEpisode>? _lastChunkedEpisodeMap;

  @override
  Media get mediaData => widget.mediaData;

  @override
  BaseParser get viewModel => _viewModel;

  @override
  void initState() {
    super.initState();
    final tag = '${widget.mediaData.simkl ? "simkl_" : ""}${widget.mediaData.id}';
    _viewModel = Get.put(AnimeParser(), tag: tag);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _viewModel.init(widget.mediaData);
    });
  }

  @override
  get widgetList => [_buildEpisodeList()];

  Widget _buildEpisodeList() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildTitle(),
        Obx(
          () {
            var episodeList = _viewModel.episodeList.value;
            if (episodeList == null) {
              return const Center(child: CircularProgressIndicator());
            }

            if (episodeList.isEmpty) {
              if (_viewModel.error.value?.type == ErrorType.Cloudflare) {
                return buildCloudflareErrorCard(context);
              }
              return Center(
                child: Text(
                  (_viewModel.error.value?.message ?? "No episodes found")
                      .split('\n')
                      .first,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurface,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              );
            }
            updateEpisodeDetails(episodeList);

            if (widget.mediaData.isSimklMovie) {
              return _buildMovieWatchCard(episodeList.values.first);
            }

            var (chunks, initChunkIndex) = buildChunks(
                context, episodeList, widget.mediaData.userProgress.toString());

            var selectedEpisode = widget.mediaData.isSimklShow
                ? episodeList.values.firstWhereOrNull(
                    (element) => !widget.mediaData.isEpisodeWatched(element),
                  )
                : episodeList.values.firstWhereOrNull(
                    (element) =>
                        element.episodeNumber ==
                        ((widget.mediaData.userProgress ?? 0) + 1).toString());

            if (!identical(_lastChunkedEpisodeMap, episodeList) ||
                _selectedChunkIndex.value < 0 ||
                _selectedChunkIndex.value >= chunks.length) {
              _lastChunkedEpisodeMap = episodeList;
              _selectedChunkIndex.value = initChunkIndex.value;
            }
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (widget.mediaData.isSimklShow &&
                    _viewModel.sortedSeasons.length > 1)
                  _buildSeasonBar(),
                ContinueCard(
                  mediaData: widget.mediaData,
                  episode: selectedEpisode,
                  source: _viewModel.source.value!,
                ),
                ChunkSelector(
                  context,
                  chunks,
                  _selectedChunkIndex,
                  _viewModel.reversed,
                ),
                Container(
                  margin: const EdgeInsets.symmetric(horizontal: 18),
                  child: Obx(() {
                    var reversed = _viewModel.reversed.value
                        ? chunks
                            .map((element) => element.reversed.toList())
                            .toList()
                        : chunks;
                    final safeIndex = _selectedChunkIndex.value
                        .clamp(0, reversed.isEmpty ? 0 : reversed.length - 1);
                    if (reversed.isEmpty) {
                      return const SizedBox.shrink();
                    }
                    return EpisodeAdaptor(
                      type: _viewModel.viewType.value,
                      source: _viewModel.source.value!,
                      episodeList: reversed[safeIndex],
                      mediaData: widget.mediaData,
                    );
                  }),
                )
              ],
            );
          },
        ),
      ],
    );
  }

  Widget _buildTitle() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 2),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: widget.mediaData.isSimklMovie
                ? const Text(
                    'Watch Movie',
                    style: TextStyle(
                      fontFamily: 'Poppins',
                      fontWeight: FontWeight.bold,
                      fontSize: 16,
                    ),
                    overflow: TextOverflow.ellipsis,
                    maxLines: 1,
                  )
                : Obx(
                    () => Text(
                      getString.episode(
                        _viewModel.episodeList.value?.length ?? 1,
                      ),
                      style: const TextStyle(
                        fontFamily: 'Poppins',
                        fontWeight: FontWeight.bold,
                        fontSize: 16,
                      ),
                      overflow: TextOverflow.ellipsis,
                      maxLines: 1,
                    ),
                  ),
          ),
          IconButton(
            onPressed: () => _viewModel.settingsDialog(context, mediaData),
            icon: Icon(
              Icons.menu_rounded,
              color: Theme.of(context).colorScheme.onSurface,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSeasonBar() {
    final theme = Theme.of(context).colorScheme;
    return Obx(() {
      final seasons = _viewModel.sortedSeasons;
      final current = _viewModel.selectedSeason.value;
      if (seasons.isEmpty) {
        return const SizedBox.shrink();
      }
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          decoration: BoxDecoration(
            color: theme.surfaceContainerHighest.withValues(alpha: 0.65),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              IconButton(
                tooltip: 'Previous Season',
                onPressed: _viewModel.hasPreviousSeason
                    ? () {
                        _selectedChunkIndex.value = -1;
                        _viewModel.previousSeason();
                      }
                    : null,
                icon: const Icon(Icons.chevron_left_rounded),
              ),
              DropdownButtonHideUnderline(
                child: DropdownButton<int>(
                  value: seasons.contains(current) ? current : seasons.first,
                  borderRadius: BorderRadius.circular(12),
                  style: TextStyle(
                    fontFamily: 'Poppins',
                    fontWeight: FontWeight.bold,
                    fontSize: 14,
                    color: theme.onSurface,
                  ),
                  items: seasons
                      .map(
                        (s) => DropdownMenuItem<int>(
                          value: s,
                          child: Text('Season $s'),
                        ),
                      )
                      .toList(),
                  onChanged: (val) {
                    if (val != null && val != current) {
                      _selectedChunkIndex.value = -1;
                      _viewModel.selectSeason(val);
                    }
                  },
                ),
              ),
              IconButton(
                tooltip: 'Next Season',
                onPressed: _viewModel.hasNextSeason
                    ? () {
                        _selectedChunkIndex.value = -1;
                        _viewModel.nextSeason();
                      }
                    : null,
                icon: const Icon(Icons.chevron_right_rounded),
              ),
            ],
          ),
        ),
      );
    });
  }

  Widget _buildMovieWatchCard(DEpisode movieEpisode) {
    final theme = Theme.of(context).colorScheme;
    final activeSource = _viewModel.source.value;
    final watched = widget.mediaData.isEpisodeWatched(movieEpisode);
    final runtime = movieEpisode.runTime ?? widget.mediaData.runtimeMinutes;
    final imageUrl =
        widget.mediaData.banner ??
        widget.mediaData.cover ??
        movieEpisode.thumbnail ??
        '';

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
      child: Card(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        clipBehavior: Clip.antiAlias,
        elevation: 6,
        child: InkWell(
          onTap: activeSource == null
              ? null
              : () => onEpisodeClick(
                    context,
                    movieEpisode,
                    activeSource,
                    widget.mediaData,
                    () {},
                  ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                height: 180,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (imageUrl.isNotEmpty)
                      cachedNetworkImage(
                        imageUrl: imageUrl,
                        fit: BoxFit.cover,
                      )
                    else
                      Container(color: theme.surfaceContainerHighest),
                    Container(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Colors.black.withValues(alpha: 0.2),
                            Colors.black.withValues(alpha: 0.78),
                          ],
                        ),
                      ),
                    ),
                    Center(
                      child: Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: theme.primary.withValues(alpha: 0.9),
                        ),
                        child: Icon(
                          Icons.play_arrow_rounded,
                          size: 38,
                          color: theme.onPrimary,
                        ),
                      ),
                    ),
                    Positioned(
                      left: 16,
                      right: 16,
                      bottom: 14,
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  widget.mediaData.mainName(),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontFamily: 'Poppins',
                                    fontWeight: FontWeight.bold,
                                    fontSize: 16,
                                    color: Colors.white,
                                  ),
                                ),
                                if (runtime != null && runtime > 0 ||
                                    widget.mediaData.certification != null)
                                  Text(
                                    [
                                      if (runtime != null && runtime > 0)
                                        '${runtime}m',
                                      if (widget.mediaData.certification !=
                                              null &&
                                          widget.mediaData.certification!
                                              .isNotEmpty)
                                        widget.mediaData.certification!,
                                    ].join(' • '),
                                    style: const TextStyle(
                                      fontFamily: 'Poppins',
                                      fontSize: 12,
                                      color: Colors.white70,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          if (watched)
                            const Padding(
                              padding: EdgeInsets.only(left: 8),
                              child: Icon(
                                Icons.check_circle_rounded,
                                color: Colors.greenAccent,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              handleProgress(
                context: context,
                mediaId: widget.mediaData.id,
                ep: widget.mediaData.episodeProgressKey(movieEpisode),
                width: double.infinity,
              ),
            ],
          ),
        ),
      ),
    );
  }

  void updateEpisodeDetails(Map<String, DEpisode> episodeList) {
    _viewModel.applyMetadataToEpisodes(episodeList, widget.mediaData);
  }
}
