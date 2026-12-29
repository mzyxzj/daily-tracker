import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:daily_tracker/main.dart';
import 'package:daily_tracker/pages_extra.dart';
import 'package:daily_tracker/swipe_back.dart';

Map<String, dynamic> _root() => {
      'id': 'root',
      'text': '根节点',
      'children': [
        {
          'id': 'a',
          'text': '子节点A',
          'children': [
            {'id': 'a1', 'text': '孙节点A1', 'children': []},
          ],
        },
        {'id': 'b', 'text': '子节点B', 'children': []},
      ],
    };

const _transformKey = ValueKey('mindmap_viewport_transform');

Matrix4 _matrixOf(WidgetTester tester, [Finder? finder]) {
  final t = tester.widget<Transform>((finder ?? find.byKey(_transformKey)).first);
  return t.transform;
}

double _scaleOf(WidgetTester tester, [Finder? finder]) {
  return _matrixOf(tester, finder).getMaxScaleOnAxis();
}

Offset _translationOf(WidgetTester tester, [Finder? finder]) {
  final t = _matrixOf(tester, finder).getTranslation();
  return Offset(t.x, t.y);
}

Future<void> _pinch(WidgetTester tester, Offset center, double delta) async {
  final g1 =
      await tester.startGesture(center + const Offset(-150, 0), pointer: 11);
  final g2 =
      await tester.startGesture(center + const Offset(150, 0), pointer: 12);
  await tester.pump();
  for (var i = 0; i < 4; i++) {
    await g1.moveBy(Offset(-delta / 8, 0));
    await g2.moveBy(Offset(delta / 8, 0));
    await tester.pump(const Duration(milliseconds: 16));
  }
  await g1.up();
  await g2.up();
  await tester.pump();
}

void main() {
  group('全局手势让路', () {
    testWidgets('导图区域拖动不触发全局手势，离开后恢复', (tester) async {
      final fired = <String>[];
      openSidePage = (which) async => fired.add(which);
      sidePageOpen = false;
      addTearDown(() {
        openSidePage = null;
        sidePageOpen = false;
      });

      await tester.pumpWidget(MaterialApp(
        home: GlobalSwipeLayer(
          child: Scaffold(
            body: Column(
              children: [
                SizedBox(
                  height: 300,
                  child: GestureReservation(
                    child: Container(
                      key: const Key('map'),
                      color: Colors.red,
                    ),
                  ),
                ),
                Expanded(
                  child: Container(
                    key: const Key('outside'),
                    color: Colors.blue,
                  ),
                ),
              ],
            ),
          ),
        ),
      ));

      // 区域内右滑：全局不打开家庭
      await tester.drag(find.byKey(const Key('map')), const Offset(180, 0));
      await tester.pump();
      expect(fired, isEmpty);

      // 区域内左滑：全局不打开工具箱
      await tester.drag(find.byKey(const Key('map')), const Offset(-180, 0));
      await tester.pump();
      expect(fired, isEmpty);

      // 区域外右滑 / 左滑：照常
      await tester.drag(find.byKey(const Key('outside')), const Offset(180, 0));
      await tester.pump();
      expect(fired, ['family']);
      await tester.drag(find.byKey(const Key('outside')), const Offset(-180, 0));
      await tester.pump();
      expect(fired, ['family', 'toolbox']);
    });

    testWidgets('导图区域内双指上滑不触发聚焦执行；区域外双指上滑照常', (tester) async {
      final fired = <String>[];
      openSidePage = (which) async => fired.add(which);
      sidePageOpen = false;
      addTearDown(() {
        openSidePage = null;
        sidePageOpen = false;
      });

      await tester.pumpWidget(MaterialApp(
        home: GlobalSwipeLayer(
          child: Scaffold(
            body: Column(
              children: [
                SizedBox(
                  height: 300,
                  child: GestureReservation(
                    child: Container(key: const Key('map'), color: Colors.red),
                  ),
                ),
                Expanded(
                  child: Container(key: const Key('outside'), color: Colors.blue),
                ),
              ],
            ),
          ),
        ),
      ));

      Future<void> twoFingerUp(Offset center) async {
        final g1 = await tester.startGesture(center + const Offset(-30, 0), pointer: 21);
        final g2 = await tester.startGesture(center + const Offset(30, 0), pointer: 22);
        await tester.pump();
        await g1.moveBy(const Offset(0, -80));
        await g2.moveBy(const Offset(0, -80));
        await tester.pump();
        await g1.up();
        await g2.up();
        await tester.pump();
      }

      await twoFingerUp(tester.getCenter(find.byKey(const Key('map'))));
      expect(fired, isEmpty);

      await twoFingerUp(tester.getCenter(find.byKey(const Key('outside'))));
      expect(fired, ['focus']);
    });
  });

  group('全屏导图手势', () {
    testWidgets('双指缩放有上下限、单指双向平移、点按与折叠正常', (tester) async {
      final toggled = <String>[];
      final tapped = <String>[];
      String? moved;
      await tester.pumpWidget(MaterialApp(
        home: FullscreenMindmapPage(
          title: '测试导图',
          root: _root(),
          collapsedNodes: <String>{},
          onToggleCollapse: (id) => toggled.add(id),
          onSaveState: () async {},
          onNodeTap: (n, isRoot, refresh) => tapped.add('${n['id']}'),
          onNodeMove: (dragId, targetId, zone, refresh) =>
              moved = '$dragId->$targetId:$zone',
          canAcceptDrop: (dragId, targetId) => true,
        ),
      ));
      await tester.pumpAndSettle();

      final center = tester.getCenter(find.byKey(_transformKey).first);

      // 初始缩放为 1
      expect(_scaleOf(tester), closeTo(1.0, 0.001));

      // 节点点按仍能编辑
      await tester.tap(find.text('子节点B'));
      await tester.pump();
      expect(tapped, contains('b'));

      // 长按拖动节点排序仍正常
      final drag =
          await tester.startGesture(tester.getCenter(find.text('子节点B')));
      await tester.pump(const Duration(milliseconds: 700));
      await drag.moveTo(tester.getCenter(find.text('子节点A')));
      await tester.pump(const Duration(milliseconds: 50));
      await drag.up();
      await tester.pump(const Duration(milliseconds: 100));
      expect(moved, isNotNull);
      expect(moved, contains('b->a'));


      // 双指放大
      await _pinch(tester, center, 160);
      final zoomed = _scaleOf(tester);
      expect(zoomed, greaterThan(1.0));
      expect(zoomed, lessThanOrEqualTo(6.0 + 0.001));

      // 一直放大到超过上限，被 6.0 卡住
      for (var i = 0; i < 8; i++) {
        await _pinch(tester, center, 260);
      }
      expect(_scaleOf(tester), lessThanOrEqualTo(6.0 + 0.001));
      expect(_scaleOf(tester), greaterThan(3.0));

      // 一直缩小到低于下限，被 0.1 卡住
      for (var i = 0; i < 12; i++) {
        await _pinch(tester, center, -260);
      }
      expect(_scaleOf(tester), greaterThanOrEqualTo(0.1 - 0.001));
      expect(_scaleOf(tester), lessThan(0.5));

      // 单指左右平移：都能自由移动，且有余量
      final before = _translationOf(tester);
      final g = await tester.startGesture(center);
      await g.moveBy(const Offset(60, 0));
      await tester.pump();
      await g.moveBy(const Offset(60, 0));
      await tester.pump();
      await g.up();
      await tester.pump();
      final afterRight = _translationOf(tester);
      expect(afterRight.dx, greaterThan(before.dx + 80));
      expect(afterRight.dy, closeTo(before.dy, 0.5));

      final g2 = await tester.startGesture(center);
      await g2.moveBy(const Offset(-100, 0));
      await tester.pump();
      await g2.moveBy(const Offset(-100, 0));
      await tester.pump();
      await g2.up();
      await tester.pump();
      final afterLeft = _translationOf(tester);
      expect(afterLeft.dx, lessThan(afterRight.dx - 150));

      // 单指上下平移
      final beforeY = _translationOf(tester).dy;
      final g3 = await tester.startGesture(center);
      await g3.moveBy(const Offset(0, 70));
      await tester.pump();
      await g3.moveBy(const Offset(0, 70));
      await tester.pump();
      await g3.up();
      await tester.pump();
      expect(_translationOf(tester).dy, greaterThan(beforeY + 100));

      // 折叠 / 展开按钮仍可用
      await tester.tap(find.text('-').first);
      await tester.pump();
      expect(toggled, isNotEmpty);
    });
  });

  group('内嵌导图卡片手势', () {
    late Directory tmp;
    late Database db;

    setUpAll(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      tmp = await Directory.systemTemp.createTemp('dt_plan_test');
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        return tmp.path;
      });
      db = await AppDatabase.instance.database;
    });

    tearDownAll(() async {
      try {
        await db.close();
      } catch (_) {}
      try {
        await tmp.delete(recursive: true);
      } catch (_) {}
    });

    testWidgets('内嵌导图拖动不滚外层列表、不触发全局手势；离开导图后全局滑动恢复', (tester) async {
      final fired = <String>[];
      openSidePage = (which) async => fired.add(which);
      sidePageOpen = false;
      addTearDown(() {
        openSidePage = null;
        sidePageOpen = false;
      });

      await tester.runAsync(() async {
        await db.delete('mindmaps');
        final now = DateTime.now().toIso8601String();
        await db.insert('mindmaps', {
          'title': '规划一',
          'root_json': '{"id":"r1","text":"规划一","children":[{"id":"n1","text":"节点一","children":[]},{"id":"n2","text":"节点二","children":[]}]}',
          'created_at': now,
          'updated_at': now,
        });
        await db.insert('mindmaps', {
          'title': '规划二',
          'root_json': '{"id":"r2","text":"规划二","children":[]}',
          'created_at': now,
          'updated_at': now,
        });
      });

      tester.view.physicalSize = const Size(500, 700);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(MaterialApp(
        builder: (ctx, child) =>
            GlobalSwipeLayer(child: child ?? const SizedBox.shrink()),
        home: PlanPage(db: db),
      ));
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump(const Duration(milliseconds: 50));
        if (find.byType(InteractiveViewer).evaluate().isNotEmpty) break;
      }
      // 加载出卡片与内嵌导图
      expect(find.byKey(_transformKey), findsWidgets);
      expect(find.text('节点一'), findsOneWidget);

      final viewer = find.byKey(_transformKey).first;
      final center = tester.getCenter(viewer);
      final scrollable = tester.state<ScrollableState>(find.byType(Scrollable).first);
      final beforeScroll = scrollable.position.pixels;

      // 在导图里纵向拖动：导图平移，外层列表不滚动
      final beforeT = _translationOf(tester, viewer);
      final g = await tester.startGesture(center);
      await g.moveBy(const Offset(0, 60));
      await tester.pump();
      await g.moveBy(const Offset(0, 60));
      await tester.pump();
      await g.up();
      await tester.pump(const Duration(milliseconds: 100));
      final afterT = _translationOf(tester, viewer);
      expect(afterT.dy, greaterThan(beforeT.dy + 80));
      expect(scrollable.position.pixels, closeTo(beforeScroll, 0.01));

      // 在导图里横向拖动：平移 + 不打开家庭/工具箱
      final g2 = await tester.startGesture(center);
      await g2.moveBy(const Offset(70, 0));
      await tester.pump();
      await g2.moveBy(const Offset(70, 0));
      await tester.pump();
      await g2.up();
      await tester.pump(const Duration(milliseconds: 100));
      final afterT2 = _translationOf(tester, viewer);
      expect(afterT2.dx, greaterThan(afterT.dx + 80));
      expect(fired, isEmpty);

      // 双指缩放
      await _pinch(tester, center, 140);
      await tester.pump(const Duration(milliseconds: 50));
      expect(_scaleOf(tester, viewer), greaterThan(1.0));

      // 离开导图区域（AppBar 空白处）右滑：全局手势仍然生效
      await tester.drag(find.text('🎯 规划'), const Offset(180, 0));
      await tester.pump(const Duration(milliseconds: 100));
      expect(fired, contains('family'));

      // 内嵌导图卡片里点节点、长按拖动入口仍在
      expect(find.byWidgetPredicate((w) => w is LongPressDraggable), findsWidgets);
    });
  });
}
