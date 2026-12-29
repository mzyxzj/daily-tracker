import 'package:daily_tracker/event_icons.dart';
import 'package:daily_tracker/event_tile.dart';
import 'package:daily_tracker/routine.dart';
import 'package:daily_tracker/routine_edit.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Future<Database> _memDb() async {
  sqfliteFfiInit();
  final db = await databaseFactoryFfi.openDatabase(
    inMemoryDatabasePath,
    options: OpenDatabaseOptions(singleInstance: false),
  );
  await RoutineDb.ensureTables(db);
  return db;
}

RoutineDef _def(String name, String icon,
        {bool enabled = true, String domain = 'today', int id = 0}) =>
    RoutineDef(
      id: id,
      name: name,
      kind: 'neutral',
      icon: icon,
      windowStart: 0,
      windowEnd: 1440,
      weekdays: '',
      endCondition: '做完',
      minEnergy: 0,
      quotaPerDay: 1,
      mode: 'steps',
      openPackage: '',
      openUrl: '',
      activeVersion: 1,
      material: '',
      domain: domain,
      enabled: enabled,
      quickSteps: const [],
    );

Future<void> _seed(Database db) async {
  final items = [
    _def('游戏一', 'ev:game'),
    _def('运动一', 'ev:sport'),
    _def('游戏二', 'ev:game'),
    _def('空图标', ''),
    _def('停用游戏', 'ev:game', enabled: false),
    _def('停用运动', 'ev:sport', enabled: false),
    _def('自定义', '🧘'),
  ];
  for (final d in items) {
    await RoutineDb.save(db, def: d, steps: const [], quickSteps: const []);
  }
}

List<String> _names(WidgetTester tester) => tester
    .widgetList<EventTile>(find.byType(EventTile))
    .map((e) => e.routine.name)
    .toList();

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)));
    await tester.pump();
    if (find.byType(EventTile).evaluate().isNotEmpty) break;
  }
  await tester.pump(const Duration(milliseconds: 50));
}

void main() {
  late Database db;

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    db = await _memDb();
    await _seed(db);
  });

  tearDown(() async => db.close());

  testWidgets('按图标分组、启用在前停用在后，组间按首次出现顺序', (tester) async {
    tester.view.physicalSize = const Size(600, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(home: RoutineListPage(db: db)));
    await _settle(tester);

    expect(_names(tester), [
      '游戏一',
      '游戏二',
      '运动一',
      '空图标',
      '自定义',
      '停用游戏',
      '停用运动',
    ]);
    // 只做显示层排序，库里的 sort_order 保持原样（按插入顺序递增）
    final rows = await tester.runAsync(
        () => db.query('routines', orderBy: 'id ASC'));
    final orders = rows!.map((e) => (e['sort_order'] as num).toInt()).toList();
    for (var i = 1; i < orders.length; i++) {
      expect(orders[i], greaterThan(orders[i - 1]));
    }
  });

  testWidgets('关掉开关落到底部，打开回到自己的图标组', (tester) async {
    tester.view.physicalSize = const Size(600, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(home: RoutineListPage(db: db)));
    await _settle(tester);

    Future<List<Object?>> sortOrders() async =>
        (await db.query('routines', orderBy: 'id ASC'))
            .map((e) => e['sort_order'])
            .toList();
    final beforeOrders = await tester.runAsync(sortOrders);

    // 关掉「游戏二」（当前第 2 个开关）
    await tester.tap(find.byType(Switch).at(1));
    await tester.pump();
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump();
    expect(_names(tester), [
      '游戏一',
      '运动一',
      '空图标',
      '自定义',
      '游戏二',
      '停用游戏',
      '停用运动',
    ]);

    // 再打开：回到游戏组里原来的位置
    final idx = _names(tester).indexOf('游戏二');
    await tester.tap(find.byType(Switch).at(idx));
    await tester.pump();
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump();
    expect(_names(tester), [
      '游戏一',
      '游戏二',
      '运动一',
      '空图标',
      '自定义',
      '停用游戏',
      '停用运动',
    ]);
    expect(await tester.runAsync(sortOrders), beforeOrders);
  });

  testWidgets('筛选某类事件后仍按同样规则排序', (tester) async {
    final db2 = await tester.runAsync(_memDb);
    await tester.runAsync(() async {
      for (final d in [
        _def('文化一', 'ev:review', domain: 'culture'),
        _def('文化二', 'ev:game', domain: 'culture', enabled: false),
        _def('文化三', 'ev:review', domain: 'culture', enabled: false),
        _def('医疗一', 'ev:meal', domain: 'medical'),
        _def('文化四', 'ev:game', domain: 'culture'),
      ]) {
        await RoutineDb.save(db2!,
            def: d, steps: const [], quickSteps: const []);
      }
    });

    await tester.pumpWidget(
        MaterialApp(home: RoutineListPage(db: db2!, domain: 'culture')));
    await _settle(tester);
    // 组序按筛选后的列表首次出现：review 先于 game；启用在前
    expect(_names(tester), ['文化一', '文化四', '文化三', '文化二']);
    await tester.runAsync(() => db2.close());
  });

  test('normalizeEventIcon 分组键：空图标回落运动，自定义按原样', () {
    expect(normalizeEventIcon(''), kDefaultEventIcon);
    expect(normalizeEventIcon('ev:game'), 'ev:game');
    expect(normalizeEventIcon('🧘'), '🧘');
  });
}
