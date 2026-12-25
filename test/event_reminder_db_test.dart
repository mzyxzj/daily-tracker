import 'package:daily_tracker/routine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  test('事件提醒写入数据库，单次事件不进入日常推荐', () async {
    sqfliteFfiInit();
    final db = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(singleInstance: false),
    );
    addTearDown(db.close);
    await RoutineDb.ensureTables(db);
    await RoutineDb.ensureReminderColumns(db);
    final legacy = await db.insert('routines', {
      'name': '旧事件',
      'kind': 'neutral',
      'created_at': '2026-12-23',
    });
    final now = DateTime(2026, 12, 24, 8);
    const steps = [RoutineStep('打开文件')];
    final saved = await RoutineDb.save(
      db,
      def: RoutineDef(
        id: 0,
        name: '定稿',
        kind: 'neutral',
        icon: '',
        windowStart: 0,
        windowEnd: 0,
        weekdays: '',
        endCondition: '发出文件',
        minEnergy: 0,
        quotaPerDay: 1,
        mode: 'steps',
        openPackage: '',
        openUrl: '',
        activeVersion: 1,
        material: '',
        reminderMode: 'once',
        reminderTime: now.millisecondsSinceEpoch,
      ),
      steps: steps,
      quickSteps: const [],
    );
    final all = await RoutineDb.load(db);
    expect(all.singleWhere((r) => r.id == legacy).reminderMode, '');
    final one = all.singleWhere((r) => r.id == saved.id);
    expect(
      one.copyWith(enabled: false).reminderTime,
      now.millisecondsSinceEpoch,
    );
    final versions = await RoutineDb.loadVersions(db, all);
    expect(versions[saved.id]?.steps.single.text, '打开文件');
    expect(
      pickRoutine(
        all: [one],
        versions: versions,
        runsToday: const [],
        energy: 1,
        now: now,
      ),
      isNull,
    );
  });
}
