import 'dart:async';
import 'dart:io';

import 'package:weebverse/Preferences/PrefManager.dart';
import 'package:weebverse/Theme/ThemeManager.dart';
import 'package:weebverse_extension_bridge/Services/Shared/PackagedSource.dart';
import 'package:weebverse_extension_bridge/weebverse_extension_bridge.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../Functions/Function.dart';
import '../../Widgets/CachedNetworkImage.dart';
import '../Settings/language.dart';
import 'ExtensionSettings/SourcePreferenceScreen.dart';

class ExtensionList extends StatefulWidget {
  final ItemType itemType;
  final bool isInstalled;
  final String searchQuery;

  const ExtensionList({
    super.key,
    required this.itemType,
    required this.isInstalled,
    required this.searchQuery,
  });

  @override
  State<ExtensionList> createState() => _ExtensionListState();
}

class _ExtensionListState extends State<ExtensionList> {
  final ScrollController controller = ScrollController();

  final ExtensionManager manager = Get.find();

  Extension get extension => manager[widget.itemType];

  Set<String> get selectedLanguages => state.selectedLanguages;
  ExtensionState get state => extension.state(widget.itemType);

  String get _search => widget.searchQuery.trim().toLowerCase();

  final Set<String> _busySourceIds = {};
  final Set<StreamSubscription<double>> _activeSubs = {};

  Extension _getSourceManager(Source source) {
    if (source.managerId != null && source.managerId!.isNotEmpty) {
      final m = manager.findById(source.managerId);
      if (m != null) return m;
    }
    return manager[source.itemType!];
  }

  void _installSource(Source source) {
    if (source.id == null || _busySourceIds.contains(source.id)) return;
    setState(() => _busySourceIds.add(source.id!));

    final repo = _getSourceManager(source);
    final stream = repo.installSource(source);
    late final StreamSubscription<double> sub;
    sub = stream.listen(
      (_) {},
      onError: (err) {
        _activeSubs.remove(sub);
        snackString("Failed to install ${source.name ?? 'source'}: $err");
        if (mounted) setState(() => _busySourceIds.remove(source.id));
      },
      onDone: () {
        _activeSubs.remove(sub);
        snackString("Installed ${source.name ?? 'source'}");
        if (mounted) setState(() => _busySourceIds.remove(source.id));
      },
      cancelOnError: true,
    );
    _activeSubs.add(sub);
  }

  void _updateSource(
    Source source, {
    void Function(bool success)? onComplete,
    bool showToast = true,
  }) {
    if (source.id == null || _busySourceIds.contains(source.id)) {
      onComplete?.call(false);
      return;
    }
    setState(() => _busySourceIds.add(source.id!));

    final repo = _getSourceManager(source);
    final stream = repo.updateSource(source);
    late final StreamSubscription<double> sub;
    sub = stream.listen(
      (_) {},
      onError: (err) {
        _activeSubs.remove(sub);
        if (showToast) {
          snackString("Failed to update ${source.name ?? 'source'}: $err");
        }
        if (mounted) setState(() => _busySourceIds.remove(source.id));
        onComplete?.call(false);
      },
      onDone: () {
        _activeSubs.remove(sub);
        if (showToast) {
          snackString("Updated ${source.name ?? 'source'}");
        }
        if (mounted) setState(() => _busySourceIds.remove(source.id));
        onComplete?.call(true);
      },
      cancelOnError: true,
    );
    _activeSubs.add(sub);
  }

  void _updateAllSources(List<Source> updatable) {
    final seenKeys = <String>{};
    final queue = <Source>[];
    for (final s in updatable) {
      if (s.id == null || _busySourceIds.contains(s.id)) continue;
      final key = (s is PackagedSource &&
              s.pkgName != null &&
              s.pkgName!.isNotEmpty)
          ? '${s.managerId}:${s.pkgName}'
          : '${s.managerId}:${s.id}';
      if (seenKeys.add(key)) {
        queue.add(s);
      }
    }
    if (queue.isEmpty) return;

    var remaining = queue.length;
    var updatedCount = 0;
    var failedCount = 0;
    for (final s in queue) {
      _updateSource(
        s,
        showToast: false,
        onComplete: (ok) {
          if (ok) {
            updatedCount++;
          } else {
            failedCount++;
          }
          remaining--;
          if (remaining == 0) {
            if (failedCount == 0) {
              snackString('Updated $updatedCount extension${updatedCount == 1 ? '' : 's'}');
            } else {
              snackString('Updated $updatedCount, failed $failedCount');
            }
          }
        },
      );
    }
  }

  Future<void> _uninstallSource(Source source) async {
    if (source.id == null || _busySourceIds.contains(source.id)) return;
    setState(() => _busySourceIds.add(source.id!));

    try {
      final repo = _getSourceManager(source);
      await repo.uninstallSource(source);
      snackString("Uninstalled ${source.name ?? 'source'}");
    } catch (e) {
      snackString("Failed to uninstall ${source.name ?? 'source'}: $e");
    } finally {
      if (mounted) setState(() => _busySourceIds.remove(source.id));
    }
  }

  String get _orderKey => '${extension.name}_${widget.itemType.name}_order';

  @override
  void dispose() {
    for (final sub in _activeSubs.toList()) {
      unawaited(sub.cancel());
    }
    _activeSubs.clear();
    controller.dispose();
    super.dispose();
  }

  Future<void> _refreshData() async {
    if (widget.isInstalled) {
      await extension.initializeInstalled(widget.itemType);

      switch (widget.itemType) {
        case ItemType.anime:
          await extension.fetchInstalledAnimeExtensions();
          break;
        case ItemType.manga:
          await extension.fetchInstalledMangaExtensions();
          break;
        case ItemType.novel:
          await extension.fetchInstalledNovelExtensions();
          break;
        case ItemType.movie:
          await extension.fetchInstalledMovieExtensions();
          break;
      }

      if (extension.loadRepos(widget.itemType).isNotEmpty) {
        await extension.fetchExtension(widget.itemType);
      }
    } else {
      await extension.initializeAvailable(widget.itemType);

      switch (widget.itemType) {
        case ItemType.anime:
          await extension.fetchAnimeExtensions();
          break;
        case ItemType.manga:
          await extension.fetchMangaExtensions();
          break;
        case ItemType.novel:
          await extension.fetchNovelExtensions();
          break;
        case ItemType.movie:
          await extension.fetchMovieExtensions();
          break;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Obx(
      () => RefreshIndicator(
        onRefresh: _refreshData,
        child: widget.isInstalled
            ? _buildInstalledList()
            : _buildAvailableList(),
      ),
    );
  }

  Widget _buildInstalledList() {
    final installed = _filteredInstalled();
    final updatable = installed
        .where((s) => (s.hasUpdate ?? false) && s.id != null)
        .toList();

    return ReorderableListView.builder(
      scrollController: controller,
      padding: const EdgeInsets.all(8),
      header: updatable.isEmpty
          ? null
          : Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Align(
                alignment: Alignment.centerRight,
                child: FilledButton.tonalIcon(
                  onPressed: () => _updateAllSources(updatable),
                  icon: const Icon(Icons.system_update_alt_rounded, size: 18),
                  label: Text('Update All (${updatable.length})'),
                ),
              ),
            ),
      itemCount: installed.length,
      buildDefaultDragHandles: false,
      onReorder: (oldIndex, newIndex) {
        if (newIndex > oldIndex) newIndex--;

        final item = installed.removeAt(oldIndex);
        installed.insert(newIndex, item);

        state.installed.value = List<Source>.from(installed);
        _saveOrder(installed);
      },
      itemBuilder: (context, index) {
        final source = installed[index];

        return KeyedSubtree(
          key: ValueKey(
            '${source.managerId ?? ''}_${source.id ?? source.name}_${source.lang ?? ''}',
          ),
          child: _buildSourceCard(source, index),
        );
      },
    );
  }

  Widget _buildAvailableList() {
    final items = _filteredAvailable();

    return CustomScrollView(
      controller: controller,
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.all(8),
          sliver: SliverList(
            delegate: SliverChildBuilderDelegate((context, index) {
              final item = items[index];

              if (item.isHeader) {
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    completeLanguageName(item.language!),
                    style: _headerStyle,
                  ),
                );
              }

              return _buildSourceCard(item.source!, 0);
            }, childCount: items.length),
          ),
        ),
      ],
    );
  }

  Widget _buildSourceCard(Source source, int index) {
    return ThemedContainer(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      borderRadius: BorderRadius.circular(24),
      margin: EdgeInsets.symmetric(
        vertical: 6,
        horizontal: widget.isInstalled ? 0 : 8,
      ),
      context: context,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(64),
            child: SizedBox(width: 40, height: 40, child: _buildIcon(source)),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  source.name ?? 'Unknown Source',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: _titleStyle,
                ),
                _buildSubtitle(source),
              ],
            ),
          ),
          const SizedBox(width: 4),
          _buildTrailing(source, index),
        ],
      ),
    );
  }

  List<Source> _filteredInstalled() {
    final installed = _applySavedOrder(
      List<Source>.from(state.installed.value),
    );

    return installed.where((source) {
      final matchesSearch = _search.isEmpty ||
          (source.name?.toLowerCase().contains(_search) ?? false);

      final matchesLanguage = selectedLanguages.isEmpty ||
          source.lang == null ||
          source.lang!.isEmpty ||
          source.lang!.toLowerCase() == 'all' ||
          selectedLanguages.contains(source.lang) ||
          selectedLanguages.contains(source.lang!.toLowerCase());

      return matchesSearch && matchesLanguage;
    }).toList();
  }

  List<_ListItem> _filteredAvailable() {
    final grouped = <String, List<Source>>{};

    for (final source in state.available.value) {
      final lang = source.lang?.toLowerCase() ?? 'Unknown';

      if (selectedLanguages.isNotEmpty && !selectedLanguages.contains(lang)) {
        continue;
      }

      if (_search.isNotEmpty &&
          !(source.name?.toLowerCase().contains(_search) ?? false)) {
        continue;
      }

      grouped.putIfAbsent(lang, () => []).add(source);
    }

    final entries = grouped.entries.toList()
      ..sort((a, b) {
        const priority = {'all': 0, 'en': 1};

        final pa = priority[a.key] ?? 999;
        final pb = priority[b.key] ?? 999;

        if (pa != pb) {
          return pa.compareTo(pb);
        }

        return a.key.compareTo(b.key);
      });

    return [
      for (final entry in entries) ...[
        _ListItem.header(entry.key),
        ...entry.value.map(_ListItem.source),
      ],
    ];
  }

  void _saveOrder(List<Source> list) {
    saveCustomData<List<String>>(
      _orderKey,
      list.map((e) => e.id).whereType<String>().toList(),
    );
  }

  List<Source> _applySavedOrder(List<Source> list) {
    final saved = loadCustomData<List<String>>(
      _orderKey,
      defaultValue: const [],
    );

    if (saved == null || saved.isEmpty) {
      return list;
    }

    final order = <String, int>{
      for (var i = 0; i < saved.length; i++) saved[i]: i,
    };

    list.sort((a, b) {
      final ai = order[a.id] ?? 1 << 30;
      final bi = order[b.id] ?? 1 << 30;
      return ai.compareTo(bi);
    });

    return list;
  }

  static const _titleStyle = TextStyle(
    fontFamily: 'Poppins',
    fontWeight: FontWeight.bold,
    fontSize: 15,
  );

  static const _headerStyle = TextStyle(
    fontFamily: 'Poppins',
    fontWeight: FontWeight.bold,
    fontSize: 16,
  );

  Widget _buildIcon(Source source) {
    final iconUrl = source.iconUrl;

    if (iconUrl == null ||
        iconUrl.isEmpty ||
        !(loadCustomData<bool?>('loadExtensionIcon') ?? true)) {
      return const ColoredBox(
        color: Colors.transparent,
        child: Icon(Icons.extension_rounded),
      );
    }

    final file = File(iconUrl);

    if (file.isAbsolute) {
      return Image.file(
        file,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => const Icon(Icons.extension_rounded),
      );
    }

    return cachedNetworkImage(
      imageUrl: iconUrl,
      fit: BoxFit.cover,
      placeholder: (_, _) => const Icon(Icons.extension_rounded),
      errorWidget: (_, _, _) => const Icon(Icons.extension_rounded),
    );
  }

  Widget _buildSubtitle(Source source) {
    final theme = Theme.of(context).colorScheme;

    Widget chip(String text, {Color? background, Color? foreground}) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(
          color: background ?? theme.surfaceContainerHighest.withOpacity(.4),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: theme.outline.withOpacity(.15)),
        ),
        child: Text(
          text,
          style: TextStyle(
            fontFamily: 'Poppins',
            fontSize: 11,
            fontWeight: FontWeight.w600,
            color: foreground ?? theme.onSurfaceVariant,
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          chip(completeLanguageName(source.lang?.toLowerCase() ?? 'unknown')),

          if (widget.isInstalled &&
              (source.hasUpdate ?? false) &&
              (source.versionLast?.isNotEmpty ?? false))
            chip(
              'v${source.version ?? '?'} → v${source.versionLast}',
              background: theme.primaryContainer.withOpacity(.6),
              foreground: theme.primary,
            )
          else if ((source.version ?? '').isNotEmpty)
            chip('v${source.version}'),

          if (source.isNsfw ?? false)
            chip(
              '18+',
              background: theme.errorContainer.withOpacity(.35),
              foreground: theme.error,
            ),
        ],
      ),
    );
  }

  Widget _buildTrailing(Source source, int index) {
    final progress = source.id != null ? state.installProgress[source.id] : null;
    final isBusy =
        (source.id != null && _busySourceIds.contains(source.id)) ||
        progress != null;
    final hasProgress = progress != null && progress > 0 && progress < 1.0;

    if (!widget.isInstalled) {
      if (isBusy) {
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (hasProgress) ...[
                Text(
                  '${(progress * 100).round()}%',
                  style: const TextStyle(
                    fontFamily: 'Poppins',
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(width: 6),
              ],
              SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(
                  value: hasProgress ? progress : null,
                  strokeWidth: 2.5,
                ),
              ),
            ],
          ),
        );
      }
      return IconButton(
        padding: const EdgeInsets.all(6),
        constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
        visualDensity: VisualDensity.compact,
        icon: const Icon(Icons.download_rounded),
        tooltip: 'Install',
        onPressed: () => _installSource(source),
      );
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (isBusy)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(
                value: hasProgress ? progress : null,
                strokeWidth: 2,
              ),
            ),
          )
        else ...[
          if (source.hasUpdate ?? false)
            IconButton(
              padding: const EdgeInsets.all(6),
              constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.update_rounded, size: 20),
              tooltip: 'Update',
              onPressed: () => _updateSource(source),
            ),
          IconButton(
            padding: const EdgeInsets.all(6),
            constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.delete_rounded, size: 20),
            tooltip: 'Uninstall',
            onPressed: () => _uninstallSource(source),
          ),
        ],
        IconButton(
          padding: const EdgeInsets.all(6),
          constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
          visualDensity: VisualDensity.compact,
          icon: Icon(
            Icons.settings_rounded,
            size: 20,
            color: (source is CSource && !source.hasSettings)
                ? Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.38)
                : null,
          ),
          tooltip: 'Settings',
          onPressed: () => openExtensionSettings(context, source),
        ),
        Padding(
          padding: const EdgeInsets.only(left: 4),
          child: ReorderableDragStartListener(
            index: index,
            child: const Icon(Icons.drag_indicator_rounded, size: 20),
          ),
        ),
      ],
    );
  }
}

class _ListItem {
  final bool isHeader;
  final String? language;
  final Source? source;

  const _ListItem._({required this.isHeader, this.language, this.source});

  const _ListItem.header(String language)
    : this._(isHeader: true, language: language);

  const _ListItem.source(Source source)
    : this._(isHeader: false, source: source);
}
