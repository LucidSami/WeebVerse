import 'package:flutter/material.dart';

import '../Api/Anilist/Anilist.dart';
import '../Api/MyAnimeList/Screen/Widgets/MalSearchFilter.dart';
import '../Api/Simkl/SimklStrings.dart';
import '../DataClass/SearchResults.dart';
import '../Functions/Extensions.dart';
import '../Functions/Function.dart';
import '../Screens/Search/SearchScreen.dart';

const List<String> defaultAnilistGenres = [
  'Action',
  'Adventure',
  'Comedy',
  'Drama',
  'Ecchi',
  'Fantasy',
  'Horror',
  'Mahou Shoujo',
  'Mecha',
  'Music',
  'Mystery',
  'Psychological',
  'Romance',
  'Sci-Fi',
  'Slice of Life',
  'Sports',
  'Supernatural',
  'Thriller',
];

Future<void> showGenrePickerSheet(BuildContext context, SearchType type) async {
  final service = context.currentService(listen: false);
  final isMal = service.getName == 'MAL';
  final isSimkl = service.getName == 'Simkl' ||
      type == SearchType.MOVIES ||
      type == SearchType.SERIES;

  final List<String> genres = isSimkl
      ? List<String>.from(SimklStrings.genres)
      : isMal
          ? (type == SearchType.ANIME
              ? List<String>.from(MalSearchFilter.malAnimeGenres)
              : List<String>.from(MalSearchFilter.malMangaGenres))
          : List<String>.from(
              (Anilist.genres != null && Anilist.genres!.isNotEmpty)
                  ? Anilist.genres!
                  : defaultAnilistGenres,
            );

  genres.sort();

  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (sheetContext) => _GenrePickerBottomSheet(
      type: type,
      genres: genres,
      onGenreSelected: (genre) {
        Navigator.of(sheetContext).pop();
        navigateToPage(
          context,
          SearchScreen(
            title: type,
            args: SearchResults(
              type: type,
              genres: [genre],
            ),
          ),
        );
      },
    ),
  );
}

class _GenrePickerBottomSheet extends StatefulWidget {
  final SearchType type;
  final List<String> genres;
  final ValueChanged<String> onGenreSelected;

  const _GenrePickerBottomSheet({
    required this.type,
    required this.genres,
    required this.onGenreSelected,
  });

  @override
  State<_GenrePickerBottomSheet> createState() =>
      _GenrePickerBottomSheetState();
}

class _GenrePickerBottomSheetState extends State<_GenrePickerBottomSheet> {
  final TextEditingController _filterController = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _filterController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).colorScheme;
    final filtered = widget.genres.where((genre) {
      if (_query.isEmpty) return true;
      return genre.toLowerCase().contains(_query.toLowerCase());
    }).toList();

    return Container(
      height: MediaQuery.of(context).size.height * 0.72,
      decoration: BoxDecoration(
        color: theme.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        border: Border(
          top: BorderSide(color: theme.outlineVariant.withValues(alpha: 0.4)),
        ),
      ),
      child: Column(
        children: [
          const SizedBox(height: 12),
          Container(
            width: 44,
            height: 4,
            decoration: BoxDecoration(
              color: theme.outline.withValues(alpha: 0.4),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  widget.type == SearchType.ANIME
                      ? 'Anime Genres'
                      : 'Manga Genres',
                  style: TextStyle(
                    fontFamily: 'Poppins',
                    fontWeight: FontWeight.bold,
                    fontSize: 20,
                    color: theme.onSurface,
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.of(context).pop(),
                  icon: Icon(Icons.close_rounded, color: theme.onSurface),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: TextField(
              controller: _filterController,
              onChanged: (value) => setState(() => _query = value.trim()),
              decoration: InputDecoration(
                hintText: 'Filter genres...',
                prefixIcon: Icon(Icons.search, color: theme.primary),
                filled: true,
                fillColor: theme.surfaceContainerHigh,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(16),
                  borderSide: BorderSide.none,
                ),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 12,
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
              child: Align(
                alignment: Alignment.topLeft,
                child: Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: filtered.map((genre) {
                    return ActionChip(
                      label: Text(
                        genre,
                        style: TextStyle(
                          fontFamily: 'Poppins-SemiBold',
                          fontSize: 13,
                          color: theme.onSurface,
                        ),
                      ),
                      backgroundColor: theme.surfaceContainerHigh,
                      side: BorderSide(
                        color: theme.primary.withValues(alpha: 0.35),
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      onPressed: () => widget.onGenreSelected(genre),
                    );
                  }).toList(),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
