import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:weebverse/Functions/Function.dart';
import 'package:weebverse/Screens/Extensions/ExtensionSettings/SourcePreferenceScreen.dart';
import 'package:weebverse_extension_bridge/Extensions/BridgeSourceMethods.dart';
import 'package:weebverse_extension_bridge/Extensions/ExtensionBridge.dart'
    as eb;
import 'package:weebverse_extension_bridge/weebverse_extension_bridge.dart';

class _StubBridge implements eb.ExtensionBridge {
  final Future<T> Function<T>(String method, Map<String, dynamic> args) handler;

  _StubBridge(this.handler);

  @override
  Future<T> call<T>(String method, Map<String, dynamic> args) =>
      handler<T>(method, args);
}

class _TestBridgeMethods extends BridgeSourceMethods<Source> {
  _TestBridgeMethods(super.source, super.bridge);
}

class _SettingsTestExtensionManager extends GetxController
    implements ExtensionManager {
  @override
  SourceMethods createSourceMethods(Source source) {
    final stubBridge = _StubBridge(<T>(_, _) async => <dynamic>[] as T);
    if (source is CSource) {
      return CloudStreamSourceMethods(source, stubBridge);
    }
    return _TestBridgeMethods(source, stubBridge);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    Get.reset();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('cloudstreamExtensionBridge'),
          null,
        );
  });

  group('CloudStream & Bridge settings crash safety', () {
    test(
      'CloudStreamSourceMethods.openNativeSettings skips channel & returns false when hasSettings is false',
      () async {
        var channelInvoked = false;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel('cloudstreamExtensionBridge'),
              (call) async {
                channelInvoked = true;
                return true;
              },
            );

        final src = CSource(
          id: 'anizone',
          name: 'AniZone',
          hasSettings: false,
          itemType: ItemType.anime,
          sourcePlugin: '/tmp/anizone.cs3',
        );
        final methods = CloudStreamSourceMethods(
          src,
          _StubBridge(<T>(_, _) => throw UnimplementedError()),
        );

        final opened = await methods.openNativeSettings();
        expect(opened, isFalse);
        expect(channelInvoked, isFalse);
      },
    );

    test(
      'BridgeSourceMethods.getPreference returns empty list on bridge error and skips non-Map entries',
      () async {
        final throwingMethods = _TestBridgeMethods(
          Source(id: 'bad', name: 'Bad', itemType: ItemType.anime),
          _StubBridge(<T>(_, _) async {
            throw PlatformException(code: 'ERR', message: 'Boom');
          }),
        );
        expect(await throwingMethods.getPreference(), isEmpty);

        final mixedMethods = _TestBridgeMethods(
          Source(id: 'mixed', name: 'Mixed', itemType: ItemType.anime),
          _StubBridge(<T>(_, _) async {
            return <dynamic>[
              null,
              'corrupt-entry',
              <String, dynamic>{
                'key': 'quality',
                'title': 'Quality',
                'type': 'switch',
                'value': true,
              },
            ] as T;
          }),
        );

        final prefs = await mixedMethods.getPreference();
        expect(prefs, hasLength(1));
        expect(prefs.first.key, 'quality');
      },
    );

    testWidgets(
      'openExtensionSettings handles CSource without settings without crashing',
      (tester) async {
        var channelInvoked = false;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel('cloudstreamExtensionBridge'),
              (call) async {
                channelInvoked = true;
                return false;
              },
            );

        final csNoSettings = CSource(
          id: 'anizone',
          name: 'AniZone',
          hasSettings: false,
          itemType: ItemType.anime,
        );
        late BuildContext capturedContext;

        await tester.pumpWidget(
          GetMaterialApp(
            home: Builder(
              builder: (context) {
                capturedContext = context;
                return const Scaffold(body: SizedBox.shrink());
              },
            ),
          ),
        );

        await openExtensionSettings(capturedContext, csNoSettings);
        await tester.pump();

        expect(find.text("Source doesn't have any settings"), findsOneWidget);
        expect(channelInvoked, isFalse);

        await tester.pumpAndSettle(const Duration(seconds: 5));
        expect(find.text("Source doesn't have any settings"), findsNothing);
      },
    );

    testWidgets(
      'openExtensionSettings handles CSource with failed native open & CdSource cleanly',
      (tester) async {
        var nativeOpenCalls = 0;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel('cloudstreamExtensionBridge'),
              (call) async {
                if (call.method == 'openSettings') {
                  nativeOpenCalls++;
                  return false;
                }
                return null;
              },
            );
        Get.put<ExtensionManager>(_SettingsTestExtensionManager());

        final csFailedOpen = CSource(
          id: 'anikoto',
          name: 'AniKoto',
          hasSettings: true,
          itemType: ItemType.anime,
        );
        final desktopCs = CdSource(
          id: 'streamplay',
          name: 'StreamPlay',
          itemType: ItemType.movie,
        );
        final mangaSource = MSource(
          id: '12345',
          name: 'Test Manga',
          itemType: ItemType.manga,
        );
        late BuildContext capturedContext;

        await tester.pumpWidget(
          GetMaterialApp(
            home: Builder(
              builder: (context) {
                capturedContext = context;
                return const Scaffold(body: SizedBox.shrink());
              },
            ),
          ),
        );

        // Trigger a toast 2s earlier so its 4s auto-dismiss timer fires midway
        // through the settings toast — the newer toast must remain visible.
        snackString('Installed StreamPlay', c: capturedContext);
        await tester.pump(const Duration(seconds: 2));

        await openExtensionSettings(capturedContext, csFailedOpen);
        await tester.pump();
        expect(nativeOpenCalls, Platform.isAndroid ? 1 : 0);
        expect(find.text("Source doesn't have any settings"), findsOneWidget);

        await tester.pump(const Duration(seconds: 2, milliseconds: 500));
        expect(find.text("Source doesn't have any settings"), findsOneWidget);

        await openExtensionSettings(capturedContext, desktopCs);
        await tester.pump();
        expect(find.text("Source doesn't have any settings"), findsOneWidget);

        await openExtensionSettings(capturedContext, mangaSource);
        await tester.pump();
        expect(find.text("Source doesn't have any settings"), findsOneWidget);

        await tester.pumpAndSettle(const Duration(seconds: 5));
        expect(find.text("Source doesn't have any settings"), findsNothing);
      },
    );

    testWidgets(
      'openExtensionSettings displays feedback even outside GetMaterialApp',
      (tester) async {
        final csNoSettings = CSource(
          id: 'anizone',
          name: 'AniZone',
          hasSettings: false,
          itemType: ItemType.anime,
        );
        late BuildContext capturedContext;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) {
                  capturedContext = context;
                  return const SizedBox.shrink();
                },
              ),
            ),
          ),
        );

        await openExtensionSettings(capturedContext, csNoSettings);
        await tester.pump();
        expect(find.text("Source doesn't have any settings"), findsOneWidget);

        await tester.pumpAndSettle(const Duration(seconds: 5));
        expect(find.text("Source doesn't have any settings"), findsNothing);
      },
    );
  });
}
