import 'package:flutter/foundation.dart';

import 'weebverse_extension_bridge.dart';

class Logger {
  static void log(String message, {bool show = false}) {
    try {
      WeebVerseExtensionBridge.context.onLog(message, show);
    } catch (_) {
      debugPrint(message);
    }
  }
}
