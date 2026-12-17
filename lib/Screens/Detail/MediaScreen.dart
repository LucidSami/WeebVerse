import 'dart:convert';
import 'dart:ui';


import 'package:weebverse/Functions/Extensions.dart';
import 'package:weebverse/Preferences/IsarDataClasses/DefaultPlayerSettings/DefaultPlayerSettings.dart';
import 'package:weebverse/Preferences/IsarDataClasses/MediaSettings/MediaSettings.dart';
import 'package:weebverse/Screens/Detail/Tabs/Info/InfoPage.dart';
import 'package:weebverse/Screens/Detail/Tabs/Watch/Anime/AnimeWatchScreen.dart';
import 'package:weebverse/Screens/Detail/Tabs/Watch/Manga/MangaWatchScreen.dart';
import 'package:weebverse/Screens/Detail/Tabs/Watch/Source/Source.dart';
import 'package:weebverse/Theme/Themes/fromCode.dart';
import 'package:expandable_page_view/expandable_page_view.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';

import '../../Api/Anilist/Anilist.dart';
import '../../Api/Simkl/SimklSyncManager.dart';
import '../../DataClass/Media.dart';
import '../../Functions/Function.dart';
import '../../Preferences/PrefManager.dart';
import '../../Services/MediaService.dart';
import '../../Services/TrackSyncManager.dart';
import '../../Theme/LanguageSwitcher.dart';
import '../../Theme/ThemeProvider.dart';
import '../../Widgets/CachedNetworkImage.dart';
import '../../Widgets/ScrollConfig.dart';
import 'MediaScreenViewModel.dart';

class MediaInfoPage extends StatefulWidget {
  final Media mediaData;
  final String tag;

  const MediaInfoPage(this.mediaData, this.tag, {super.key});

  @override
  MediaInfoPageState createState() => MediaInfoPageState();
}

class MediaInfoPageState extends State<MediaInfoPage> {
  final _selectedIndex = 0.obs;
  late MediaPageViewModel _viewModel;
  late final String _vmTag;

  late PageController pageController = PageController();
  late Media mediaData;

  late Worker reload;
  bool _togglingFav = false;

  ThemeData? customTheme;

  @override
  void initState() {
    var service = MediaService.serviceForMedia(
      widget.mediaData,
      context.currentService(listen: false),
    );
    _vmTag = "${widget.mediaData.id.toString()}-${service.getName}";
    _viewModel = Get.put(
      MediaPageViewModel(),
      tag: _vmTag,
    );

    var key = "${service.getName}-${widget.mediaData.id}-Settings";
    widget.mediaData.settings =
        loadCustomData<MediaSettings>(key) ?? MediaSettings();
    _selectedIndex.value = widget.mediaData.settings.navBarIndex;
    pageController = PageController(initialPage: _selectedIndex.value);
    mediaData = widget.mediaData;
    MediaSettings.saveMediaSettings(mediaData..settings.navBarIndex = 1);

    var perAnimePlayerSettings = loadData<bool>(
      PrefName.perAnimePlayerSettings,
    );

    if (!perAnimePlayerSettings) {
      try {
        final raw = loadData(PrefName.playerSettings);
        if (raw.toString().isNotEmpty) {
          widget.mediaData.settings.playerSettings = PlayerSettings.fromJson(
            jsonDecode(raw),
          );
        }
      } catch (_) {}
    }

    var refreshID = widget.mediaData.id;

    final live = Refresh.getOrPut(refreshID, false);
    reload = ever(live, (bool shouldRefresh) async {
      if (shouldRefresh) {
        if (mediaData.simkl) {
          SimklSyncManager.instance.applyToMedia(mediaData);
          if (_viewModel.cacheMediaData != null) {
            SimklSyncManager.instance.applyToMedia(_viewModel.cacheMediaData!);
          }
        }
        if (mounted) {
          setState(() {});
        }
        live.value = false;
      }
    });
    reload;
    super.initState();
    loadMediaData();
  }

  bool? _lastDarkMode;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();

    final isDarkMode = context.themeNotifier.isDarkMode;

    if (_lastDarkMode != isDarkMode) {
      _lastDarkMode = isDarkMode;

      if (loadData(PrefName.useCoverTheme)) {
        loadCustomTheme(widget.mediaData.banner ?? widget.mediaData.cover);
      }
    }
  }

  @override
  void dispose() {
    super.dispose();
    reload.dispose();
    pageController.dispose();
    Refresh.activity.remove(widget.mediaData.id);
    if (Get.isRegistered<MediaPageViewModel>(tag: _vmTag)) {
      Get.delete<MediaPageViewModel>(tag: _vmTag);
    }
  }

  late var loaded =
      widget.mediaData.name != null && widget.mediaData.name!.isNotEmpty;

  Future<void> loadMediaData() async {
    final enriched = await _viewModel.getMediaDetails(widget.mediaData, context);
    if (widget.mediaData.simkl) {
      SimklSyncManager.instance.applyToMedia(enriched);
    } else {
      final isAnime = widget.mediaData.anime != null;
      final recent = TrackSyncManager.instance.getRecentProgress(enriched.id, isAnime: isAnime) ??
          (enriched.idMAL != null
              ? TrackSyncManager.instance.getRecentProgress(enriched.idMAL!, isAnime: isAnime)
              : null) ??
          (enriched.idAnilist != null
              ? TrackSyncManager.instance.getRecentProgress(enriched.idAnilist!, isAnime: isAnime)
              : null);
      if (recent != null && recent > (enriched.userProgress ?? -1)) {
        enriched.userProgress = recent;
      }
      final cachedUserMedia = TrackSyncManager.instance.getUserMedia(enriched.id, isAnime: isAnime);
      if (cachedUserMedia != null && cachedUserMedia.userStatus != null) {
        enriched.userStatus = cachedUserMedia.userStatus;
        if ((cachedUserMedia.userProgress ?? 0) > (enriched.userProgress ?? 0)) {
          enriched.userProgress = cachedUserMedia.userProgress;
        }
      }
    }
    if (mounted) {
      setState(() {
        mediaData = enriched;
        loaded = true;
      });
    }
  }

  Future<void> loadCustomTheme(String? cover) async {
    if (cover == null || cover.isEmpty) return;
    var theme = context.themeNotifier.isDarkMode
        ? getImageDarkTheme(cover)
        : getImageLightTheme(cover);
    final resolved = await theme;
    if (!mounted) return;
    customTheme = resolved;
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return Theme(
      data: customTheme ?? Theme.of(context),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeInOut,
        color: Theme.of(context).colorScheme.surface,
        child: Builder(
          builder: (context) => Scaffold(
            body: Stack(
              children: [
                RefreshIndicator(
                  onRefresh: () async {
                    final refreshed = await _viewModel.getMediaDetails(
                      widget.mediaData,
                      context,
                      force: true,
                    );
                    if (mounted) {
                      setState(() {
                        mediaData = refreshed;
                      });
                    }
                  },
                  child: CustomScrollConfig(
                    context,
                    children: [
                      SliverToBoxAdapter(child: _buildMediaSection(context)),
                      SliverToBoxAdapter(child: _buildMediaDetails(context)),
                      SliverList(
                        delegate: SliverChildListDelegate([
                          Padding(
                            padding: const EdgeInsets.symmetric(),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.start,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [_buildSliverContent(context)],
                            ),
                          ),
                        ]),
                      ),
                    ],
                  ),
                ),
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  height: MediaQuery.paddingOf(context).top + 10,
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Theme.of(context)
                                .colorScheme
                                .surface
                                .withValues(alpha: 0.92),
                            Theme.of(context)
                                .colorScheme
                                .surface
                                .withValues(alpha: 0.0),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            bottomNavigationBar: _buildBottomNavigationBar(context),
          ),
        ),
      ),
    );
  }

  Widget _buildSliverContent(BuildContext context) {
    return ExpandablePageView(
      controller: pageController,
      onPageChanged: (index) => _selectedIndex.value = index,
      scrollBehavior: ScrollConfiguration.of(context).copyWith(
        dragDevices: {
          PointerDeviceKind.touch,
          PointerDeviceKind.mouse,
          PointerDeviceKind.trackpad,
        },
      ),
      children: [
        loaded ? InfoPage(mediaData: mediaData) : _buildProgressIndicator(),
        loaded
            ? (mediaData.sourceData != null
                ? Source(media: mediaData)
                : mediaData.anime != null
                    ? AnimeWatchScreen(mediaData: mediaData)
                    : MangaWatchScreen(mediaData: mediaData))
            : _buildProgressIndicator(),
      ],
    );
  }

  Widget _buildProgressIndicator() {
    return const SizedBox(
      height: 251,
      child: Center(child: CircularProgressIndicator()),
    );
  }

  Widget _buildBottomNavigationBar(BuildContext context) {
    var isAnime = mediaData.anime != null;
    return Obx(() {
      return BottomNavigationBar(
        backgroundColor: Theme.of(context).colorScheme.surface,
        items: [
          BottomNavigationBarItem(
            icon: _selectedIndex.value == 0
                ? const SizedBox()
                : const Icon(Icons.info),
            label: getString.info.toUpperCase(),
          ),
          BottomNavigationBarItem(
            icon: _selectedIndex.value == 1
                ? const SizedBox()
                : Icon(
                    isAnime
                        ? Icons.movie_filter_rounded
                        : !isNovelMedia(mediaData)
                        ? Icons.import_contacts
                        : Icons.book_rounded,
                  ),
            label: isAnime
                ? getString.watch.toUpperCase()
                : getString.read.toUpperCase(),
          ),
        ],
        selectedLabelStyle: const TextStyle(fontWeight: FontWeight.bold),
        unselectedLabelStyle: const TextStyle(fontWeight: FontWeight.bold),
        showSelectedLabels: true,
        showUnselectedLabels: false,
        iconSize: 26,
        currentIndex: _selectedIndex.value,
        onTap: (index) async {
          if (pageController.positions.isEmpty) return;
          _selectedIndex.value = index;
          final currentPage = pageController.page?.round() ?? 0;
          final isRight = index > currentPage;

          pageController.animateToPage(
            index,
            duration: const Duration(milliseconds: 300),
            curve: isRight ? Curves.easeInOut : Curves.easeOutQuad,
          );
        },
      );
    });
  }

  Widget _buildMediaDetails(BuildContext context) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32.0, vertical: 8),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: RichText(
                  text: TextSpan(
                    children: _viewModel.buildMediaDetailsSpans(
                      mediaData,
                      context,
                    ),
                    style: TextStyle(
                      fontFamily: 'Poppins',
                      fontSize: 16.0,
                      color: Theme.of(context).colorScheme.onSurface,
                    ),
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              _buildFavoriteButton(),
              _buildShareButton(),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildFavoriteButton() {
    return IconButton(
      icon: mediaData.isFav
          ? Icon(Icons.favorite, color: Theme.of(context).colorScheme.primary)
          : const Icon(Icons.favorite_border),
      iconSize: 32,
      onPressed: _togglingFav
          ? null
          : () async {
              if (mediaData.mal || mediaData.simkl) {
                snackString('Favorites are only supported on AniList');
                return;
              }
              if (Anilist.userid == null || Anilist.token.value.isEmpty) {
                snackString('Log in with AniList to favorite entries');
                return;
              }
              final prev = mediaData.isFav;
              setState(() {
                _togglingFav = true;
                mediaData.isFav = !prev;
              });
              final ok =
                  await Anilist.mutations?.toggleFavourite(mediaData) ?? false;
              if (!mounted) return;
              setState(() {
                _togglingFav = false;
                if (!ok) {
                  mediaData.isFav = prev;
                }
              });
              if (ok) {
                snackString(
                  mediaData.isFav
                      ? 'Added to favorites'
                      : 'Removed from favorites',
                );
              } else {
                snackString('Failed to update favorite');
              }
            },
    );
  }

  Widget _buildShareButton() {
    return IconButton(
      icon: const Icon(Icons.share),
      iconSize: 32,
      onPressed: () {
        if (mediaData.shareLink != null) {
          shareLink(mediaData.shareLink!);
        }
      },
    );
  }

  Widget _buildMediaSection(BuildContext context) {
    final themeNotifier = Provider.of<ThemeNotifier>(context);
    final isDarkMode = themeNotifier.isDarkMode;
    final theme = Theme.of(context).colorScheme;
    final gradientColors = isDarkMode
        ? [Colors.transparent, theme.surface]
        : [Colors.white.withValues(alpha: 0.2), theme.surface];
    return SizedBox(
      height: 384 + (0.statusBar() * 2),
      child: Stack(
        children: [
          GestureDetector(
            onTap: () => _showImagePreview(
              mediaData.banner ?? mediaData.cover,
            ),
            child: Stack(
              children: [
                cachedNetworkImage(
                  imageUrl: mediaData.banner ?? mediaData.cover ?? '',
                  fit: BoxFit.cover,
                  width: double.infinity,
                  height: 384 + (0.statusBar() * 2),
                ),
                Container(
                  width: double.infinity,
                  height: 384 + (0.statusBar() * 2),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: gradientColors,
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                    ),
                  ),
                ),
              ],
            ),
          ),
          _buildCloseButton(theme),
          Padding(
            padding: EdgeInsets.only(
              top: 64.statusBar(),
              left: Directionality.of(context) == TextDirection.rtl
                  ? 0.0
                  : 32.0,
              right: Directionality.of(context) == TextDirection.rtl
                  ? 32.0
                  : 0.0,
            ),
            child: _buildMediaInfo(theme),
          ),
          _buildAddToListButton(theme),
        ],
      ),
    );
  }

  Positioned _buildCloseButton(ColorScheme theme) {
    return Positioned(
      top: 14.statusBar(),
      right: 24,
      child: GestureDetector(
        onTap: () => Navigator.of(context).pop(),
        child: Card(
          elevation: 7,
          color: theme.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          child: SizedBox(
            width: 32,
            height: 32,
            child: Center(
              child: Icon(Icons.close, size: 24, color: theme.onSurface),
            ),
          ),
        ),
      ),
    );
  }

  void _showImagePreview(String? imageUrl) {
    if (imageUrl == null || imageUrl.isEmpty) return;
    showDialog(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.all(16),
        child: Stack(
          alignment: Alignment.topRight,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: InteractiveViewer(
                minScale: 0.8,
                maxScale: 4.0,
                child: cachedNetworkImage(
                  imageUrl: imageUrl,
                  fit: BoxFit.contain,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(8.0),
              child: CircleAvatar(
                backgroundColor: Colors.black54,
                child: IconButton(
                  icon: const Icon(Icons.close, color: Colors.white),
                  onPressed: () => Navigator.of(ctx).pop(),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCoverImage() {
    return GestureDetector(
      onTap: () => _showImagePreview(mediaData.cover),
      child: Hero(
        tag: widget.tag,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(16.0),
          child: cachedNetworkImage(
            imageUrl: mediaData.cover ?? '',
            fit: BoxFit.cover,
            width: 108,
            height: 160,
            placeholder: (context, url) =>
                Container(color: Colors.white12, width: 108, height: 160),
          ),
        ),
      ),
    );
  }

  Widget _buildMediaInfo(ColorScheme theme) {
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            _buildCoverImage(),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SizedBox(height: 92),
                  GestureDetector(
                    onLongPress: () =>
                        copyToClipboard(mediaData.userPreferredName),
                    child: Text(
                      mediaData.userPreferredName,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        overflow: TextOverflow.ellipsis,
                      ),
                      maxLines: 3,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    mediaData.status?.replaceAll("_", " ") ?? "",
                    style: TextStyle(
                      fontSize: 14,
                      color: theme.primary,
                      fontWeight: FontWeight.bold,
                      overflow: TextOverflow.ellipsis,
                    ),
                    maxLines: 1,
                  ),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }

  Positioned _buildAddToListButton(ColorScheme theme) {
    return Positioned(
      bottom: 0,
      left: 32,
      right: 32,
      height: 48,
      child: OutlinedButton(
        onPressed: () => loaded
            ? MediaService.serviceForMedia(
                mediaData,
                context.currentService(listen: false),
              ).listEditor(context, mediaData)
            : null,
        style: OutlinedButton.styleFrom(
          padding: const EdgeInsets.all(8.0),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16.0),
          ),
          side: BorderSide(color: theme.onSurface),
          backgroundColor: Colors.transparent,
        ),
        child: Text(
          mediaData.userStatus?.replaceAll('_', ' ').toUpperCase() ??
              getString.addToList,
          style: TextStyle(
            fontWeight: FontWeight.bold,
            fontSize: 14,
            color: theme.secondary,
            letterSpacing: 1.25,
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
    );
  }
}
