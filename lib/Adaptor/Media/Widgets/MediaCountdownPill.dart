import 'dart:async';
import 'package:flutter/material.dart';
import '../../../DataClass/Media.dart';

class MediaCountdownPill extends StatefulWidget {
  final Media mediaInfo;

  const MediaCountdownPill({super.key, required this.mediaInfo});

  @override
  State<MediaCountdownPill> createState() => _MediaCountdownPillState();
}

class _MediaCountdownPillState extends State<MediaCountdownPill>
    with WidgetsBindingObserver {
  Timer? _timer;
  bool _isResumed = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _startTimerIfNeeded();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final resumed = state == AppLifecycleState.resumed;
    if (_isResumed == resumed) return;
    _isResumed = resumed;
    if (resumed) {
      _startTimerIfNeeded();
      if (mounted) setState(() {});
    } else {
      _timer?.cancel();
      _timer = null;
    }
  }

  @override
  void didUpdateWidget(covariant MediaCountdownPill oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.mediaInfo.airingAtTimestamp != widget.mediaInfo.airingAtTimestamp ||
        oldWidget.mediaInfo.timeUntilAiring != widget.mediaInfo.timeUntilAiring) {
      _startTimerIfNeeded();
    }
  }

  void _startTimerIfNeeded() {
    _timer?.cancel();
    _timer = null;
    if (!_isResumed) return;
    final remaining = _getRemainingSeconds();
    if (remaining != null && remaining > 0) {
      final interval = remaining > 86400
          ? const Duration(minutes: 5)
          : remaining > 3600
              ? const Duration(seconds: 60)
              : const Duration(seconds: 1);
      _timer = Timer.periodic(interval, (_) {
        if (!mounted) {
          _timer?.cancel();
          _timer = null;
          return;
        }
        final left = _getRemainingSeconds();
        if (left == null || left <= 0) {
          _timer?.cancel();
          _timer = null;
        }
        setState(() {});
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _timer = null;
    super.dispose();
  }

  int? _getRemainingSeconds() {
    // 1. Guard against manga formats
    if (widget.mediaInfo.manga != null) return null;
    final fmt = widget.mediaInfo.format?.toUpperCase();
    if (fmt == 'MANGA' || fmt == 'NOVEL' || fmt == 'ONE_SHOT') return null;

    // 2. Guard against finished / cancelled anime
    final status = widget.mediaInfo.status?.toUpperCase();
    if (status == 'FINISHED' || status == 'CANCELLED') return null;

    // 3. Must be anime
    if (widget.mediaInfo.anime == null) return null;

    // 4. Guard against already reached total episodes
    final total = widget.mediaInfo.anime!.totalEpisodes;
    final nextEp = widget.mediaInfo.anime!.nextAiringEpisode;
    if (total != null && total > 0 && nextEp != null && nextEp >= total) {
      return null;
    }

    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    int? targetSec;

    // 5. Check absolute timestamp
    if (widget.mediaInfo.airingAtTimestamp != null &&
        widget.mediaInfo.airingAtTimestamp! > 0) {
      final raw = widget.mediaInfo.airingAtTimestamp!;
      targetSec = raw > 10000000000 ? (raw ~/ 1000) : raw;
    }

    // 6. Fallback to timeUntilAiring
    if (targetSec == null &&
        widget.mediaInfo.timeUntilAiring != null &&
        widget.mediaInfo.timeUntilAiring! > 0) {
      final timeVal = widget.mediaInfo.timeUntilAiring!;
      if (timeVal > 1000000000000) {
        // Epoch milliseconds (13 digits)
        targetSec = timeVal ~/ 1000;
      } else if (timeVal > 1000000000) {
        // Epoch seconds (10 digits)
        targetSec = timeVal;
      } else {
        // Relative duration in milliseconds
        final deltaSec = timeVal ~/ 1000;
        if (deltaSec > 0) {
          targetSec = nowSec + deltaSec;
        }
      }
      if (targetSec != null) {
        widget.mediaInfo.airingAtTimestamp = targetSec;
      }
    }

    if (targetSec == null) return null;
    final diff = targetSec - nowSec;
    return diff > 0 ? diff : null;
  }

  @override
  Widget build(BuildContext context) {
    if (widget.mediaInfo.cameFromContinue != true &&
        widget.mediaInfo.cameFromHome != true) {
      return const SizedBox.shrink();
    }

    final diffSec = _getRemainingSeconds();
    if (diffSec == null || diffSec <= 0) {
      return const SizedBox.shrink();
    }

    final days = diffSec ~/ 86400;
    final hours = (diffSec % 86400) ~/ 3600;
    final minutes = (diffSec % 3600) ~/ 60;
    final seconds = diffSec % 60;

    String epText;
    final relation = widget.mediaInfo.relation?.trim();
    if (relation != null &&
        relation.startsWith(RegExp(r'^(Ep|Episode)', caseSensitive: false))) {
      epText = relation.replaceAll('_', ' ');
    } else if (widget.mediaInfo.anime?.nextAiringEpisode != null &&
        widget.mediaInfo.anime!.nextAiringEpisode! >= 0) {
      epText = 'Ep ${(widget.mediaInfo.anime!.nextAiringEpisode! + 1)}';
    } else {
      epText = 'Next Ep';
    }

    String countdownText;
    if (days > 0) {
      countdownText = '$epText • ${days}d ${hours}h';
    } else if (hours > 0) {
      countdownText = '$epText • ${hours}h ${minutes}m';
    } else {
      countdownText = '$epText • ${minutes}m ${seconds}s';
    }

    return Positioned(
      top: 6,
      left: 6,
      right: 6,
      child: Center(
        child: RepaintBoundary(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8.0, vertical: 3.0),
            decoration: BoxDecoration(
              color: const Color(0xB30F0F13), // Saikou bg_countdown_pill #b30f0f13
              borderRadius: BorderRadius.circular(16.0),
              border: Border.all(
                color: const Color(0x26FFFFFF), // Saikou stroke #26ffffff
                width: 1.0,
              ),
            ),
            child: Text(
              countdownText,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontFamily: 'Poppins',
                fontSize: 9.0,
                fontWeight: FontWeight.w600,
                color: Colors.white,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
