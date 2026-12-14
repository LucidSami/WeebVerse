import 'package:weebverse/Adaptor/Chapter/ChapterAdaptor.dart';
import 'package:weebverse/DataClass/Media.dart';
import 'package:weebverse/Functions/Extensions.dart';
import 'package:weebverse/Preferences/IsarDataClasses/DefaultReaderSettings/DafaultReaderSettings.dart';
import 'package:weebverse_extension_bridge/weebverse_extension_bridge.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../Preferences/PrefManager.dart';
import '../../../Services/MediaService.dart';
import '../../../Widgets/CustomBottomDialog.dart';
import '../../Detail/Tabs/Watch/Functions/ChapterOrdering.dart';
import '../../Settings/SettingsReaderScreen.dart';
import 'Reader.dart';

class ReaderController extends StatefulWidget {
  final MediaReaderState reader;

  const ReaderController({
    super.key,
    required this.reader,
  });

  @override
  State<ReaderController> createState() => _ReaderControllerState();
}

class _ReaderControllerState extends State<ReaderController> {
  late Media media;
  late Source source;
  late List<PageUrl> pages;
  late DEpisode currentChapter;

  Worker? _currentPageWorker;

  @override
  void initState() {
    super.initState();
    media = widget.reader.widget.media;
    currentChapter = widget.reader.widget.currentChapter;
    var sourceName = MediaService.serviceForMedia(
      media,
      context.currentService(listen: false),
    ).getName;
    var key = "${media.id}-${currentChapter.episodeNumber}-$sourceName";
    pages = widget.reader.widget.pages;
    source = widget.reader.widget.source;
    var page = loadCustomData<int>("$key-current") ?? 1;
    page = page.clamp(1, pages.isEmpty ? 1 : pages.length);
    widget.reader.currentPage.value = page;

    Future.delayed(const Duration(milliseconds: 100), () {
      if (!mounted) return;
      if (media.settings.readerSettings.layoutType == LayoutType.Paged) {
        if (widget.reader.pageController.hasClients) {
          widget.reader.pageController.jumpToPage(page - 1);
        }
      } else {
        widget.reader.itemScrollController.jumpTo(index: page - 1);
      }
    });

    _currentPageWorker = ever(widget.reader.currentPage, (int page) {
      saveCustomData("$key-current", page);
    });
  }

  @override
  void dispose() {
    _currentPageWorker?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Container(
          height: 124,
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Colors.black.withOpacity(0.9),
                Colors.black.withOpacity(0.5),
                Colors.black.withOpacity(0.0),
              ],
            ),
          ),
          padding: const EdgeInsets.all(16),
          child: _buildTopControls(),
        ),
        Column(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            Container(
              height: 124,
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.black.withOpacity(0.0),
                    Colors.black.withOpacity(0.5),
                    Colors.black.withOpacity(0.9),
                  ],
                ),
              ),
              padding: const EdgeInsets.all(16),
              child: _buildBottomControls(),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildTopControls() {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        InkWell(
          onTap: () => Navigator.pop(context),
          child: const Padding(
            padding: EdgeInsets.only(top: 5.0),
            child: Icon(
              Icons.arrow_back_ios_new_rounded,
              color: Colors.white,
            ),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                alignment: Alignment.topLeft,
                child: Text(
                  currentChapter.name ??
                      "Chapter ${currentChapter.episodeNumber}",
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Container(
                alignment: Alignment.topLeft,
                child: Text(
                  media.mainName(),
                  style: const TextStyle(
                    color: Color.fromARGB(255, 190, 190, 190),
                    fontSize: 13,
                    overflow: TextOverflow.ellipsis,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
        _buildControlButton(
          icon: Icons.collections_bookmark_rounded,
          color: Colors.white,
          onPressed: () {},
        ),
        const SizedBox(width: 12),
        _buildControlButton(
          icon: Icons.settings,
          color: Colors.white,
          onPressed: () {
            showCustomBottomDialog(
              context,
              CustomBottomDialog(
                title: 'Reader Settings',
                viewList: [
                  StatefulBuilder(
                    builder: (context, state) => Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: readerSettings(
                          context,
                          widget.reader.setState,
                          media: media,
                          dialogSetState: state,
                        ),
                      ),
                    ),
                  )
                ],
              ),
            );
          },
        ),
      ],
    );
  }

  Widget _buildBottomControls() {
    var chapterList = media.manga?.chapters?.toList() ?? const <DEpisode>[];
    var previous = ChapterOrdering.adjacent(chapterList, currentChapter, -1);
    var next = ChapterOrdering.adjacent(chapterList, currentChapter, 1);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        if (!media.settings.readerSettings.hideScrollbar == true &&
            pages.length > 1)
          Obx(
            () {
              if (pages.length <= 1) {
                return const SizedBox.shrink();
              }
              final int totalPages = pages.length;
              final double maxPage = totalPages.toDouble();
              final double clampedValue = widget.reader.currentPage.value
                  .toDouble()
                  .clamp(1.0, maxPage);
              final int divisions = totalPages - 1;

              return SizedBox(
                height: 42,
                child: Container(
                  decoration: BoxDecoration(
                    color: Colors.black.withOpacity(0.6),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  child: SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      thumbColor: Theme.of(context).colorScheme.primary,
                      activeTrackColor: Theme.of(context).colorScheme.primary,
                      inactiveTrackColor:
                          const Color.fromARGB(255, 121, 121, 121),
                      thumbShape:
                          const RoundSliderThumbShape(enabledThumbRadius: 6),
                      overlayShape: SliderComponentShape.noOverlay,
                      trackShape: const RoundedRectSliderTrackShape(),
                    ),
                    child: Slider(
                      value: clampedValue,
                      min: 1.0,
                      max: maxPage,
                      divisions: divisions > 0 ? divisions : null,
                      onChanged: (value) {
                        final pageNum = value.round().clamp(1, totalPages);
                        widget.reader.currentPage.value = pageNum;
                        if (media.settings.readerSettings.layoutType ==
                            LayoutType.Paged) {
                          if (widget.reader.pageController.hasClients) {
                            widget.reader.pageController
                                .jumpToPage(pageNum - 1);
                          }
                        } else {
                          widget.reader.itemScrollController.jumpTo(
                            index: pageNum - 1,
                          );
                        }
                      },
                    ),
                  ),
                ),
              );
            },
          ),
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              SizedBox(
                width: (MediaQuery.of(context).size.width - 48) * 0.5,
                child: Visibility(
                  visible: previous != null,
                  child: Row(
                    children: [
                      _buildControlButton(
                        icon: Icons.skip_previous_rounded,
                        color: Colors.white,
                        onPressed: () {
                          onChapterClick(
                            context,
                            previous!,
                            source,
                            media,
                            null,
                            replaceCurrentRoute: true,
                          );
                        },
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          previous?.name?.toString() ??
                              "Chapter ${previous?.episodeNumber}",
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 14,
                            fontWeight: FontWeight.bold,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              SizedBox(
                width: (MediaQuery.of(context).size.width - 48) * 0.5,
                child: Visibility(
                  visible: next != null,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      Expanded(
                        child: Text(
                          next?.name?.toString() ??
                              "Chapter ${next?.episodeNumber}",
                          textAlign: TextAlign.right,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 14,
                            fontWeight: FontWeight.bold,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 12),
                      _buildControlButton(
                        icon: Icons.skip_next_rounded,
                        color: Colors.white,
                        onPressed: () {
                          onChapterClick(
                            context,
                            next!,
                            source,
                            media,
                            null,
                            replaceCurrentRoute: true,
                          );
                        },
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        if (!media.settings.readerSettings.hidePageNumber == true)
          Obx(
            () {
              return Center(
                child: Text(
                  "${widget.reader.currentPage}/${pages.length}",
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              );
            },
          ),
      ],
    );
  }

  Widget _buildControlButton({
    required IconData icon,
    required VoidCallback onPressed,
    double size = 24,
    Color color = Colors.white,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onPressed,
      child: Icon(icon, color: color, size: size),
    );
  }
}
