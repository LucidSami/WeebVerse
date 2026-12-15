import 'package:flutter/cupertino.dart';
import 'package:get/get.dart';

import '../../../Adaptor/Media/Widgets/Chips.dart';
import '../../../Adaptor/Media/Widgets/MediaSection.dart';
import '../../../DataClass/Media.dart';
import '../../../Functions/Function.dart';
import '../../../Screens/MediaList/MediaListDetailScreen.dart';
import '../../../Services/ApiCacheManager.dart';
import '../../../Services/Screens/BaseMangaScreen.dart';
import '../Simkl.dart';
import '../SimklQueries.dart';

class SimklSeriesScreen extends BaseMangaScreen {
  final SimklController simkl;

  SimklSeriesScreen(this.simkl);

  int _heroReqId = 0;
  var popularSeries = Rxn<List<Media>>();
  var topRatedSeries = Rxn<List<Media>>();
  var airingSeries = Rxn<List<Media>>();

  @override
  int get refreshID => RefreshId.Simkl.mangaPage;

  @override
  List<ChipData> get trendingChips => [
        ChipData(
          label: 'Trending',
          isSelected: selectedTrendingType.value == 'TRENDING',
          action: () => loadTrending('TRENDING'),
        ),
        ChipData(
          label: 'Airing',
          isSelected: selectedTrendingType.value == 'AIRING',
          action: () => loadTrending('AIRING'),
        ),
        ChipData(
          label: 'Top Rated',
          isSelected: selectedTrendingType.value == 'TOP_RATED',
          action: () => loadTrending('TOP_RATED'),
        ),
      ];

  void _populateFromMap(Map<String, List<Media>> map) {
    if (map['trending']?.isNotEmpty ?? false) trending.value = map['trending'];
    if (map['popular']?.isNotEmpty ?? false) {
      popularSeries.value = map['popular'];
    }
    if (map['topRated']?.isNotEmpty ?? false) {
      topRatedSeries.value = map['topRated'];
    }
    if (map['airing']?.isNotEmpty ?? false) {
      airingSeries.value = map['airing'];
    }
  }

  @override
  Future<void> loadAll({bool force = false}) async {
    ++_heroReqId;
    selectedTrendingType.value = 'TRENDING';
    if (force) {
      ApiCacheManager.instance.invalidatePrefix('simkl_series_page');
    }
    if (!force && (popularSeries.value == null || popularSeries.value!.isEmpty)) {
      final cached = ApiCacheManager.instance
          .get<Map<String, dynamic>>(SimklQueries.seriesPageCacheKey);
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

    if (popularSeries.value == null || popularSeries.value!.isEmpty) {
      trending.value = null;
      popularSeries.value = null;
      topRatedSeries.value = null;
      airingSeries.value = null;
    }
    page = 1;
    loadMore.value = true;
    canLoadMore.value = true;

    try {
      final res = await simkl.query?.getMangaList(force: force);
      if (res != null) {
        _populateFromMap(res);
      }
      trending.value ??= [];
      popularSeries.value ??= [];
      topRatedSeries.value ??= [];
      airingSeries.value ??= [];
    } catch (e) {
      debugPrint('SimklSeriesScreen error: $e');
      trending.value ??= [];
      popularSeries.value ??= [];
      topRatedSeries.value ??= [];
      airingSeries.value ??= [];
    }
  }

  @override
  Future<void> loadTrending(String type) async {
    selectedTrendingType.value = type;
    final reqId = ++_heroReqId;
    trending.value = null;
    final items =
        await (simkl.query as SimklQueries?)?.loadSeriesFilter(type) ?? const [];
    if (reqId == _heroReqId) {
      trending.value = items;
    }
  }

  @override
  Future<void>? loadNextPage() async {
    if (popularSeries.value == null || popularSeries.value!.isEmpty) {
      loadMore.value = true;
      return;
    }
    final nextPage = page + 1;
    final more = await (simkl.query as SimklQueries?)
        ?.loadSeriesFilter('POPULAR', page: nextPage);
    if (more != null && more.isNotEmpty) {
      page = nextPage;
      final existing = (popularSeries.value ?? []).map((m) => m.id).toSet();
      final unique = more.where((m) => !existing.contains(m.id)).toList();
      if (unique.isNotEmpty) {
        popularSeries.value = [...?popularSeries.value, ...unique];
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
        title: 'Airing Today',
        mediaList: airingSeries.value,
        onTrailingIconTap: () {
          if (airingSeries.value?.isNotEmpty ?? false) {
            navigateToPage(
              context,
              MediaListDetailScreen(
                title: 'Airing Today',
                mediaList: airingSeries.value!,
                fetchMore: (p) =>
                    simklQuery?.loadSeriesFilter('AIRING', page: p) ??
                    Future.value([]),
              ),
            );
          }
        },
      ),
      MediaSection(
        context: context,
        type: 0,
        title: 'Top Rated Series',
        mediaList: topRatedSeries.value,
        onTrailingIconTap: () {
          if (topRatedSeries.value?.isNotEmpty ?? false) {
            navigateToPage(
              context,
              MediaListDetailScreen(
                title: 'Top Rated Series',
                mediaList: topRatedSeries.value!,
                fetchMore: (p) =>
                    simklQuery?.loadSeriesFilter('TOP_RATED', page: p) ??
                    Future.value([]),
              ),
            );
          }
        },
      ),
      MediaSection(
        context: context,
        type: 2,
        title: 'Popular TV Series',
        mediaList: popularSeries.value,
        onTrailingIconTap: () {
          if (popularSeries.value?.isNotEmpty ?? false) {
            navigateToPage(
              context,
              MediaListDetailScreen(
                title: 'Popular TV Series',
                mediaList: popularSeries.value!,
                fetchMore: (p) =>
                    simklQuery?.loadSeriesFilter('POPULAR', page: p) ??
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
