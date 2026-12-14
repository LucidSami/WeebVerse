import 'dart:math';

import 'package:weebverse/Adaptor/Charactes/Widgets/EntitySection.dart';
import 'package:weebverse/DataClass/SearchResults.dart';
import 'package:weebverse/Functions/Function.dart';
import 'package:weebverse/Screens/Detail/Tabs/Info/Widgets/GenreWidget.dart';
import 'package:weebverse/Screens/Search/SearchScreen.dart';
import 'package:weebverse/Theme/LanguageSwitcher.dart';
import 'package:weebverse/Services/MalScoreService.dart';
import 'package:weebverse/Widgets/CachedNetworkImage.dart';
import 'package:expandable_text/expandable_text.dart';
import 'package:flutter/material.dart';
import 'package:get/get_utils/src/extensions/context_extensions.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:provider/provider.dart';

import '../../../../../Adaptor/Media/Widgets/MediaSection.dart';
import '../../../../Adaptor/Media/Widgets/Chips.dart';
import '../../../../Adaptor/Media/Widgets/MediaCard.dart';
import '../../../../DataClass/Media.dart';
import '../../../../Services/MediaService.dart';
import '../../../../Services/ServiceSwitcher.dart';
import '../../MediaScreen.dart';
import '../../Widgets/Releasing.dart';
import '../../../Staff/StaffScreen.dart';
import 'Widgets/ReviewsWidget.dart';
import 'Widgets/WatchOrderWidget.dart';

class InfoPage extends StatefulWidget {
  final Media mediaData;

  const InfoPage({super.key, required this.mediaData});

  @override
  State<StatefulWidget> createState() => InfoPageState();
}

class InfoPageState extends State<InfoPage> {
  bool _showSpoilerTags = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).colorScheme;

    var service = MediaService.serviceForMedia(
      widget.mediaData,
      Provider.of<MediaServiceProvider>(context, listen: false).currentService,
    );
    if (service.data.query?.mediaDetails == null) {
      return service.notImplemented(widget.runtimeType.toString());
    }
    final horizontalPadding = context.isPhone ? 0.0 : 16.0;
    return Column(
      mainAxisAlignment: MainAxisAlignment.start,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ...releasingIn(widget.mediaData, context),
        _buildRankingsSection(theme),
        _buildWithPadding([..._buildInfoSections(), ..._buildNameSections()]),
        if (widget.mediaData.synonyms.isNotEmpty) ..._buildSynonyms(theme),
        if (widget.mediaData.genres.isNotEmpty)
          _buildWithPadding([
            GenreWidget(
              context,
              widget.mediaData.genres,
              widget.mediaData.anime != null
                  ? SearchType.ANIME
                  : SearchType.MANGA,
            ),
          ]),
        if (widget.mediaData.tags.isNotEmpty ||
            widget.mediaData.spoilerTags.isNotEmpty)
          ..._buildTags(theme),
        _buildTrailerSection(theme),
        _buildThemesSection(theme),
        _buildStatsSection(theme),
        _buildExternalLinksSection(theme),
        _buildFollowingUsersSection(theme),
        ..._buildPrequelSection(),
        const SizedBox(height: 12),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
          child: Column(
            spacing: 24,
            children: [
              if (widget.mediaData.anime != null && !widget.mediaData.simkl)
                WatchOrderWidget(media: widget.mediaData),
              if (widget.mediaData.relations?.isNotEmpty ?? false)
                MediaSection(
                  context: context,
                  type: 0,
                  title: getString.relations,
                  mediaList: widget.mediaData.relations,
                  isLarge: true,
                ),
              if (widget.mediaData.characters?.isNotEmpty ?? false)
                entitySection(
                  context: context,
                  type: EntityType.Character,
                  title: getString.characters,
                  list: widget.mediaData.characters,
                ),
              if (widget.mediaData.staff?.isNotEmpty ?? false)
                entitySection(
                  context: context,
                  type: EntityType.Staff,
                  title: getString.staff,
                  list: widget.mediaData.staff,
                ),
              if (!widget.mediaData.simkl)
                ReviewsWidget(mediaData: widget.mediaData),
              if (widget.mediaData.recommendations?.isNotEmpty ?? false) ...[
                MediaSection(
                  context: context,
                  type: 0,
                  title: getString.recommended,
                  mediaList: widget.mediaData.recommendations,
                ),
              ],
            ],
          ),
        ),

        const SizedBox(height: 64.0),
      ],
    );
  }

  Widget _buildWithPadding(List<Widget> widgets) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 8.0, horizontal: 24.0),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.start,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: widgets,
      ),
    );
  }

  String? _formatSimklScore(double? score, int? votes) {
    if (score == null || score <= 0) return null;
    final base = '${score.toStringAsFixed(1)} / 10';
    if (votes != null && votes > 0) {
      final compact = votes >= 1000
          ? '${(votes / 1000).toStringAsFixed(1)}k'
          : '$votes';
      return '$base ($compact votes)';
    }
    return base;
  }

  List<Widget> _buildInfoSections() {
    var mediaData = widget.mediaData;
    bool isAnime = mediaData.anime != null;

    String infoTotal = isAnime
        ? (mediaData.anime?.nextAiringEpisode != null &&
                mediaData.anime?.nextAiringEpisode != -1)
            ? "${mediaData.anime?.nextAiringEpisode} | ${mediaData.anime?.totalEpisodes ?? "~"}"
            : (mediaData.anime?.totalEpisodes ?? "~").toString()
        : (mediaData.manga?.totalChapters ?? "~").toString();

    return [
      if (mediaData.simkl) ...[
        _buildInfoRow(
          title: 'Simkl Score',
          value: _formatSimklScore(mediaData.simklScore, mediaData.simklVotes) ??
              ((mediaData.meanScore != null && mediaData.meanScore! > 0)
                  ? '${(mediaData.meanScore! / 10).toStringAsFixed(1)} / 10'
                  : 'N/A'),
        ),
        _buildInfoRow(
          title: 'IMDb Score',
          value: _formatSimklScore(mediaData.imdbScore, mediaData.imdbVotes),
        ),
        if (mediaData.malScore != null && mediaData.malScore! > 0)
          _buildInfoRow(
            title: 'MAL Score',
            value: '${mediaData.malScore!.toStringAsFixed(1)} / 10',
          ),
        _buildInfoRow(
          title: 'Certification',
          value: mediaData.certification,
        ),
        if (!mediaData.isSimklMovie &&
            mediaData.totalSeasons != null &&
            mediaData.totalSeasons! > 0)
          _buildInfoRow(
            title: 'Total Seasons',
            value: mediaData.totalSeasons.toString(),
          ),
        _buildInfoRow(
          title: 'Network',
          value: mediaData.network,
        ),
        _buildInfoRow(
          title: 'Director',
          value: mediaData.director,
        ),
      ] else if (mediaData.mal) ...[
        _buildInfoRow(
          title: 'MAL Score',
          value: (mediaData.malScore != null && mediaData.malScore! > 0)
              ? '${mediaData.malScore!.toStringAsFixed(1)} / 10'
              : (mediaData.meanScore != null && mediaData.meanScore! > 0)
                  ? '${(mediaData.meanScore! / 10).toStringAsFixed(1)} / 10'
                  : 'N/A',
        ),
        if ((mediaData.idMAL ?? mediaData.id) > 0) _buildAnilistScoreRow(mediaData),
      ] else ...[
        _buildInfoRow(
          title: 'AniList Score',
          value: (mediaData.meanScore != null && mediaData.meanScore! > 0)
              ? '${(mediaData.meanScore! / 10).toStringAsFixed(1)} / 10'
              : 'N/A',
        ),
        if (mediaData.idMAL != null) _buildMalScoreRow(mediaData),
      ],
      _buildInfoRow(
        title: getString.status,
        value: mediaData.status?.toString(),
      ),
      if (!mediaData.isSimklMovie)
        _buildInfoRow(
          title:
              "${getString.total} ${isAnime ? getString.totalEpisodes : getString.totalChapters}",
          value: infoTotal,
        ),
      _buildInfoRow(
        title: getString.averageDuration,
        value: _formatEpisodeDuration(
          mediaData.anime?.episodeDuration ?? mediaData.runtimeMinutes,
        ),
      ),
      _buildInfoRow(
        title: getString.format,
        value: mediaData.format?.toString().replaceAll("_", " "),
      ),
      _buildInfoRow(
        title: getString.source,
        value: mediaData.source?.toString().replaceAll("_", " "),
      ),
      _buildInfoRow(
        title: getString.studio,
        value: mediaData.anime?.mainStudio?.name,
        onClick: mediaData.anime?.mainStudio != null
            ? () {
                navigateToPage(
                  context,
                  StudioScreen(
                    studioId: mediaData.anime!.mainStudio!.id,
                    studioName: mediaData.anime!.mainStudio!.name ?? '',
                    siteUrl: mediaData.anime!.mainStudio!.siteUrl,
                  ),
                );
              }
            : null,
      ),
      if (mediaData.anime?.producers.isNotEmpty ?? false)
        _buildProducersRow(),
      _buildInfoRow(
        title: getString.author,
        value:
            mediaData.anime?.mediaAuthor?.name ??
            mediaData.manga?.mediaAuthor?.name,
        onClick: (mediaData.anime?.mediaAuthor ?? mediaData.manga?.mediaAuthor) !=
                null
            ? () {
                navigateToPage(
                  context,
                  StaffScreen(
                    staffInfo: (mediaData.anime?.mediaAuthor ??
                        mediaData.manga?.mediaAuthor)!,
                  ),
                );
              }
            : null,
      ),
      _buildInfoRow(
        title: getString.season,
        value: _formatSeason(
          mediaData.anime?.season,
          mediaData.anime?.seasonYear,
        ),
      ),
      _buildInfoRow(
        title: getString.startDate,
        value: mediaData.startDate?.getFormattedDate(),
      ),
      _buildInfoRow(
        title: getString.endDate,
        value: mediaData.endDate?.getFormattedDate() ?? "??",
      ),
      _buildInfoRow(
        title: getString.popularity,
        value: mediaData.popularity?.toString(),
      ),
      _buildInfoRow(
        title: getString.favorites,
        value: mediaData.favourites?.toString(),
      ),
    ];
  }

  List<Widget> _buildNameSections() {
    var mediaData = widget.mediaData;
    return [
      const SizedBox(height: 16.0),
      _buildTextSection(getString.nameRomaji, mediaData.nameRomaji),
      _buildTextSection(getString.name, mediaData.name?.toString()),
      _buildTextSection('Native Title', mediaData.nameNative),
      _buildDescriptionSection(getString.synopsis, mediaData.description),
    ];
  }

  List<Widget> _buildSynonyms(ColorScheme theme) => [
    Padding(
      padding: const EdgeInsets.symmetric(horizontal: 32.0),
      child: Text(
        getString.synonyms,
        style: TextStyle(
          fontSize: 15,
          fontFamily: 'Poppins',
          fontWeight: FontWeight.bold,
          color: theme.onSurface,
        ),
      ),
    ),
    const SizedBox(height: 16.0),
    ChipsWidget(chips: [..._generateSynonyms(widget.mediaData.synonyms)]),
  ];

  List<Widget> _buildTags(ColorScheme theme) => [
    Padding(
      padding: const EdgeInsets.symmetric(horizontal: 32.0),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            getString.tags,
            style: TextStyle(
              fontSize: 15,
              fontFamily: 'Poppins',
              fontWeight: FontWeight.bold,
              color: theme.onSurface,
            ),
          ),
          if (widget.mediaData.spoilerTags.isNotEmpty)
            TextButton.icon(
              onPressed: () =>
                  setState(() => _showSpoilerTags = !_showSpoilerTags),
              icon: Icon(
                _showSpoilerTags ? Icons.visibility_off : Icons.visibility,
                size: 16,
              ),
              label: Text(
                _showSpoilerTags
                    ? 'Hide Spoilers'
                    : 'Spoiler Tags (${widget.mediaData.spoilerTags.length})',
                style: const TextStyle(fontSize: 12),
              ),
            ),
        ],
      ),
    ),
    if (widget.mediaData.tags.isNotEmpty) ...[
      const SizedBox(height: 12.0),
      ChipsWidget(chips: [..._generateChips(widget.mediaData.tags)]),
    ],
    if (_showSpoilerTags && widget.mediaData.spoilerTags.isNotEmpty) ...[
      const SizedBox(height: 10.0),
      ChipsWidget(
        chips: [..._generateChips(widget.mediaData.spoilerTags, isSpoiler: true)],
      ),
    ],
  ];

  List<Widget> _buildPrequelSection() {
    var prequel = widget.mediaData.prequel;
    var sequel = widget.mediaData.sequel;
    final random = Random().nextInt(100000);
    final prequelTag = '${prequel?.id}$random';
    final sequelTag = '${sequel?.id}$random';
    return [
      const SizedBox(height: 24.0),
      Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          if (prequel != null)
            MediaCard(
              context,
              getString.prequel,
              prequel.banner ?? prequel.cover ?? 'https://bit.ly/31bsIHq',
              onTap: () =>
                  navigateToPage(context, MediaInfoPage(prequel, prequelTag)),
            ),
          if (sequel != null)
            MediaCard(
              context,
              getString.sequel,
              sequel.banner ?? sequel.cover ?? 'https://bit.ly/2ZGfcuG',
              onTap: () =>
                  navigateToPage(context, MediaInfoPage(sequel, sequelTag)),
            ),
        ],
      ),
    ];
  }

  Widget _buildInfoRow({
    required String title,
    String? value,
    VoidCallback? onClick,
  }) {
    if (value == null || value.isEmpty) {
      return Container();
    }

    final theme = Theme.of(context).colorScheme;
    bool isClickable = onClick != null;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4.0),
      child: Row(
        children: [
          Expanded(
            flex: 3,
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: theme.onSurface.withValues(alpha: 0.52),
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 2,
            child: GestureDetector(
              onTap: isClickable ? onClick : null,
              child: Text(
                value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.end,
                style: TextStyle(
                  fontFamily: 'Poppins',
                  color: isClickable ? theme.primary : theme.onSurface,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTextSection(String title, String? content) {
    if (content == null || content.isEmpty) return Container();
    var theme = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 8.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.start,
        children: [
          Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: theme.onSurface.withValues(alpha: 0.58),
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 4.0),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 32.0),
            child: GestureDetector(
              onTap: () => copyToClipboard(content),
              onLongPress: () => copyToClipboard(content),
              child: Text(
                content,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontFamily: 'Poppins',
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDescriptionSection(String title, String? content) {
    if (content == null || content.isEmpty) return Container();
    var theme = Theme.of(context).colorScheme;
    final document = html_parser.parse(content);
    final String markdownContent = document.body?.text ?? "";
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 16.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(
              fontSize: 15,
              fontFamily: 'Poppins',
              fontWeight: FontWeight.bold,
              color: theme.onSurface,
            ),
          ),
          const SizedBox(height: 8.0),
          ExpandableText(
            markdownContent,
            maxLines: 3,
            expandText: getString.expandText,
            collapseText: getString.collapseText,
          ),
        ],
      ),
    );
  }

  List<ChipData> _generateSynonyms(List<String> labels) {
    return labels.map((label) {
      return ChipData(label: label, action: () => copyToClipboard(label));
    }).toList();
  }

  List<ChipData> _generateChips(List<String> labels, {bool isSpoiler = false}) {
    var title = widget.mediaData.anime != null
        ? SearchType.ANIME
        : SearchType.MANGA;
    return labels.map((label) {
      final parts = label.split(" ");
      final tagName = parts.length > 2
          ? parts.sublist(0, parts.length - 2).join(" ")
          : label;
      return ChipData(
        label: label,
        isSelected: isSpoiler,
        action: () => navigateToPage(
          context,
          SearchScreen(
            title: title,
            forceSearch: true,
            args: SearchResults(
              type: title,
              sort: "POPULARITY_DESC",
              tags: [tagName],
            ),
          ),
        ),
      );
    }).toList();
  }

  Widget _buildProducersRow() {
    final theme = Theme.of(context).colorScheme;
    final producers = widget.mediaData.anime?.producers ?? const [];
    if (producers.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Producers',
            style: TextStyle(
              color: theme.onSurface.withValues(alpha: 0.52),
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: producers.map((studio) {
              return ActionChip(
                label: Text(
                  studio.name ?? 'Unknown',
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                ),
                visualDensity: VisualDensity.compact,
                onPressed: () => navigateToPage(
                  context,
                  StudioScreen(
                    studioId: studio.id,
                    studioName: studio.name ?? '',
                    siteUrl: studio.siteUrl,
                  ),
                ),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }

  Widget _buildRankingsSection(ColorScheme theme) {
    final rankings = (widget.mediaData.rankings ?? const [])
        .where((r) => r.rank != null)
        .toList();
    if (rankings.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(24.0, 12.0, 24.0, 4.0),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: rankings.map((ranking) {
          final isRated = ranking.type == 'RATED';
          final seasonYear = [
            if (ranking.season != null) ranking.season,
            if (ranking.year != null) '${ranking.year}',
          ].join(' ');
          final suffix = ranking.context ?? (isRated ? 'highest rated' : 'most popular');
          final label = seasonYear.isNotEmpty
              ? '#${ranking.rank} $suffix ($seasonYear)'
              : '#${ranking.rank} $suffix';
          return Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: theme.primaryContainer.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: theme.primary.withValues(alpha: 0.35),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  isRated ? Icons.emoji_events_rounded : Icons.favorite_rounded,
                  size: 15,
                  color: theme.primary,
                ),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    label,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: theme.onSurface,
                    ),
                  ),
                ),
              ],
            ),
          );
        }).toList(),
      ),
    );
  }

  String? _extractYoutubeId(String? trailerUrl) {
    if (trailerUrl == null || trailerUrl.trim().isEmpty) return null;
    final uri = Uri.tryParse(trailerUrl.trim());
    if (uri == null) return null;
    if (uri.queryParameters.containsKey('v')) {
      return uri.queryParameters['v'];
    }
    if (uri.pathSegments.isNotEmpty) {
      if (uri.host.contains('youtu.be')) {
        return uri.pathSegments.first;
      }
      final embedIndex = uri.pathSegments.indexOf('embed');
      if (embedIndex != -1 && embedIndex + 1 < uri.pathSegments.length) {
        return uri.pathSegments[embedIndex + 1];
      }
      return uri.pathSegments.last;
    }
    return null;
  }

  Widget _buildTrailerSection(ColorScheme theme) {
    final videoId = _extractYoutubeId(widget.mediaData.trailer);
    if (videoId == null || videoId.isEmpty) return const SizedBox.shrink();
    final thumbUrl = 'https://img.youtube.com/vi/$videoId/hqdefault.jpg';
    final watchUrl = 'https://www.youtube.com/watch?v=$videoId';

    return Padding(
      padding: const EdgeInsets.fromLTRB(24.0, 20.0, 24.0, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Trailer',
            style: TextStyle(
              fontSize: 16,
              fontFamily: 'Poppins',
              fontWeight: FontWeight.bold,
              color: theme.onSurface,
            ),
          ),
          const SizedBox(height: 10),
          GestureDetector(
            onTap: () => openLinkInBrowser(watchUrl),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: AspectRatio(
                aspectRatio: 16 / 9,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    cachedNetworkImage(
                      imageUrl: thumbUrl,
                      fit: BoxFit.cover,
                    ),
                    Container(
                      color: Colors.black.withValues(alpha: 0.3),
                    ),
                    Center(
                      child: Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: Colors.red.withValues(alpha: 0.9),
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(
                          Icons.play_arrow_rounded,
                          color: Colors.white,
                          size: 32,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildThemesSection(ColorScheme theme) {
    final ops = widget.mediaData.anime?.op ?? const [];
    final eds = widget.mediaData.anime?.ed ?? const [];
    if (ops.isEmpty && eds.isEmpty) return const SizedBox.shrink();

    Widget buildThemeList(String title, List<String> items) {
      return ExpansionTile(
        tilePadding: EdgeInsets.zero,
        title: Text(
          '$title (${items.length})',
          style: TextStyle(
            fontSize: 15,
            fontFamily: 'Poppins',
            fontWeight: FontWeight.bold,
            color: theme.onSurface,
          ),
        ),
        children: items.map((entry) {
          return ListTile(
            dense: true,
            contentPadding: const EdgeInsets.symmetric(horizontal: 4),
            leading: Icon(Icons.music_note_rounded, size: 18, color: theme.primary),
            title: Text(entry, style: const TextStyle(fontSize: 13)),
            trailing: const Icon(Icons.copy_rounded, size: 15),
            onTap: () => copyToClipboard(entry),
          );
        }).toList(),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(24.0, 16.0, 24.0, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (ops.isNotEmpty) buildThemeList('Opening Themes', ops),
          if (eds.isNotEmpty) buildThemeList('Ending Themes', eds),
        ],
      ),
    );
  }

  Widget _buildStatsSection(ColorScheme theme) {
    final stats = widget.mediaData.stats;
    final statuses = (stats?.statusDistribution ?? const [])
        .where((s) => (s.amount ?? 0) > 0)
        .toList();
    final scores = (stats?.scoreDistribution ?? const [])
        .where((s) => s.score != null && (s.amount ?? 0) > 0)
        .toList()
      ..sort((a, b) => (a.score ?? 0).compareTo(b.score ?? 0));

    if (statuses.isEmpty && scores.isEmpty) return const SizedBox.shrink();

    Color statusColor(String? status) {
      switch (status) {
        case 'CURRENT':
          return Colors.blue;
        case 'COMPLETED':
          return Colors.green;
        case 'PAUSED':
          return Colors.amber;
        case 'DROPPED':
          return Colors.red;
        case 'PLANNING':
          return Colors.purple;
        default:
          return theme.primary;
      }
    }

    final totalUsers = statuses.fold<int>(0, (sum, s) => sum + (s.amount ?? 0));
    final maxScoreAmount = scores.fold<int>(
      1,
      (m, s) => (s.amount ?? 0) > m ? (s.amount ?? 0) : m,
    );

    return Padding(
      padding: const EdgeInsets.fromLTRB(24.0, 20.0, 24.0, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (statuses.isNotEmpty) ...[
            Text(
              'Status Distribution',
              style: TextStyle(
                fontSize: 16,
                fontFamily: 'Poppins',
                fontWeight: FontWeight.bold,
                color: theme.onSurface,
              ),
            ),
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: SizedBox(
                height: 12,
                child: Row(
                  children: statuses.map((item) {
                    final flex = ((item.amount ?? 0) * 1000 ~/ max(totalUsers, 1))
                        .clamp(1, 1000);
                    return Expanded(
                      flex: flex,
                      child: Container(color: statusColor(item.status)),
                    );
                  }).toList(),
                ),
              ),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 12,
              runSpacing: 6,
              children: statuses.map((item) {
                return Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        color: statusColor(item.status),
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      '${(item.status ?? '').replaceAll('_', ' ')}: ${item.amount ?? 0}',
                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
                    ),
                  ],
                );
              }).toList(),
            ),
          ],
          if (scores.isNotEmpty) ...[
            if (statuses.isNotEmpty) const SizedBox(height: 20),
            Text(
              'Score Distribution',
              style: TextStyle(
                fontSize: 16,
                fontFamily: 'Poppins',
                fontWeight: FontWeight.bold,
                color: theme.onSurface,
              ),
            ),
            const SizedBox(height: 10),
            SizedBox(
              height: 110,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: scores.map((entry) {
                  final ratio = (entry.amount ?? 0) / maxScoreAmount;
                  return Expanded(
                    child: Tooltip(
                      message: '${entry.score}: ${entry.amount}',
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 2),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            Flexible(
                              child: FractionallySizedBox(
                                heightFactor: ratio.clamp(0.08, 1.0),
                                child: Container(
                                  decoration: BoxDecoration(
                                    color: theme.primary.withValues(alpha: 0.8),
                                    borderRadius: const BorderRadius.vertical(
                                      top: Radius.circular(4),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              '${entry.score}',
                              style: const TextStyle(fontSize: 10),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                }).toList(),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildExternalLinksSection(ColorScheme theme) {
    final links = (widget.mediaData.externalLinks ?? const [])
        .where((l) => l.url != null && l.url!.isNotEmpty)
        .toList();
    if (links.isEmpty) return const SizedBox.shrink();

    Color? parseHex(String? hex) {
      if (hex == null || hex.isEmpty) return null;
      final clean = hex.replaceFirst('#', '');
      if (clean.length != 6) return null;
      final value = int.tryParse('FF$clean', radix: 16);
      return value != null ? Color(value) : null;
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(24.0, 20.0, 24.0, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'External & Streaming Links',
            style: TextStyle(
              fontSize: 16,
              fontFamily: 'Poppins',
              fontWeight: FontWeight.bold,
              color: theme.onSurface,
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: links.map((link) {
              final accent = parseHex(link.color) ?? theme.primary;
              final label = (link.language != null && link.language!.isNotEmpty)
                  ? '${link.site} (${link.language})'
                  : link.site;
              return ActionChip(
                avatar: Icon(Icons.open_in_new_rounded, size: 15, color: accent),
                label: Text(
                  label,
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                ),
                side: BorderSide(color: accent.withValues(alpha: 0.45)),
                onPressed: () => openLinkInBrowser(link.url!),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }

  Widget _buildFollowingUsersSection(ColorScheme theme) {
    final users = widget.mediaData.users ?? const [];
    if (users.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(24.0, 20.0, 24.0, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Following',
            style: TextStyle(
              fontSize: 16,
              fontFamily: 'Poppins',
              fontWeight: FontWeight.bold,
              color: theme.onSurface,
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 82,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: users.length,
              separatorBuilder: (_, _) => const SizedBox(width: 10),
              itemBuilder: (context, index) {
                final u = users[index];
                final progressText = u.totalEpisodes != null
                    ? '${u.progress ?? 0}/${u.totalEpisodes}'
                    : '${u.progress ?? 0}';
                return Container(
                  width: 190,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: theme.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: theme.outlineVariant.withValues(alpha: 0.3),
                    ),
                  ),
                  child: Row(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(20),
                        child: SizedBox(
                          width: 40,
                          height: 40,
                          child: cachedNetworkImage(
                            imageUrl: u.pfp ?? '',
                            fit: BoxFit.cover,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              u.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 13,
                              ),
                            ),
                            Text(
                              '${u.status ?? ''} • $progressText',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11,
                                color: theme.onSurfaceVariant,
                              ),
                            ),
                            if ((u.score ?? 0) > 0)
                              Text(
                                'Score: ${u.score}',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: theme.primary,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMalScoreRow(Media mediaData) {
    final malId = mediaData.idMAL;
    if (malId == null || malId <= 0) return const SizedBox.shrink();
    final isAnime = mediaData.anime != null ||
        (mediaData.manga == null &&
            mediaData.format?.toLowerCase() != 'manga' &&
            mediaData.format?.toLowerCase() != 'novel' &&
            mediaData.format?.toLowerCase() != 'one_shot');

    // Trigger fetch if not cached (high priority for primary media)
    MalScoreService().fetchMalScore(malId, isAnime: isAnime, isPrimary: true);

    final theme = Theme.of(context).colorScheme;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4.0),
      child: Row(
        children: [
          Expanded(
            flex: 3,
            child: Text(
              'MAL Score',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: theme.onSurface.withValues(alpha: 0.52),
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 2,
            child: ValueListenableBuilder<double?>(
              valueListenable: MalScoreService().getScoreNotifier(
                malId,
                isAnime: isAnime,
                initialScore: mediaData.malScore,
              ),
              builder: (context, malScore, _) {
                final display = (malScore != null && malScore > 0)
                    ? '${malScore.toStringAsFixed(1)} / 10'
                    : (malScore == -1.0)
                        ? 'N/A'
                        : '...';
                return Text(
                  display,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.end,
                  style: TextStyle(
                    fontFamily: 'Poppins',
                    color: theme.onSurface,
                    fontWeight: FontWeight.bold,
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAnilistScoreRow(Media mediaData) {
    final malId = mediaData.idMAL ?? mediaData.id;
    if (malId <= 0) return const SizedBox.shrink();
    final isAnime = mediaData.anime != null ||
        (mediaData.manga == null &&
            mediaData.format?.toLowerCase() != 'manga' &&
            mediaData.format?.toLowerCase() != 'novel' &&
            mediaData.format?.toLowerCase() != 'one_shot');

    // Trigger batch fetch if not cached (promoted priority for primary media)
    MalScoreService().fetchAnilistScore(malId, isAnime: isAnime, isPrimary: true);

    final theme = Theme.of(context).colorScheme;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4.0),
      child: Row(
        children: [
          Expanded(
            flex: 3,
            child: Text(
              'AniList Score',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: theme.onSurface.withValues(alpha: 0.52),
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 2,
            child: ValueListenableBuilder<double?>(
              valueListenable: MalScoreService().getAnilistScoreNotifier(
                malId,
                isAnime: isAnime,
              ),
              builder: (context, anilistScore, _) {
                final display = (anilistScore != null && anilistScore > 0)
                    ? '${anilistScore.toStringAsFixed(1)} / 10'
                    : (anilistScore == -1.0)
                        ? 'N/A'
                        : '...';
                return Text(
                  display,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.end,
                  style: TextStyle(
                    fontFamily: 'Poppins',
                    color: theme.onSurface,
                    fontWeight: FontWeight.bold,
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  String? _formatSeason(String? season, int? year) {
    if (season == null || year == null) return null;
    return "$season $year";
  }

  String _formatEpisodeDuration(int? episodeDuration) {
    if (episodeDuration == null) return '';

    final hours = episodeDuration ~/ 60;
    final minutes = episodeDuration % 60;

    final formattedDuration = StringBuffer();

    if (hours > 0) {
      formattedDuration.write('$hours hour');
      if (hours > 1) formattedDuration.write('s');
    }

    if (minutes > 0) {
      if (hours > 0) formattedDuration.write(', ');
      formattedDuration.write('$minutes min');
      if (minutes > 1) formattedDuration.write('s');
    }

    return formattedDuration.toString();
  }
}
