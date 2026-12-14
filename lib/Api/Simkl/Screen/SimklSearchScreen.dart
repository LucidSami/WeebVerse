import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../Adaptor/Media/Widgets/Chips.dart';
import '../../../Adaptor/Media/Widgets/MediaSection.dart';
import '../../../DataClass/Media.dart';
import '../../../DataClass/SearchResults.dart';
import '../../../Services/Screens/BaseSearchScreen.dart';
import '../Simkl.dart';
import '../SimklStrings.dart';

class SimklSearchScreen extends BaseSearchScreen {
  final SimklController simkl;

  SimklSearchScreen(this.simkl);

  @override
  List<SearchType> get searchTypes => [
        SearchType.MOVIES,
        SearchType.SERIES,
      ];

  var searchResult = Rxn<List<Object>?>();
  int _searchRequestId = 0;

  @override
  Future<void> search() async {
    final requestId = ++_searchRequestId;
    showHistory.value = false;
    searchResult.value = null;
    canLoadMore.value = true;
    loadMore.value = true;
    searchResults.value = searchResults.value..page = 1;
    try {
      final res = await simkl.query?.search(searchResults.value);
      if (requestId != _searchRequestId) return;
      if (res != null) {
        searchResults.value = res;
        canLoadMore.value = res.hasNextPage ?? false;
        loadMore.value = res.hasNextPage ?? false;
        searchResult.value = res.results ?? [];
      } else {
        canLoadMore.value = false;
        searchResult.value = [];
      }
    } catch (_) {
      if (requestId != _searchRequestId) return;
      canLoadMore.value = false;
      searchResult.value = [];
    }
  }

  @override
  void init({SearchResults? s}) {
    _searchRequestId++;
    searchResult.value = null;
    super.init(s: s);
  }

  @override
  Future<void>? loadNextPage() async {
    final requestId = _searchRequestId;
    final previousPage = searchResults.value.page ?? 1;
    final nextPage = previousPage + 1;
    final currentSearch = searchResults.value;
    currentSearch.page = nextPage;
    try {
      final res = await simkl.query?.search(currentSearch);
      if (requestId != _searchRequestId) return;
      if (res != null) {
        searchResults.value = res;
        final existing = searchResult.value ?? [];
        final newItems = res.results ?? [];
        final existingIds = existing.whereType<Media>().map((m) => m.id).toSet();
        final unique = newItems.where((m) => !existingIds.contains(m.id)).toList();
        if (unique.isNotEmpty) {
          searchResult.value = [...existing, ...unique];
        }
        canLoadMore.value = res.hasNextPage ?? false;
      } else {
        searchResults.value.page = previousPage;
        canLoadMore.value = false;
      }
    } catch (_) {
      if (requestId == _searchRequestId) {
        searchResults.value.page = previousPage;
      }
    } finally {
      if (requestId == _searchRequestId) {
        loadMore.value = true;
      }
    }
  }

  @override
  List<Widget> headerWidget(BuildContext context) {
    return [
      Obx(() {
        final sr = searchResults.value;
        final isSeries = sr.type == SearchType.SERIES || sr.type == SearchType.MANGA;
        return Column(
          children: [
            ChipsWidget(
              chips: [
                ChipData(
                  label: 'Movies',
                  isSelected: !isSeries,
                  action: () {
                    searchResults.value = sr..type = SearchType.MOVIES;
                    title.value = SearchType.MOVIES;
                    search();
                  },
                ),
                ChipData(
                  label: 'TV Series',
                  isSelected: isSeries,
                  action: () {
                    searchResults.value = sr..type = SearchType.SERIES;
                    title.value = SearchType.SERIES;
                    search();
                  },
                ),
                ...SimklStrings.sortOptions.entries.map(
                  (entry) => ChipData(
                    label: entry.key,
                    isSelected: sr.sort == entry.value,
                    action: () {
                      searchResults.value = sr
                        ..sort = (sr.sort == entry.value ? null : entry.value);
                      search();
                    },
                  ),
                ),
              ],
            ),
            if (sr.toChipList().isNotEmpty) ...[
              const SizedBox(height: 6),
              ChipsWidget(
                chips: sr.toChipList().map((chip) {
                  return ChipData(
                    label: chip.text,
                    action: () {
                      sr.removeChip(chip);
                      search();
                    },
                  );
                }).toList(),
              ),
            ],
            const SizedBox(height: 4),
          ],
        );
      }),
    ];
  }

  @override
  List<Widget> searchWidget(BuildContext context) {
    final theme = Theme.of(context).colorScheme;
    final icons = [Icons.view_list_sharp, Icons.grid_view_rounded];
    return [
      MediaSection(
        context: context,
        type: type.value,
        title: 'Search Results',
        mediaList: searchResult.value?.whereType<Media>().toList(),
        trailingIcon: Row(
          children: List.generate(icons.length, (index) {
            final value = index == 0 ? 2 : 3;
            final isSelected = value == type.value;
            return Padding(
              padding: const EdgeInsets.only(left: 10),
              child: IconButton(
                icon: Icon(icons[index]),
                iconSize: 24,
                color: isSelected
                    ? theme.onSurface
                    : theme.onSurface.withOpacity(0.33),
                onPressed: () {
                  if (!isSelected) type.value = value;
                },
              ),
            );
          }),
        ),
      ),
    ];
  }
}
