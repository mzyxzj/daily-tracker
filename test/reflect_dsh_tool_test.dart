import 'package:daily_tracker/overlay_bubble.dart';
import 'package:daily_tracker/quick_entry.dart';
import 'package:daily_tracker/reflect_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const appCh = MethodChannel('daily_tracker/app');
  const overlayCh = MethodChannel('daily_tracker/overlay');
  const quickCh = MethodChannel('daily_tracker/quick');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late List<String> calls;
  late List<Map<String, dynamic>> overlayShown;

  setUp(() {
    calls = [];
    overlayShown = [];
    messenger.setMockMethodCallHandler(appCh, (call) async {
      calls.add('app.${call.method}');
      if (call.method == 'openUrl') return true;
      return null;
    });
    messenger.setMockMethodCallHandler(overlayCh, (call) async {
      calls.add('overlay.${call.method}');
      if (call.method == 'hide') return true;
      return null;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(appCh, null);
    messenger.setMockMethodCallHandler(overlayCh, null);
    messenger.setMockMethodCallHandler(quickCh, null);
  });

  group('反思页 → DSH 工具球', () {
    testWidgets('有悬浮窗权限：打开 DSH 后挂「工具箱」球', (tester) async {
      messenger.setMockMethodCallHandler(overlayCh, (call) async {
        calls.add('overlay.${call.method}');
        if (call.method == 'canDraw') return true;
        if (call.method == 'show') {
          overlayShown.add(Map<String, dynamic>.from(call.arguments as Map));
          return true;
        }
        if (call.method == 'hide') return true;
        return null;
      });
      sqfliteFfiInit();
      final db = await tester.runAsync(() => databaseFactoryFfi.openDatabase(
            inMemoryDatabasePath,
            options: OpenDatabaseOptions(singleInstance: false),
          ));
      await tester.pumpWidget(MaterialApp(home: ReflectPage(db: db!)));
      await tester.tap(find.text('有问题？直接问 DSH'));
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();

      expect(calls.contains('overlay.canDraw'), isTrue);
      expect(calls.contains('app.openUrl'), isTrue);
      expect(overlayShown.length, 1);
      expect(overlayShown.single['title'], '工具箱');
      final items = overlayShown.single['items'] as List;
      expect(items.length, 1);
      expect(items.single, '0\u0001go\u0001工具箱\u0001toolbox');
      await tester.runAsync(() => db.close());
    });

    testWidgets('没悬浮窗权限：提示去开，不跳 DSH、不 show 球', (tester) async {
      messenger.setMockMethodCallHandler(overlayCh, (call) async {
        calls.add('overlay.${call.method}');
        if (call.method == 'canDraw') return false;
        return null;
      });
      sqfliteFfiInit();
      final db = await tester.runAsync(() => databaseFactoryFfi.openDatabase(
            inMemoryDatabasePath,
            options: OpenDatabaseOptions(singleInstance: false),
          ));
      await tester.pumpWidget(MaterialApp(home: ReflectPage(db: db!)));
      await tester.tap(find.text('有问题？直接问 DSH'));
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();

      expect(calls.contains('overlay.canDraw'), isTrue);
      expect(calls.contains('app.openUrl'), isFalse);
      expect(calls.contains('overlay.show'), isFalse);
      expect(find.textContaining('显示在其他应用上层'), findsOneWidget);
      await tester.runAsync(() => db.close());
    });
  });

  group('QuickEntry goTarget', () {
    test('运行中收到 goTarget 回调与冷启动读取', () async {
      final received = <String>[];
      messenger.setMockMethodCallHandler(quickCh, (call) async {
        if (call.method == 'getInitialGoTarget') return 'toolbox';
        return null;
      });
      QuickEntry.bind(
        onEditTool: (_) {},
        onGoTarget: received.add,
      );
      expect(await QuickEntry.getInitialGoTarget(), 'toolbox');

      // 模拟原生通过通道推 goTarget
      await messenger.handlePlatformMessage(
        'daily_tracker/quick',
        const StandardMethodCodec()
            .encodeMethodCall(const MethodCall('goTarget', {'target': 'family:12'})),
        (_) {},
      );
      expect(received, ['family:12']);
    });
  });

  test('OverlayBubble.canDraw 异常时返回 false 且不崩溃', () async {
    messenger.setMockMethodCallHandler(overlayCh, (call) async {
      throw PlatformException(code: 'err');
    });
    expect(await OverlayBubble.canDraw(), false);
  });
}
