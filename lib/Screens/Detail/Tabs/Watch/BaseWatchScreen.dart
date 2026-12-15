import 'package:weebverse/DataClass/Media.dart';
import 'package:weebverse/Theme/LanguageSwitcher.dart';
import 'package:weebverse_extension_bridge/weebverse_extension_bridge.dart';
import 'package:flutter/material.dart';
import 'package:get/get_state_manager/src/rx_flutter/rx_obx_widget.dart';

import '../../../../Functions/Function.dart';
import '../../../../Preferences/PrefManager.dart';
import '../../Widgets/Releasing.dart';
import 'BaseParser.dart';
import 'Functions/CloudflareHelper.dart';
import 'Widgets/SourceSelector.dart';

abstract class BaseWatchScreen<T extends StatefulWidget> extends State<T> {
  BaseParser get viewModel;

  Media get mediaData;

  List<Widget> widgetList = [];

  void onSourceChange(Source source) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      setState(() {
        viewModel.source.value = source;
        viewModel.clearMediaContent();
        viewModel.searchMedia(source, mediaData);
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!viewModel.sourcesLoaded.value) {
      viewModel.initSourceList(mediaData);
    }
    return Obx(() {
      if (viewModel.sourcesLoaded.value == false) {
        return const Center(child: CircularProgressIndicator());
      }

      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ...releasingIn(mediaData, context),
          _buildContent(),
          Container(
            constraints: const BoxConstraints(
              minHeight: 300,
            ),
            child: Column(
              children: [
                if (viewModel.source.value != null)
                  ...widgetList
                else
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      vertical: 16.0,
                      horizontal: 32.0,
                    ),
                    child: Center(
                      child: Text(
                        '${getString.installSourceToStart} ${mediaData.anime != null ? getString.watching : getString.reading}',
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                        ),
                        textAlign: TextAlign.center,
                        overflow: TextOverflow.ellipsis,
                        maxLines: 2,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      );
    });
  }

  Widget _buildContent() {
    var theme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16.0, horizontal: 32.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ..._buildYouTubeButton(),
          Obx(() {
            return Text(
              viewModel.status.value ?? '',
              style: TextStyle(
                color: theme.onSurface,
                fontWeight: FontWeight.bold,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            );
          }),
          const SizedBox(height: 12),
          Obx(() {
            return SourceSelector(
              currentSource: viewModel.source.value,
              onSourceChange: onSourceChange,
              mediaData: mediaData,
              sourceList: viewModel.sourceList.value,
              reload: () {
                final active = viewModel.source.value;
                if (active != null) {
                  viewModel.clearResponseCache(active, mediaData);
                }
              },
              onProviderChange: (managerId) {
                final itemType = BaseParser.itemTypeForMedia(mediaData);
                viewModel.switchManager(itemType, managerId, mediaData);
              },
            );
          }),
          const SizedBox(height: 16),
          if (viewModel.source.value != null)
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              spacing: 12,
              children: [
                _buildCloudflareButton(),
                _buildWrongTitle(),
              ],
            ),
        ],
      ),
    );
  }

  Future<void> openCloudflareVerification() async {
    final activeSource = viewModel.source.value;
    if (activeSource == null) return;
    final normalized = CloudflareHelper.resolveUrl(
      viewModel.error.value?.challengeUrl ?? viewModel.selectedMedia.value?.url,
      baseUrl: activeSource.baseUrl,
    );
    if (normalized == null) {
      snackString('No website URL available for ${activeSource.name}');
      return;
    }
    final verified = await CloudflareHelper.openBypass(
      context,
      url: normalized,
      title: activeSource.name,
    );
    if (verified && mounted) {
      await viewModel.retryAfterCloudflare(mediaData);
    }
  }

  Widget _buildCloudflareButton() {
    final theme = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: openCloudflareVerification,
      child: Tooltip(
        message: 'Verify Cloudflare / Bypass',
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.shield_outlined, size: 16, color: theme.primary),
              const SizedBox(width: 4),
              Text(
                'Bypass',
                style: TextStyle(
                  color: theme.primary,
                  fontWeight: FontWeight.w600,
                  fontSize: 13,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget buildCloudflareErrorCard(BuildContext context) {
    final theme = Theme.of(context).colorScheme;
    final sourceName = viewModel.source.value?.name ?? 'this extension';
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: theme.surfaceContainerHighest.withValues(alpha: 0.55),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: theme.outline.withValues(alpha: 0.3)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.shield_outlined, size: 42, color: theme.primary),
            const SizedBox(height: 10),
            const Text(
              'Cloudflare Verification Required',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 6),
            Text(
              'Complete the security check for $sourceName and retry automatically.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: theme.onSurfaceVariant),
            ),
            const SizedBox(height: 14),
            FilledButton.icon(
              onPressed: openCloudflareVerification,
              icon: const Icon(Icons.verified_user_rounded),
              label: const Text('Verify & Retry'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildWrongTitle() {
    var theme = Theme.of(context).colorScheme;
    return GestureDetector(
      onTap: () => viewModel.wrongTitle(context, mediaData, null),
      child: Text(
        getString.wrongTitle,
        style: TextStyle(
          color: theme.secondary,
          fontWeight: FontWeight.bold,
          fontSize: 14,
          decoration: TextDecoration.underline,
          decorationColor: theme.secondary,
          textBaseline: TextBaseline.alphabetic,
        ),
      ),
    );
  }

  List<Widget> _buildYouTubeButton() {
    if (mediaData.anime?.youtube == null || !loadData(PrefName.showYtButton)) {
      return [];
    }

    return [
      SizedBox(
        height: 48,
        child: ElevatedButton(
          onPressed: () => openLinkInBrowser(mediaData.anime!.youtube!),
          style: ElevatedButton.styleFrom(
            backgroundColor: const Color(0xFFFF0000),
            padding: EdgeInsets.zero,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12.0),
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(Icons.play_circle_fill, color: Colors.white),
              const SizedBox(width: 8),
              Text(
                getString.youTube,
                style: const TextStyle(
                  fontFamily: 'Poppins',
                  fontWeight: FontWeight.bold,
                  color: Colors.white,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
      ),
      const SizedBox(height: 32),
    ];
  }
}
