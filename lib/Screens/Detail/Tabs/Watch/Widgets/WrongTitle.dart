import 'dart:async';

import 'package:weebverse/Adaptor/Media/MediaAdaptor.dart';
import 'package:weebverse_extension_bridge/weebverse_extension_bridge.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get_rx/src/rx_types/rx_types.dart';

import '../../../../../DataClass/Media.dart';
import '../../../../../Widgets/CustomBottomDialog.dart';
import '../Functions/CloudflareHelper.dart';
import '../Functions/MediaNameAdapter.dart';

class WrongTitleDialog extends StatefulWidget {
  final Source source;
  final Rxn<DMedia?>? selectedMedia;
  final Media mediaData;
  final Function(DMedia)? onChanged;

  const WrongTitleDialog({
    super.key,
    required this.source,
    required this.mediaData,
    this.selectedMedia,
    this.onChanged,
  });

  /// Formats bridge / provider exceptions into a concise user-readable error
  /// string without noisy reflection / coroutine stack traces.
  @visibleForTesting
  static String formatErrorMessage(Object error) {
    String raw;
    if (error is PlatformException) {
      final msg = error.message?.trim() ?? '';
      raw = msg.isNotEmpty ? msg : error.code;
    } else {
      raw = error.toString();
    }

    // Strip wrapping PlatformException(CODE, message, details) if stringified.
    final platMatch = RegExp(
      r'^PlatformException\([^,]+,\s*(.+?)(?:,\s*(?:null|Method:.*|[\s\S]*))?\)$',
    ).firstMatch(raw.trim());
    if (platMatch != null) {
      raw = platMatch.group(1)?.trim() ?? raw;
    }

    // Remove leading generic prefixes & embedded stack frames.
    final lines = <String>[];
    for (final line in raw.split('\n')) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) continue;
      if (trimmed.startsWith('at ') ||
          trimmed.startsWith('#') ||
          trimmed.startsWith('java.lang.reflect.') ||
          trimmed.startsWith('Method:')) {
        break;
      }
      if (trimmed == 'Error:' || trimmed == ', null)') continue;
      lines.add(trimmed);
    }

    var clean = (lines.isNotEmpty ? lines.join(' ') : raw).trim();
    clean = clean
        .replaceFirst(RegExp(r'^(?:Exception|Error)\s*:\s*'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();

    if (clean.length > 240) {
      clean = '${clean.substring(0, 237)}...';
    }
    return clean.isEmpty ? 'Search failed' : clean;
  }

  @override
  State<WrongTitleDialog> createState() => WrongTitleDialogState();
}

class WrongTitleDialogState extends State<WrongTitleDialog> {
  static const _searchDebounce = Duration(milliseconds: 900);

  final TextEditingController textEditingController = TextEditingController();

  late Future<Pages?> searchFuture;

  Timer? _debounce;
  String? _lastQuery;

  @override
  void initState() {
    super.initState();

    final initialQuery = [
      widget.selectedMedia?.value?.title,
      widget.mediaData.mainName(),
      widget.mediaData.nameRomaji,
    ].firstWhere(
      (q) => q != null && q.trim().isNotEmpty,
      orElse: () => '',
    )!.trim();

    textEditingController.text = initialQuery;
    _lastQuery = initialQuery;

    searchFuture = _performSearch(initialQuery);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    textEditingController.dispose();
    super.dispose();
  }

  Future<Pages?> _performSearch(String query) async {
    final cleanQuery = query.trim();
    if (cleanQuery.isEmpty) {
      return Pages(list: const [], hasNextPage: false);
    }

    return widget.source.methods.search(cleanQuery, 1, const []);
  }

  void _search(String query, {bool force = false}) {
    _debounce?.cancel();
    query = query.trim();

    if (!force && query == _lastQuery) {
      return;
    }

    _lastQuery = query;

    setState(() {
      searchFuture = _performSearch(query);
    });
  }

  List<String> _buildQuickSuggestions() {
    final candidates = <String>[
      widget.mediaData.mainName().trim(),
      MediaNameAdapter.stripSubtitle(widget.mediaData.mainName()).trim(),
      widget.mediaData.nameRomaji.trim(),
      MediaNameAdapter.stripSubtitle(widget.mediaData.nameRomaji).trim(),
      MediaNameAdapter.heavyNormalizeQuery(widget.mediaData.mainName()).trim(),
    ];

    final currentLower = textEditingController.text.trim().toLowerCase();
    final seen = <String>{};
    final result = <String>[];

    for (final raw in candidates) {
      if (raw.isEmpty) continue;
      final lower = raw.toLowerCase();
      if (lower == currentLower || !seen.add(lower)) continue;
      result.add(raw);
      if (result.length >= 3) break;
    }

    return result;
  }

  Widget _buildSearchInput(ColorScheme theme) {
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(28),
    );

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: textEditingController,
            textInputAction: TextInputAction.search,
            onSubmitted: (value) => _search(value, force: true),
            onChanged: (value) {
              _debounce?.cancel();

              _debounce = Timer(_searchDebounce, () {
                _search(value);
              });
            },
            style: TextStyle(
              fontFamily: 'Poppins',
              fontWeight: FontWeight.w600,
              fontSize: 14,
              color: theme.onSurface,
            ),
            decoration: InputDecoration(
              hintText: 'Search...',
              suffixIcon: ValueListenableBuilder<TextEditingValue>(
                valueListenable: textEditingController,
                builder: (context, value, _) {
                  return Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (value.text.isNotEmpty)
                        IconButton(
                          tooltip: 'Clear',
                          icon: Icon(
                            Icons.clear_rounded,
                            size: 20,
                            color: theme.onSurfaceVariant,
                          ),
                          onPressed: () {
                            textEditingController.clear();
                            _search('', force: true);
                          },
                        ),
                      IconButton(
                        tooltip: 'Search',
                        icon: Icon(
                          Icons.search,
                          color: theme.onSurface,
                        ),
                        onPressed: () =>
                            _search(textEditingController.text, force: true),
                      ),
                    ],
                  );
                },
              ),
              border: border,
              enabledBorder: border.copyWith(
                borderSide: BorderSide(
                  color: theme.primaryContainer,
                ),
              ),
              focusedBorder: border.copyWith(
                borderSide: BorderSide(
                  color: theme.primary,
                  width: 2,
                ),
              ),
              filled: true,
              fillColor: Colors.grey.withValues(alpha: 0.2),
            ),
          ),
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: textEditingController,
            builder: (context, _, _) {
              final suggestions = _buildQuickSuggestions();
              if (suggestions.isEmpty) return const SizedBox.shrink();
              return Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: suggestions
                      .map(
                        (s) => ActionChip(
                          label: Text(
                            s,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12),
                          ),
                          onPressed: () {
                            textEditingController.text = s;
                            textEditingController.selection =
                                TextSelection.collapsed(offset: s.length);
                            _search(s, force: true);
                          },
                        ),
                      )
                      .toList(),
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildError(Object error, ColorScheme theme) {
    final isCloudflare = CloudflareHelper.isCloudflareError(error);
    if (isCloudflare) {
      final challengeUrl = CloudflareHelper.extractChallengeUrl(
        error,
        fallbackUrl: widget.source.baseUrl,
      );
      return Padding(
        padding: const EdgeInsets.all(24),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.shield_outlined, size: 48, color: theme.primary),
              const SizedBox(height: 12),
              const Text(
                'Cloudflare Verification Required',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 6),
              Text(
                'Verify ${widget.source.name} in WebView and retry your search.',
                textAlign: TextAlign.center,
                style: TextStyle(color: theme.onSurfaceVariant),
              ),
              if (challengeUrl != null) ...[
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: () async {
                    final solved = await CloudflareHelper.openBypass(
                      context,
                      url: challengeUrl,
                      title: widget.source.name,
                    );
                    if (solved && mounted) {
                      _search(textEditingController.text, force: true);
                    }
                  },
                  icon: const Icon(Icons.verified_user_rounded),
                  label: const Text('Verify Cloudflare & Retry'),
                ),
              ],
            ],
          ),
        ),
      );
    }

    final cleanError = WrongTitleDialog.formatErrorMessage(error);
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.error_outline_rounded,
              size: 48,
              color: theme.error,
            ),
            const SizedBox(height: 12),
            Text(
              'Failed to load results',
              style: TextStyle(
                color: theme.error,
                fontSize: 16,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              cleanError,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: theme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 14),
            FilledButton.tonalIcon(
              onPressed: () => _search(textEditingController.text, force: true),
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Retry'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyState(ColorScheme theme) {
    final isEmptyQuery = textEditingController.text.trim().isEmpty;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Text(
          isEmptyQuery ? 'Enter a title to search' : 'No results found',
          style: TextStyle(
            color: theme.onSurfaceVariant,
            fontWeight: FontWeight.w500,
          ),
        ),
      ),
    );
  }

  Widget _buildResultList(
    AsyncSnapshot<Pages?> snapshot,
    ColorScheme theme,
  ) {
    if (snapshot.connectionState == ConnectionState.waiting) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: CircularProgressIndicator(),
        ),
      );
    }

    if (snapshot.hasError) {
      return _buildError(
        snapshot.error!,
        theme,
      );
    }

    final data = snapshot.data;

    if (data == null || data.list.isEmpty) {
      return _buildEmptyState(theme);
    }

    return MediaAdaptor(
      type: 3,
      mediaList: data.toMedia(
        isAnime: widget.source.itemType == ItemType.anime ||
            widget.source.itemType == ItemType.movie,
        source: widget.source,
      ),
      onMediaTap: (index, media) {
        widget.onChanged?.call(data.list[index]);
        Navigator.of(context).pop();
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).colorScheme;

    return CustomBottomDialog(
      title: widget.source.name,
      viewList: [
        const SizedBox(height: 8),
        _buildSearchInput(theme),
        const SizedBox(height: 16),
        FutureBuilder<Pages?>(
          future: searchFuture,
          builder: (context, snapshot) {
            return _buildResultList(
              snapshot,
              theme,
            );
          },
        ),
      ],
    );
  }
}
