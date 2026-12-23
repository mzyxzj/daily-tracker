import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:daily_tracker/battery.dart';

Future<Database> _memDb() async {
  sqfliteFfiInit();
  return databaseFactoryFfi.openDatabase(
    inMemoryDatabasePath,
    options: OpenDatabaseOptions(
      version: 1,
      onCreate: (db, v) async {
        await BatteryDb.ensureTables(db);
        await db.execute(
            'CREATE TABLE medical_logs (id INTEGER PRIMARY KEY AUTOINCREMENT, '
            'date TEXT NOT NULL, battery INTEGER NOT NULL DEFAULT 0, '
            'note TEXT DEFAULT "", created_at TEXT DEFAULT "")');
      },
    ),
  );
}

void main() {
  test('两分钟内反复切档：只留最后一条', () async {
    final db = await _memDb();
    final t0 = DateTime(2026, 12, 23, 15, 8, 0);
    await BatteryDb.set(db, 2, source: 'home', at: t0);
    await BatteryDb.set(db, 1, source: 'home', at: t0.add(const Duration(seconds: 20)));
    await BatteryDb.set(db, 0, source: 'home', at: t0.add(const Duration(seconds: 45)));

    final rows = await db.query('battery_logs', orderBy: 'id ASC');
    expect(rows.length, 1);
    expect((rows.first['tier'] as num).toInt(), 0);
    expect('${rows.first['at']}', t0.add(const Duration(seconds: 45)).toIso8601String());

    // 医疗流水也跟着只留一条，且是最新档位的代表值
    final meds = await db.query('medical_logs');
    expect(meds.length, 1);
    expect((meds.first['battery'] as num).toInt(), batteryRep(0));

    // 当前档位取最后那个
    final cur = await BatteryDb.current(db, t0.add(const Duration(minutes: 1)));
    expect(cur, 0);
  });

  test('超出合并窗口后再改，正常新增一条', () async {
    final db = await _memDb();
    final t0 = DateTime(2026, 12, 23, 15, 8, 0);
    await BatteryDb.set(db, 2, source: 'home', at: t0);
    await BatteryDb.set(db, 0, source: 'home', at: t0.add(const Duration(minutes: 10)));

    final rows = await db.query('battery_logs', orderBy: 'id ASC');
    expect(rows.length, 2);
    expect((rows.first['tier'] as num).toInt(), 2);
    expect((rows.last['tier'] as num).toInt(), 0);
  });
}
