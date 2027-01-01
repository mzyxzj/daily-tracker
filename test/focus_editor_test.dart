import 'package:daily_tracker/focus_board.dart';
import 'package:daily_tracker/focus_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _date = '2026-12-29';

void main() {
  late Database db;

  setUp(() async {
    sqfliteFfiInit();
    db = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(singleInstance: false),
    );
    await db.execute('''
      CREATE TABLE focus_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT, date TEXT NOT NULL,
        title TEXT NOT NULL, next_step TEXT DEFAULT '',
        done_criteria TEXT DEFAULT '', multiplier REAL DEFAULT 1.0,
        done INTEGER DEFAULT 0, note TEXT DEFAULT '', rolled INTEGER DEFAULT 0,
        sort_order INTEGER DEFAULT 0, created_at TEXT NOT NULL,
        UNIQUE(date, title, next_step)
      )
    ''');
    await FocusBoardDb.migrate(db);
  });

  tearDown(() async => db.close());

  Future<T> io<T>(WidgetTester tester, Future<T> Function() fn) async {
    final r = await tester.runAsync(fn);
    if (r == null) throw StateError('runAsync returned null');
    return r;
  }

  Future<void> ioVoid(WidgetTester tester, Future<void> Function() fn) async {
    await tester.runAsync(fn);
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)));
      await tester.pump();
    }
  }

  Future<void> openEditor(WidgetTester tester, {FocusRow? existing}) async {
    final dims = await io(tester, () => FocusBoardDb.presets(db));
    final tasks = await io(tester, () => FocusBoardDb.tasks(db, _date));
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (ctx) => Center(
            child: ElevatedButton(
              onPressed: () => Navigator.of(ctx).push(MaterialPageRoute(
                builder: (_) => Scaffold(
                  body: FocusEditor(
                    db: db,
                    date: _date,
                    existing: existing,
                    dimensions: dims,
                    tasks: tasks,
                  ),
                ),
              )),
              child: const Text('go'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
  }

  TextField multField(WidgetTester tester) => tester.widget<TextField>(
      find.byWidgetPredicate(
          (w) => w is TextField && w.decoration?.suffixText == ' %'));

  Future<void> save(WidgetTester tester) async {
    await tester.tap(find.text('保存'));
    await tester.pump();
    await settle(tester);
  }

  testWidgets('新建聚焦：乘数输入框按百分比，默认与提示都是 0，保存后库里是 1.0', (tester) async {
    await ioVoid(tester, () => FocusBoardDb.addPreset(db, '工作'));
    await openEditor(tester);

    final field = multField(tester);
    expect(field.controller!.text, '0');
    expect(field.decoration!.hintText, '0');
    expect(field.decoration!.suffixText, ' %');

    await tester.enterText(
        find.byWidgetPredicate((w) =>
            w is TextField && w.decoration?.hintText == '具体要做的事，比如：写开头'),
        '写开头');
    await tester.tap(find.text('工作'));
    await tester.pump();
    await save(tester);

    final rows = await io(
        tester,
        () => db.query('focus_items',
            where: 'next_step = ?', whereArgs: ['写开头']));
    expect(rows.length, 1);
    expect((rows.single['multiplier'] as num).toDouble(), 1.0);
  });

  testWidgets('编辑旧任务：乘数保持原值 1.05 不变', (tester) async {
    await ioVoid(
        tester,
        () => FocusBoardDb.save(
              db,
              date: _date,
              title: '工作',
              step: '旧任务',
              criteria: '',
              multiplier: 1.05,
              prerequisite: null,
            ));
    final existing = (await io(tester, () => FocusBoardDb.tasks(db, _date)))
        .single;
    await openEditor(tester, existing: existing);

    expect(multField(tester).controller!.text, '5');

    await save(tester);
    final rows = await io(
        tester,
        () => db.query('focus_items',
            where: 'next_step = ?', whereArgs: ['旧任务']));
    expect(rows.length, 1);
    expect((rows.single['multiplier'] as num).toDouble(), 1.05);
  });

  testWidgets('新建时乘数按百分比填写：3 存成 1.03，0 存成 1.0', (tester) async {
    await ioVoid(tester, () => FocusBoardDb.addPreset(db, '工作'));

    for (final entry in {'百分之三': '3', '零': '0'}.entries) {
      await openEditor(tester);
      await tester.enterText(
          find.byWidgetPredicate((w) =>
              w is TextField &&
              w.decoration?.hintText == '具体要做的事，比如：写开头'),
          entry.key);
      await tester.tap(find.text('工作'));
      await tester.pump();
      await tester.enterText(
          find.byWidgetPredicate(
              (w) => w is TextField && w.decoration?.suffixText == ' %'),
          entry.value);
      await tester.pump();
      await save(tester);

      final rows = await io(
          tester,
          () => db.query('focus_items',
              where: 'next_step = ?', whereArgs: [entry.key]));
      expect(rows.length, 1, reason: entry.key);
      expect(
          (rows.single['multiplier'] as num).toDouble(),
          closeTo(entry.key == '百分之三' ? 1.03 : 1.0, 1e-9),
          reason: entry.key);
    }
  });

  testWidgets('新建时乘数留空或乱填：保存回落到 1.0', (tester) async {
    await ioVoid(tester, () => FocusBoardDb.addPreset(db, '工作'));

    for (final entry in {'留空': '', '乱填': 'abc', '越界': '-100'}.entries) {
      await openEditor(tester);
      await tester.enterText(
          find.byWidgetPredicate((w) =>
              w is TextField &&
              w.decoration?.hintText == '具体要做的事，比如：写开头'),
          entry.key);
      await tester.tap(find.text('工作'));
      await tester.pump();
      await tester.enterText(
          find.byWidgetPredicate(
              (w) => w is TextField && w.decoration?.suffixText == ' %'),
          entry.value);
      await tester.pump();
      await save(tester);

      final rows = await io(
          tester,
          () => db.query('focus_items',
              where: 'next_step = ?', whereArgs: [entry.key]));
      expect(rows.length, 1, reason: entry.key);
      expect((rows.single['multiplier'] as num).toDouble(), 1.0,
          reason: entry.key);
    }
  });

  test('乘数百分比换算：1 -> 0%，1.03 -> 3%，1.005 -> 0.5%', () {
    expect(focusMultiplierToPercent(1.0), 0);
    expect(focusMultiplierToPercent(1.03), closeTo(3, 1e-9));
    expect(formatFocusPercent(1.0), '0%');
    expect(formatFocusPercent(1.03), '3%');
    expect(formatFocusPercent(1.05), '5%');
    expect(formatFocusPercent(1.005), '0.5%');
    expect(formatFocusPercent(1.0815), '8.15%');
    expect(formatFocusPercent(0.9), '-10%');
    expect(focusPercentToMultiplier(0), 1.0);
    expect(focusPercentToMultiplier(3), closeTo(1.03, 1e-9));
    expect(focusPercentToMultiplier(3.5), closeTo(1.035, 1e-9));
  });
}
