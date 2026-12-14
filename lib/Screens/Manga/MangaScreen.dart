import 'package:weebverse/Functions/Extensions.dart';
import 'package:flutter/material.dart';
import 'package:get/get_state_manager/src/rx_flutter/rx_obx_widget.dart';
import 'package:get/get_utils/src/extensions/context_extensions.dart';
import 'package:provider/provider.dart';

import '../../Adaptor/Media/MediaAdaptor.dart';
import '../../Adaptor/Media/Widgets/Chips.dart';
import '../../Adaptor/Media/Widgets/MediaCard.dart';
import '../../Animation/SlideInAnimation.dart';
import '../../DataClass/SearchResults.dart';
import '../../Functions/Function.dart';
import '../../Screens/Search/SearchScreen.dart';
import '../../Services/Screens/BaseMangaScreen.dart';
import '../../Services/ServiceSwitcher.dart';
import '../../Theme/LanguageSwitcher.dart';
import '../../Theme/ThemeManager.dart';
import '../../Widgets/GenrePickerSheet.dart';
import '../../Widgets/ScrollConfig.dart';
import '../Home/Widgets/ServiceSwitcherBar.dart';

class MangaScreen extends StatefulWidget {
  const MangaScreen({super.key});

  @override
  MangaScreenState createState() => MangaScreenState();
}

class MangaScreenState extends State<MangaScreen> {
  @override
  Widget build(BuildContext context) {
    var service = Provider.of<MediaServiceProvider>(context).currentService;
    var screen = service.mangaScreen;
    if (screen == null) {
      return service.notImplemented(widget.runtimeType.toString());
    }
    return Stack(
      children: [
        _buildRefreshContent(screen),
        screen.buildScrollToTopButton(context),
      ],
    );
  }

  Widget _buildRefreshContent(BaseMangaScreen service) {
    return RefreshIndicator(
      onRefresh: () async => await service.refreshData(force: true),
      child: CustomScrollConfig(
        context,
        controller: service.scrollController,
        children: [
          SliverToBoxAdapter(child: _buildMangaScreenContent(service)),
          SliverList(
            delegate: SliverChildListDelegate([
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Obx(() => _buildMediaContent(service)),
              ),
            ]),
          ),
        ],
      ),
    );
  }

  Widget _buildMangaScreenContent(BaseMangaScreen service) {
    return Obx(() {
      var mediaDataList = service.trending.value;
      final horizontalPadding = context.isPhone ? 0.0 : 16.0;
      return SizedBox(
        height: 486.statusBar(),
        child: Stack(
          children: [
            Padding(
              padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
              child: ThemedContainer(
                border: Border.all(color: Colors.transparent),
                borderRadius: const BorderRadius.all(Radius.circular(24)),
                context: context,
                padding: EdgeInsets.zero,
                child: SizedBox(
                  height: 464.statusBar(),
                  child: MediaAdaptor(type: 1, mediaList: mediaDataList),
                ),
              ),
            ),
            ServiceSwitcherBar(
              title: Provider.of<MediaServiceProvider>(
                context,
                listen: false,
              ).currentService.navBarItem[2].label,
            ),
            Positioned(
              bottom: 92,
              left: 8.0,
              right: 8.0,
              child: Center(
                child: ChipsWidget(
                  chips: service.trendingChips,
                  outerHorizontalPadding: 8.0,
                ),
              ),
            ),
            Positioned(
              bottom: 0,
              left: 8.0,
              right: 8.0,
              child: SlideInAnimation(
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    MediaCard(
                      context,
                      getString.genres,
                      "https://s4.anilist.co/file/anilistcdn/media/manga/banner/105778-wk5qQ7zAaTGl.jpg",
                      onTap: () {
                        final isSimkl =
                            Provider.of<MediaServiceProvider>(
                              context,
                              listen: false,
                            ).currentService.getName ==
                            'Simkl';
                        showGenrePickerSheet(
                          context,
                          isSimkl ? SearchType.SERIES : SearchType.MANGA,
                        );
                      },
                    ),
                    MediaCard(
                      context,
                      getString.topScore,
                      "https://s4.anilist.co/file/anilistcdn/media/manga/banner/30002-3TuoSMl20fUX.jpg",
                      onTap: () {
                        final currentName =
                            Provider.of<MediaServiceProvider>(
                              context,
                              listen: false,
                            ).currentService.getName;
                        final isMal = currentName == 'MAL';
                        final isSimkl = currentName == 'Simkl';
                        final searchType =
                            isSimkl ? SearchType.SERIES : SearchType.MANGA;
                        navigateToPage(
                          context,
                          SearchScreen(
                            title: searchType,
                            args: SearchResults(
                              type: searchType,
                              sort: isSimkl
                                  ? 'rank'
                                  : (isMal ? 'all' : 'SCORE_DESC'),
                            ),
                          ),
                        );
                      },
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
          ],
        ),
      );
    });
  }

  Widget _buildMediaContent(BaseMangaScreen service) {
    return Column(
      children: [
        ...service.mediaContent(context),
        if (service.paging)
          !service.loadMore.value && service.canLoadMore.value
              ? const MediaAdaptor(type: 2, mediaList: null, skeletonObjects: 2)
              : const SizedBox(height: 216),
      ],
    );
  }
}
