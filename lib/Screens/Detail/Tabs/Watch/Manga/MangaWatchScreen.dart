import 'package:weebverse/Screens/Detail/Tabs/Watch/BaseParser.dart';
import 'package:weebverse_extension_bridge/weebverse_extension_bridge.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../../../Adaptor/Chapter/ChapterAdaptor.dart';
import '../../../../../DataClass/Media.dart';
import '../../../../../Theme/LanguageSwitcher.dart';
import '../BaseWatchScreen.dart';
import 'MangaParser.dart';
import 'Widget/BuildChunkSelector.dart';
import 'Widget/ContinueCard.dart';

class MangaWatchScreen extends StatefulWidget {
  final Media mediaData;

  const MangaWatchScreen({super.key, required this.mediaData});

  @override
  MangaWatchScreenState createState() => MangaWatchScreenState();
}

class MangaWatchScreenState extends BaseWatchScreen<MangaWatchScreen> {
  late MangaParser _viewModel;
  final RxInt _selectedChunkIndex = (-1).obs;
  List<DEpisode>? _lastChunkedChapterList;

  @override
  Media get mediaData => widget.mediaData;

  @override
  BaseParser get viewModel => _viewModel;

  @override
  void initState() {
    super.initState();
    _viewModel = Get.put(MangaParser(), tag: 'manga_${widget.mediaData.id}');
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _viewModel.init(widget.mediaData);
    });
  }

  @override
  get widgetList => [_buildChapterList()];

  Widget _buildChapterList() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildTitle(),
        Obx(() {
          var chapterList = _viewModel.chapterList.value;
          if (chapterList == null) {
            return const Center(child: CircularProgressIndicator());
          }
          if (chapterList.isEmpty) {
            if (_viewModel.error.value?.type == ErrorType.Cloudflare) {
              return buildCloudflareErrorCard(context);
            }
            return Center(
              child: Text(
                _viewModel.error.value?.message ?? "No chapters found",
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurface,
                  fontWeight: FontWeight.bold,
                ),
              ),
            );
          }
          widget.mediaData.manga?.chapters = chapterList;
          var (chunks, initChunkIndex) = buildChunks(
              context, chapterList, widget.mediaData.userProgress.toString());

          var selectedChapter = chapterList.firstWhereOrNull((element) =>
              element.episodeNumber ==
              ((widget.mediaData.userProgress ?? 0) + 1).toString());

          if (!identical(_lastChunkedChapterList, chapterList) ||
              _selectedChunkIndex.value < 0 ||
              _selectedChunkIndex.value >= chunks.length) {
            _lastChunkedChapterList = chapterList;
            _selectedChunkIndex.value = initChunkIndex.value;
          }

          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ContinueCard(
                mediaData: widget.mediaData,
                chapter: selectedChapter,
                source: _viewModel.source.value!,
              ),
              buildChunkSelector(
                context,
                chunks,
                _selectedChunkIndex,
                _viewModel.reversed,
              ),
              Container(
                margin: const EdgeInsets.symmetric(horizontal: 18, vertical: 4),
                child: Obx(() {
                  List<List<DEpisode>> reversed = _viewModel.reversed.value
                      ? chunks
                          .map((element) => element.reversed.toList())
                          .toList()
                      : chunks;

                  final safeIndex = _selectedChunkIndex.value
                      .clamp(0, reversed.isEmpty ? 0 : reversed.length - 1);

                  return ChapterAdaptor(
                    type: _viewModel.viewType.value,
                    source: _viewModel.source.value!,
                    chapterList: reversed[safeIndex],
                    mediaData: widget.mediaData,
                  );
                }),
              )
            ],
          );
        })
      ],
    );
  }

  Widget _buildTitle() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 2),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: Obx(
              () => Text(
                getString.chapter(_viewModel.chapterList.value?.length ?? 1),
                style: const TextStyle(
                  fontFamily: 'Poppins',
                  fontWeight: FontWeight.bold,
                  fontSize: 16,
                ),
                overflow: TextOverflow.ellipsis,
                maxLines: 1,
              ),
            ),
          ),
          IconButton(
            onPressed: () => _viewModel.settingsDialog(context, mediaData),
            icon: Icon(
              Icons.menu_rounded,
              color: Theme.of(context).colorScheme.onSurface,
            ),
          ),
        ],
      ),
    );
  }
}
