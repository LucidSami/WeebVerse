import 'package:weebverse/Functions/Extensions.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../Functions/Function.dart';
import '../../Theme/ThemeManager.dart';

abstract class BaseMediaScreen extends GetxController {
  var page = 1;
  var scrollToTop = false.obs;
  var loadMore = true.obs;
  var canLoadMore = true.obs;
  var running = true.obs;
  var scrollController = ScrollController();
  var initialLoad = false;

  List<Widget> mediaContent(BuildContext context);

  int get refreshID;

  bool get paging => true;

  Future<void> loadAll({bool force = false});

  Future<void>? loadNextPage() => null;
  Future<void>? _activeLoadFuture;
  bool _pendingReload = false;
  bool _pendingForce = false;
  DateTime _lastLoadFinishedAt = DateTime.fromMillisecondsSinceEpoch(0);

  Future<void> refreshData({bool force = false, bool fromSignal = false}) async {
    if (_activeLoadFuture != null) {
      // Coalesce concurrent triggers into at most one trailing reload instead of stacking loops.
      _pendingReload = true;
      _pendingForce = _pendingForce || force;
      await _activeLoadFuture;
      return;
    }

    if (fromSignal &&
        DateTime.now().difference(_lastLoadFinishedAt).inMilliseconds < 3000) {
      Refresh.activity[refreshID]?.value = false;
      return;
    }

    _activeLoadFuture = _runLoadLoop(force);
    try {
      await _activeLoadFuture;
    } finally {
      _activeLoadFuture = null;
    }
  }

  Future<void> _runLoadLoop(bool initialForce) async {
    bool nextForce = initialForce;
    while (true) {
      _pendingReload = false;
      _pendingForce = false;
      running.value = false;
      try {
        await loadAll(force: nextForce).timeout(const Duration(seconds: 30), onTimeout: () {
          debugPrint("loadAll timed out for refreshID: $refreshID");
        });
      } catch (e, s) {
        debugPrint("Error in loadAll (refreshID: $refreshID): $e\n$s");
      } finally {
        initialLoad = true;
        _lastLoadFinishedAt = DateTime.now();
        final live = Refresh.activity[refreshID];
        if (live != null && !_pendingReload) {
          live.value = false;
        }
        running.value = true;
      }
      if (!_pendingReload) break;
      nextForce = _pendingForce;
    }
  }

  @override
  void onInit() {
    super.onInit();
    if (initialLoad) return;
    scrollController.addListener(scrollListener);
    final live = Refresh.getOrPut(refreshID, false);
    ever(live, (shouldRefresh) async {
      if (shouldRefresh) {
        await refreshData(force: initialLoad, fromSignal: true);
      }
    });
    live.value = true;
  }

  bool _canScroll() {
    final maxScrollExtent = scrollController.position.maxScrollExtent;
    final currentScroll = scrollController.offset;
    return currentScroll > (maxScrollExtent * 0.1);
  }

  Future<void> scrollListener() async {
    if (!scrollController.hasClients) return;
    var scroll = scrollController.position;
    if (initialLoad &&
        running.value &&
        scroll.maxScrollExtent > 0 &&
        scroll.pixels >= scroll.maxScrollExtent - 50 &&
        loadMore.value) {
      loadMore.value = false;
      if (canLoadMore.value) {
        await loadNextPage();
      } else if (page > 1) {
        snackString('End of list reached');
      }
    }
    scrollToTop.value = _canScroll();
  }

  Widget buildScrollToTopButton(BuildContext context) {
    return Positioned(
      bottom: context.isPhone ? 72.0 + 32.bottomBar() : 64,
      left: 0,
      right: 0,
      child: Obx(
        () => scrollToTop.value
            ? Center(
                child: ThemedContainer(
                  context: context,
                  borderRadius: BorderRadius.circular(64.0),
                  padding: const EdgeInsets.all(4),
                  child: IconButton(
                    icon: const Icon(Icons.arrow_upward),
                    onPressed: () => scrollController.animateTo(
                      0,
                      duration: const Duration(milliseconds: 500),
                      curve: Curves.easeInOut,
                    ),
                  ),
                ),
              )
            : const SizedBox(),
      ),
    );
  }
}
