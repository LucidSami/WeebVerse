import 'package:flutter/cupertino.dart';
import 'package:get/get.dart';

import '../../../Adaptor/Media/Widgets/Chips.dart';
import '../../../Adaptor/Media/Widgets/MediaCard.dart';
import '../../../Adaptor/Media/Widgets/MediaSection.dart';
import '../../../DataClass/Media.dart';
import '../../../DataClass/SearchResults.dart';
import '../../../Functions/Function.dart';
import '../../../Screens/Calendar/CalendarScreen.dart';
import '../../../Screens/MediaList/MediaListDetailScreen.dart';
import '../../../Services/ApiCacheManager.dart';
import '../../../Services/Screens/BaseAnimeScreen.dart';
import '../../../Widgets/GenrePickerSheet.dart';
import '../Simkl.dart';
import '../SimklQueries.dart';

class SimklMoviesScreen extends BaseAnimeScreen {
  final SimklController simkl;

  SimklMoviesScreen(this.simkl);

  int _heroReqId = 0;
  var popularMovies = Rxn<List<Media>>();
  var topRatedMovies = Rxn<List<Media>>();
  var actionMovies = Rxn<List<Media>>();

  @override
  int get refreshID => RefreshId.Simkl.animePage;

  @override
  List<ChipData> get trendingChips => [
        ChipData(
          label: 'Trending',
          isSelected: selectedTrendingSeason.value == 0,
          action: () => loadTrending(0),
        ),
        ChipData(
          label: 'Popular',
          isSelected: selectedTrendingSeason.value == 1,
          action: () => loadTrending(1),
        ),
        ChipData(
          label: 'Top Rated',
          isSelected: selectedTrendingSeason.value == 2,
          action: () => loadTrending(2),
        ),
      ];

  @override
  List<Widget> trendingCards(BuildContext context) => [
        MediaCard(
          context,
          'MOVIE GENRES',
          'https://simkl.in/fanart/11/11847746a49d56e9_mobile.jpg',
          onTap: () => showGenrePickerSheet(context, SearchType.MOVIES),
        ),
        MediaCard(
          context,
          'TV AIRING',
          'https://simkl.in/fanart/10/10762467c72f6212_mobile.jpg',
          onTap: () => navigateToPage(context, const CalendarScreen()),
        ),
      ];

  void _populateFromMap(Map<String, List<Media>> map) {
    if (map['trending']?.isNotEmpty ?? false) trending.value = map['trending'];
    if (map['popular']?.isNotEmpty ?? false) {
      popularMovies.value = map['popular'];
    }
    if (map['topRated']?.isNotEmpty ?? false) {
      topRatedMovies.value = map['topRated'];
    }
    if (map['action']?.isNotEmpty ?? false) {
      actionMovies.value = map['action'];
    }
  }

  @override
  Future<void> loadAll({bool force = false}) async {
    ++_heroReqId;
    selectedTrendingSeason.value = 0;
    if (force) {
      ApiCacheManager.instance.invalidatePrefix('simkl_movies_page');
    }
    if (!force && (popularMovies.value == null || popularMovies.value!.isEmpty)) {
      final cached = ApiCacheManager.instance
          .get<Map<String, dynamic>>(SimklQueries.moviesPageCacheKey);
      if (cached != null) {
        try {
          final map = MediaMapWrapper.fromJson(cached).mediaMap;
          if ((map['popular']?.isNotEmpty ?? false) &&
              (map['topRated']?.isNotEmpty ?? false)) {
            _populateFromMap(map);
          }
        } catch (_) {}
      }
    }

    if (popularMovies.value == null || popularMovies.value!.isEmpty) {
      trending.value = null;
      popularMovies.value = null;
      topRatedMovies.value = null;
      actionMovies.value = null;
    }
    page = 1;
    loadMore.value = true;
    canLoadMore.value = true;

    try {
      final res = await simkl.query?.getAnimeList(force: force);
      if (res != null) {
        _populateFromMap(res);
      }
      trending.value ??= [];
      popularMovies.value ??= [];
      topRatedMovies.value ??= [];
      actionMovies.value ??= [];
    } catch (e) {
      debugPrint('SimklMoviesScreen error: $e');
      trending.value ??= [];
      popularMovies.value ??= [];
      topRatedMovies.value ??= [];
      actionMovies.value ??= [];
    }
  }

  @override
  Future<void> loadTrending(int index) async {
    final safeIdx = index.clamp(0, 2);
    selectedTrendingSeason.value = safeIdx;
    final reqId = ++_heroReqId;
    trending.value = null;
    final filter = switch (safeIdx) {
      1 => 'POPULAR',
      2 => 'TOP_RATED',
      _ => 'TRENDING',
    };
    final items = await (simkl.query as SimklQueries?)
            ?.loadMoviesFilter(filter) ??
        const [];
    if (reqId == _heroReqId) {
      trending.value = items;
    }
  }

  @override
  Future<void>? loadNextPage() async {
    if (popularMovies.value == null || popularMovies.value!.isEmpty) {
      loadMore.value = true;
      return;
    }
    final nextPage = page + 1;
    final more = await (simkl.query as SimklQueries?)
        ?.loadMoviesFilter('POPULAR', page: nextPage);
    if (more != null && more.isNotEmpty) {
      page = nextPage;
      final existing = (popularMovies.value ?? []).map((m) => m.id).toSet();
      final unique = more.where((m) => !existing.contains(m.id)).toList();
      if (unique.isNotEmpty) {
        popularMovies.value = [...?popularMovies.value, ...unique];
      } else {
        canLoadMore.value = false;
      }
    } else {
      canLoadMore.value = false;
    }
    loadMore.value = true;
  }

  @override
  List<Widget> mediaContent(BuildContext context) {
    final simklQuery = simkl.query as SimklQueries?;
    return [
      MediaSection(
        context: context,
        type: 0,
        title: 'Action & Adventure Movies',
        mediaList: actionMovies.value,
        onTrailingIconTap: () {
          if (actionMovies.value?.isNotEmpty ?? false) {
            navigateToPage(
              context,
              MediaListDetailScreen(
                title: 'Action & Adventure Movies',
                mediaList: actionMovies.value!,
              ),
            );
          }
        },
      ),
      MediaSection(
        context: context,
        type: 0,
        title: 'Top Rated Movies',
        mediaList: topRatedMovies.value,
        onTrailingIconTap: () {
          if (topRatedMovies.value?.isNotEmpty ?? false) {
            navigateToPage(
              context,
              MediaListDetailScreen(
                title: 'Top Rated Movies',
                mediaList: topRatedMovies.value!,
                fetchMore: (p) =>
                    simklQuery?.loadMoviesFilter('TOP_RATED', page: p) ??
                    Future.value([]),
              ),
            );
          }
        },
      ),
      MediaSection(
        context: context,
        type: 2,
        title: 'Popular Movies',
        mediaList: popularMovies.value,
        onTrailingIconTap: () {
          if (popularMovies.value?.isNotEmpty ?? false) {
            navigateToPage(
              context,
              MediaListDetailScreen(
                title: 'Popular Movies',
                mediaList: popularMovies.value!,
                fetchMore: (p) =>
                    simklQuery?.loadMoviesFilter('POPULAR', page: p) ??
                    Future.value([]),
              ),
            );
          }
        },
      ),
      const SizedBox(height: 128),
    ];
  }
}
