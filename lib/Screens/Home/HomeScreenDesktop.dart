part of 'HomeScreen.dart';

class HomeScreenDesktop extends StatefulWidget {
  const HomeScreenDesktop({super.key});

  @override
  createState() => HomeScreenDesktopState();
}

class HomeScreenDesktopState extends State<HomeScreenDesktop> {
  late MediaService service;
  late BaseServiceData data;
  late BaseHomeScreen screen;
  late ThemeNotifier themeNotifier;
  late ColorScheme theme;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    service = context.currentService();
    data = service.data;
    screen = service.homeScreen!;
    themeNotifier = context.themeNotifier;
    theme = Theme.of(context).colorScheme;
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        _buildRefreshContent,
        screen.buildScrollToTopButton(context),
      ],
    );
  }

  Widget get _buildRefreshContent {
    return RefreshIndicator(
      onRefresh: () async => await screen.refreshData(force: true),
      child: CustomScrollConfig(
        context,
        controller: screen.scrollController,
        children: [
          SliverToBoxAdapter(child: _buildHomeScreenContent),
          SliverList(
            delegate: SliverChildListDelegate([
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Obx(() => _buildMediaContent()),
              ),
            ]),
          ),
        ],
      ),
    );
  }

  Widget get _buildHomeScreenContent {
    var backgroundHeight = 212.statusBar();
    return Column(
      children: [
        SizedBox(
          height: backgroundHeight,
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 500),
            switchInCurve: Curves.easeInOut,
            switchOutCurve: Curves.easeInOut,
            child: Obx(() {
              if (!screen.running.value) {
                return const LoadingWidget();
              }

              return Stack(
                fit: StackFit.expand,
                children: [
                  _buildBackgroundImage,
                  _buildAvatar,
                  _buildUserInfo,
                  _buildCards,
                ],
              );
            }),
          ),
        ),
      ],
    );
  }

  Widget get _buildBackgroundImage {
    final isDarkMode = Provider.of<ThemeNotifier>(context).isDarkMode;
    final theme = Theme.of(context).colorScheme.surface;
    final gradientColors = isDarkMode
        ? [Colors.transparent, theme]
        : [Colors.white.withValues(alpha: 0.2), theme];

    return SizedBox(
      height: 212.statusBar(),
      child: Stack(
        children: [
          if (data.bg.value.isNotEmpty)
            cachedNetworkImage(
              imageUrl: data.bg.value,
              fit: BoxFit.cover,
              width: double.infinity,
              height: 212.statusBar(),
            ),
          Container(
            width: double.infinity,
            height: 212.statusBar(),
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
    );
  }

  Widget get _buildAvatar {
    return Positioned(
      left: Directionality.of(context) == TextDirection.rtl ? 32 : null,
      right: Directionality.of(context) == TextDirection.ltr ? 32 : null,
      top: 36.statusBar(),
      child: GestureDetector(
        onTap: () =>
            showCustomBottomDialog(context, const SettingsBottomSheet()),
        child: const SettingIconWidget(icon: Icons.settings),
      ).animate(effects: [
        const SlideEffect(
          begin: Offset(0, 1),
          end: Offset.zero,
          duration: Duration(milliseconds: 200),
        )
      ]),
    );
  }

  Widget get _buildUserInfo {
    return Positioned(
      top: 36.statusBar(),
      left: 34.0,
      right: 16.0,
      child: Row(
        children: [
          GestureDetector(
            onTap: () => serviceSwitcher(context),
            child: loadSvg(
              service.iconPath,
              width: 38.0,
              height: 38.0,
              color: theme.onSurface,
            ),
          ),
          const SizedBox(width: 12),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                data.username.value,
                style: TextStyle(
                  fontFamily: 'Poppins',
                  fontWeight: FontWeight.bold,
                  fontSize: 16.0,
                  color: themeNotifier.isDarkMode
                      ? Colors.white
                      : Colors.black.withValues(alpha: 0.6),
                ),
              ),
              const SizedBox(height: 2.0),
              Obx(() {
                data.statsVersion.value;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _buildInfoRow(screen.firstInfoString,
                        (data.episodesWatched ?? 0).toString(), theme.primary),
                    _buildInfoRow(screen.secondInfoString,
                        (data.chapterRead ?? 0).toString(), theme.primary),
                  ],
                );
              }),
            ],
          ),
        ],
      ).animate(effects: [
        const SlideEffect(
          begin: Offset(0, 1),
          end: Offset.zero,
          duration: Duration(milliseconds: 200),
        )
      ]),
    );
  }

  Widget _buildInfoRow(String label, String value, Color valueColor) {
    return Row(
      children: [
        Text(
          label,
          style: TextStyle(
            fontFamily: 'Poppins',
            fontSize: 12.0,
            color: themeNotifier.isDarkMode
                ? Colors.white.withValues(alpha: 0.58)
                : Colors.black.withValues(alpha: 0.58),
          ),
        ),
        const SizedBox(width: 4.0),
        Text(
          value,
          style: TextStyle(
            fontFamily: 'Poppins',
            fontWeight: FontWeight.bold,
            fontSize: 12.0,
            color: valueColor,
          ),
        ),
      ],
    );
  }

  Widget get _buildCards {
    return Positioned(
      top: 132.statusBar(),
      left: 8.0,
      right: 8.0,
      child: SlideInAnimation(
        child: Obx(() {
          return Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              MediaCard(
                context,
                screen.firstListTitle.toUpperCase(),
                screen.listImages.value[0] ?? 'https://bit.ly/31bsIHq',
                onTap: () => navigateToPage(
                  context,
                  MediaListScreen(
                    anime: true,
                    id: data.userid ?? 0,
                  ),
                ),
              ),
              MediaCard(
                context,
                screen.secondListTitle.toUpperCase(),
                screen.listImages.value[1] ?? 'https://bit.ly/2ZGfcuG',
                onTap: () => navigateToPage(
                  context,
                  MediaListScreen(
                    anime: false,
                    id: data.userid ?? 0,
                  ),
                ),
              ),
            ],
          );
        }),
      ),
    );
  }

  Widget _buildMediaContent() {
    return Column(
      children: [
        ...screen.mediaContent(context),
        if (screen.paging)
          SizedBox(
            height: 216,
            child: Center(
              child: !screen.loadMore.value && screen.canLoadMore.value
                  ? const CircularProgressIndicator()
                  : const SizedBox(height: 216),
            ),
          ),
      ],
    );
  }
}
