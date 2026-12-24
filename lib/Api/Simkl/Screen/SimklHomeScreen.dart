import 'dart:math';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../Adaptor/Media/Widgets/MediaSection.dart';
import '../../../DataClass/Media.dart';
import '../../../DataClass/MediaSection.dart';
import '../../../Functions/Function.dart';
import '../../../Preferences/PrefManager.dart';
import '../../../Screens/MediaList/MediaListDetailScreen.dart';
import '../../../Services/ApiCacheManager.dart';
import '../../../Services/Screens/BaseHomeScreen.dart';
import '../../../main.dart';
import '../Simkl.dart';
import '../SimklQueries.dart';
import '../SimklSyncManager.dart';

class SimklHomeScreen extends BaseHomeScreen {
  final SimklController simkl;

  SimklHomeScreen(this.simkl);

  var watchingMovies = Rx<List<Media>?>(null);
  var watchingSeries = Rx<List<Media>?>(null);
  var plannedMovies = Rx<List<Media>?>(null);
  var plannedSeries = Rx<List<Media>?>(null);
  var trendingMovies = Rx<List<Media>?>(null);
  var trendingSeries = Rx<List<Media>?>(null);

  @override
  String get firstInfoString => 'Episodes Watched';

  @override
  String get secondInfoString => 'Movies Watched';

  @override
  String get firstListTitle => 'Movie List';

  @override
  String get secondListTitle => 'Series List';

  @override
  bool get paging => false;

  @override
  int get refreshID => RefreshId.Simkl.homePage;

  void _populate(Map<String, List<Media>> res) {
    watchingMovies.value = res['watchingMovies'] ?? const [];
    watchingSeries.value = res['watchingSeries'] ?? const [];
    plannedMovies.value = res['plannedMovies'] ?? const [];
    plannedSeries.value = res['plannedSeries'] ?? const [];
    trendingMovies.value = res['trendingMovies'] ?? const [];
    trendingSeries.value = res['trendingSeries'] ?? const [];

    String? pickCover(List<Media>? list) {
      if (list == null || list.isEmpty) return null;
      return (List.of(list)..shuffle(Random())).first.cover;
    }

    final movieCover =
        pickCover(watchingMovies.value) ?? pickCover(trendingMovies.value);
    final seriesCover =
        pickCover(watchingSeries.value) ?? pickCover(trendingSeries.value);
    final imgs = <String?>[
      movieCover ?? seriesCover,
      seriesCover ?? movieCover,
    ];
    listImages.value = imgs;
  }

  @override
  Future<void> loadAll({bool force = false}) async {
    if (!force && watchingMovies.value == null) {
      final cached = ApiCacheManager.instance
          .get<Map<String, dynamic>>(SimklQueries.homePageCacheKey);
      if (cached != null) {
        try {
          final decoded = MediaMapWrapper.fromJson(cached).mediaMap;
          for (final list in decoded.values) {
            for (final m in list) {
              SimklSyncManager.instance.applyToMedia(m);
            }
          }
          _populate(decoded);
        } catch (_) {}
      }
    }

    if (simkl.token.value.isNotEmpty) {
      simkl.query?.getUserData(force: force);
    }

    try {
      final res = await simkl.query?.initHomePage(force: force);
      if (res != null) {
        _populate(res);
      }
    } catch (e) {
      debugPrint('SimklHomeScreen loadAll error: $e');
      watchingMovies.value ??= const [];
      watchingSeries.value ??= const [];
      plannedMovies.value ??= const [];
      plannedSeries.value ??= const [];
      trendingMovies.value ??= const [];
      trendingSeries.value ??= const [];
    }
  }

  @override
  List<Widget> mediaContent(BuildContext context) {
    final mediaSections = [
      MediaSectionData(
        type: 0,
        title: 'Continue Watching Series',
        pairTitle: 'Continue Watching Series',
        list: watchingSeries.value,
        emptyIcon: Icons.tv_rounded,
        emptyMessage: 'No series in progress',
        emptyButtonText: 'Browse Series',
        emptyButtonOnPressed: () => navbar.onClick(2),
      ),
      MediaSectionData(
        type: 0,
        title: 'Continue Watching Movies',
        pairTitle: 'Continue Watching Movies',
        list: watchingMovies.value,
        emptyIcon: Icons.local_movies_rounded,
        emptyMessage: 'No movies in progress',
        emptyButtonText: 'Browse Movies',
        emptyButtonOnPressed: () => navbar.onClick(0),
      ),
      MediaSectionData(
        type: 0,
        title: 'Planned Series',
        pairTitle: 'Planned Series',
        list: plannedSeries.value,
        emptyIcon: Icons.tv_rounded,
        emptyMessage: 'No planned series yet',
        emptyButtonText: 'Browse Series',
        emptyButtonOnPressed: () => navbar.onClick(2),
      ),
      MediaSectionData(
        type: 0,
        title: 'Planned Movies',
        pairTitle: 'Planned Movies',
        list: plannedMovies.value,
        emptyIcon: Icons.local_movies_rounded,
        emptyMessage: 'No planned movies yet',
        emptyButtonText: 'Browse Movies',
        emptyButtonOnPressed: () => navbar.onClick(0),
      ),
      MediaSectionData(
        type: 0,
        title: 'Trending Movies',
        pairTitle: 'Trending Movies',
        list: trendingMovies.value,
      ),
      MediaSectionData(
        type: 0,
        title: 'Trending Series',
        pairTitle: 'Trending Series',
        list: trendingSeries.value,
      ),
    ];

    final homeLayoutMap = loadData(PrefName.simklHomeLayout);
    final sectionMap = {
      for (final s in mediaSections) s.pairTitle: s,
    };

    final widgets = homeLayoutMap.entries
        .where((e) => e.value == true)
        .map((e) => sectionMap[e.key])
        .whereType<MediaSectionData>()
        .map(
          (section) => MediaSection(
            context: context,
            type: section.type,
            title: section.title,
            mediaList: section.list,
            onTrailingIconTap: () {
              if (section.list?.isNotEmpty ?? false) {
                navigateToPage(
                  context,
                  MediaListDetailScreen(
                    title: section.title,
                    mediaList: section.list!,
                  ),
                );
              }
            },
            customNullListIndicator: buildNullIndicator(
              context,
              section.emptyIcon,
              section.emptyMessage,
              section.emptyButtonText,
              section.emptyButtonOnPressed,
            ),
          ),
        )
        .toList();

    return [
      LayoutBuilder(
        builder: (context, constraints) {
          const spacing = 16.0;
          final horizontalPadding = context.isPhone ? 0.0 : 16.0;
          final maxWidth = constraints.maxWidth - horizontalPadding;
          final columns = context.isPhone ? 1 : 2;
          final width = (maxWidth - ((columns - 1) * spacing)) / columns;
          final useColumnLayout = width < 480;

          final children = widgets
              .map((w) => SizedBox(width: useColumnLayout ? null : width, child: w))
              .toList();

          return Padding(
            padding: EdgeInsets.only(right: horizontalPadding),
            child: Column(
              children: [
                useColumnLayout
                    ? Column(
                        children: children
                            .map(
                              (c) => Padding(
                                padding: const EdgeInsets.only(bottom: spacing),
                                child: c,
                              ),
                            )
                            .toList(),
                      )
                    : Wrap(
                        spacing: spacing,
                        runSpacing: spacing,
                        children: children,
                      ),
                const SizedBox(height: 128),
              ],
            ),
          );
        },
      ),
    ];
  }
}
