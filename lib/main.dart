import 'dart:async';
import 'dart:io';

import 'package:app_links/app_links.dart';
import 'package:weebverse/Functions/Extensions.dart';
import 'package:weebverse/Functions/Function.dart';
import 'package:weebverse/Screens/Anime/Player/MpvConfig.dart';
import 'package:weebverse/Screens/Anime/Player/SubtitleFetcher.dart';
import 'package:weebverse/Screens/Anime/Player/VideoCacheManager.dart';
import 'package:weebverse/Screens/Login/LoginScreen.dart';
import 'package:weebverse/Screens/Manga/MangaScreen.dart';
import 'package:weebverse_extension_bridge/weebverse_extension_bridge.dart';
import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:get/get.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:isar_community/isar.dart';
import 'package:media_kit/media_kit.dart';
import 'package:provider/provider.dart';
import 'package:receive_sharing_intent/receive_sharing_intent.dart';
import 'package:rhttp/rhttp.dart';

import 'Api/Simkl/SimklService.dart';
import 'Api/TypeFactory.dart';
import 'Functions/AppShortcuts.dart';
import 'Functions/string_extensions.dart';
import 'NetworkManager/NetworkBridge.dart';
import 'NetworkManager/NetworkManager.dart';
import 'Preferences/PrefManager.dart';
import 'Screens/Anime/AnimeScreen.dart';
import 'Screens/Detail/Tabs/Watch/Functions/CloudflareHelper.dart';
import 'Screens/Error/ErrorScreen.dart';
import 'Screens/Home/HomeScreen.dart';
import 'Screens/HomeNavBar.dart';
import 'Screens/HomeNavbarMobile.dart';
import 'Screens/Onboarding/OnboardingScreen.dart';
import 'Screens/Settings/SettingsPlayerScreen.dart';
import 'Services/MediaService.dart';
import 'Services/ServiceSwitcher.dart';
import 'Theme/ThemeManager.dart';
import 'Theme/ThemeProvider.dart';
import 'l10n/app_localizations.dart';
import 'logger.dart';

late Isar isar;

void main(List<String> args) async {
  runZonedGuarded(
    () async {
      WidgetsFlutterBinding.ensureInitialized();
      PaintingBinding.instance.imageCache.maximumSize = 250;
      PaintingBinding.instance.imageCache.maximumSizeBytes = 100 * 1024 * 1024;
      FlutterError.onError = (FlutterErrorDetails details) {
        if (isBenignPlatformError(details.exception) ||
            isBenignPlatformError(details.toString())) {
          debugPrint('Ignored benign platform error: ${details.exception}');
          return;
        }
        FlutterError.presentError(details);
        handleError(
          details.exception,
          details.stack,
          other: details.toString(),
          softCrash: true,
        );
      };
      PlatformDispatcher.instance.onError = (error, stack) {
        if (isBenignPlatformError(error)) {
          debugPrint('Ignored benign platform error: $error');
          return true;
        }
        handleError(error, stack);
        return true;
      };
      ErrorWidget.builder = (FlutterErrorDetails details) {
        return ErrorScreen(
          error: details.exception.toString(),
          stackTrace: details.stack?.toString() ?? details.toString(),
          softCrash: true,
        );
      };
      Get.log = (text, {isError = false}) => debugPrint(text);
      try {
        await init();
        runApp(
          MultiProvider(
            providers: [
              ChangeNotifierProvider(create: (_) => ThemeNotifier()),
              ChangeNotifierProvider(create: (_) => MediaServiceProvider()),
            ],
            child: const MyApp(),
          ),
        );
      } catch (error, stackTrace) {
        debugPrint('Fatal startup initialization error: $error\n$stackTrace');
        runApp(
          MaterialApp(
            debugShowCheckedModeBanner: false,
            home: ErrorScreen(
              error: error.toString(),
              stackTrace: stackTrace.toString(),
              softCrash: false,
            ),
          ),
        );
      }
    },
    (error, stackTrace) {
      debugPrint('Uncaught error: $error\n$stackTrace');
    },
    zoneSpecification: ZoneSpecification(
      print: (Zone self, ZoneDelegate parent, Zone zone, String line) {
        Logger.log(line);
        parent.print(zone, line);
      },
    ),
  );
}

Future init() async {
  await Rhttp.init();
  await PrefManager.init();
  final client = Get.put(NetworkManager());
  final cookieManager = client.cookieManager;
  unawaited(client.initUserAgent());

  Completer<bool>? activeCloudflareSolve;
  WeebVerseRuntimeBridge.onSolveCloudflare = (url) async {
    final existing = activeCloudflareSolve;
    if (existing != null && !existing.isCompleted) {
      return existing.future;
    }
    final context = Get.context;
    if (context == null || !context.mounted) return false;
    final completer = activeCloudflareSolve = Completer<bool>();
    try {
      final solved = await CloudflareHelper.openBypass(context, url: url);
      completer.complete(solved);
      return solved;
    } catch (_) {
      if (!completer.isCompleted) completer.complete(false);
      return false;
    } finally {
      if (identical(activeCloudflareSolve, completer)) {
        activeCloudflareSolve = null;
      }
    }
  };

  await WeebVerseExtensionBridge.init(
    getDirectory: PrefManager.getDirectory,
    isarInstance: PrefManager.weebversePreferences,
    http: client.compatibleClient,
    network: AppBridgeNetwork(cookieManager),
    onLog: (message, show) {
      debugPrint("[Bridge LOGS] $message");
      if (show) {
        snackString(message);
      }
    },
  );

  try {
    await Logger.init();
  } catch (e) {
    debugPrint('Logger.init failed: $e');
  }
  try {
    await MpvConf.init();
  } catch (e) {
    debugPrint('MpvConf.init failed: $e');
  }
  unawaited(VideoCacheManager().purgeMpvCacheOnStartup());
  unawaited(SubtitleFetcher.purgeAllOnStartup());
  MediaService.init();
  TypeFactory.init();

  try {
    MediaKit.ensureInitialized();
  } catch (e) {
    debugPrint('MediaKit.ensureInitialized failed: $e');
  }
  try {
    await initializeDateFormatting();
  } catch (e) {
    debugPrint('initializeDateFormatting failed: $e');
  }

  initDeepLinkListener();
  initIntentListener();
}

void initIntentListener() async {
  if (!Platform.isAndroid) return;

  final intent = ReceiveSharingIntent.instance;

  void handleFiles(List<SharedMediaFile> files) {
    if (files.isEmpty) return;

    final videos = files
        .where((f) => f.path.isMediaVideo())
        .map((f) => f.path)
        .toList();

    if (videos.isEmpty) return;

    openPlayer(Get.context!, videos);
  }

  intent.getMediaStream().listen(handleFiles);

  final initialFiles = await intent.getInitialMedia();
  if (initialFiles.isNotEmpty) {
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => handleFiles(initialFiles),
    );
    await intent.reset();
  }
}

void initDeepLinkListener() async {
  try {
    final appLink = AppLinks();
    try {
      final initialUri = await appLink.getInitialLink();
      if (initialUri != null) _handleDeepLink(initialUri);
    } catch (err) {
      debugPrint('Error getting initial deep link: $err');
    }

    appLink.uriLinkStream.listen(
      (uri) => _handleDeepLink(uri),
      onError: (err) => debugPrint('Error opening deep link: $err'),
    );
  } catch (err) {
    debugPrint('AppLinks initialization skipped: $err');
  }
}

void _handleDeepLink(Uri uri) {
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'cloudstreamrepo' && uri.host != "add-repo") return;
  bool isRepoAdded = false;
  ItemType targetType = ItemType.anime;
  if (scheme == 'cloudstreamrepo' && Get.context != null) {
    try {
      final active =
          Provider.of<MediaServiceProvider>(Get.context!, listen: false)
              .currentService;
      if (active is SimklService) {
        targetType = ItemType.movie;
      }
    } catch (_) {}
  }
  final manager = Get.find<ExtensionManager>().managers;
  for (final handler in manager) {
    if (handler.schemes.contains(scheme)) {
      if (scheme == 'cloudstreamrepo') {
        handler.handleSchemeForType(uri, targetType);
      } else {
        handler.handleSchemes(uri);
      }
      isRepoAdded = true;
      break;
    }
  }
  snackString(
    isRepoAdded
        ? "Added Repo Links Successfully!"
        : "Missing or invalid parameters in the link.",
  );
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    final themeManager = Provider.of<ThemeNotifier>(context);
    final isDarkMode = themeManager.isDarkMode;
    SystemChrome.setSystemUIOverlayStyle(
      const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        systemNavigationBarColor: Colors.transparent,
        systemNavigationBarDividerColor: Colors.transparent,
      ),
    );
    return Listener(
      onPointerDown: (event) {
        if (event.buttons == kBackMouseButton) {
          if (Navigator.canPop(Get.context!)) Get.back();
        }
      },
      child: Focus(
        autofocus: true,
        focusNode: FocusNode(),
        onKeyEvent: (_, event) => appShortcuts(event, context)
            ? KeyEventResult.handled
            : KeyEventResult.ignored,
        child: DynamicColorBuilder(
          builder: (ColorScheme? lightDynamic, ColorScheme? darkDynamic) {
            return GetMaterialApp(
              localizationsDelegates: const [
                AppLocalizations.delegate,
                GlobalMaterialLocalizations.delegate,
                GlobalWidgetsLocalizations.delegate,
                GlobalCupertinoLocalizations.delegate,
              ],
              supportedLocales: AppLocalizations.supportedLocales,
              locale: Locale(loadData(PrefName.defaultLanguage)),
              title: 'WeebVerse',
              themeMode: isDarkMode ? ThemeMode.dark : ThemeMode.light,
              debugShowCheckedModeBanner: false,
              enableLog: true,
              theme: getTheme(lightDynamic, themeManager),
              darkTheme: getTheme(darkDynamic, themeManager),
              home: !loadCustomData("initialLoaded", defaultValue: false)!
                  ? const MainScreen()
                  : const OnboardingScreen(),
            );
          },
        ),
      ),
    );
  }
}

class MainScreen extends StatefulWidget {
  const MainScreen({super.key});

  @override
  MainScreenState createState() => MainScreenState();
}

late FloatingBottomNavBar navbar;

class MainScreenState extends State<MainScreen> {
  final _selectedIndex = 1.obs;

  void _onTabSelected(int index) => _selectedIndex.value = index;

  @override
  void dispose() {
    WeebVerseExtensionBridge.dispose();
    super.dispose();
  }

  Widget get _navbar {
    return Obx(() {
      navbar = FloatingBottomNavBarMobile(
        selectedIndex: _selectedIndex.value,
        onTabSelected: _onTabSelected,
      );
      return navbar;
    });
  }

  Widget _buildBody(MediaService service) {
    return Obx(() {
      final navItems = service.navBarItem;
      if (_selectedIndex.value < 0 || _selectedIndex.value >= navItems.length) {
        return const SizedBox();
      }

      switch (_selectedIndex.value) {
        case 0:
          return const AnimeScreen();
        case 1:
          return service.data.token.value.isNotEmpty
              ? const HomeScreen()
              : const LoginScreen();
        case 2:
          return const MangaScreen();
        default:
          return const SizedBox();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final service = context.currentService();
    return Scaffold(
      resizeToAvoidBottomInset: false,
      body: Stack(
        children: [
          Row(
            children: [
              if (!context.isPhone) SizedBox(width: 100, child: _navbar),
              Expanded(child: _buildBody(service)),
            ],
          ),
          if (context.isPhone) _navbar,
          Positioned(
            bottom: 92.bottomBar(),
            right: 12,
            child: GestureDetector(
              onTap: () => service.searchScreen?.onSearchIconClick(context),
              child: ThemedContainer(
                context: context,
                child: Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(16.0),
                  ),
                  child: const Icon(Icons.search),
                ),
                borderRadius: BorderRadius.circular(16.0),
                padding: const EdgeInsets.all(4.0),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
