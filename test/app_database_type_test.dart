import 'package:daily_tracker/main.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  test('AppDatabase.database 静态返回 Future<Database>（防退回 dynamic 引发 List 类型错误）', () {
    // 仅做编译期检查，不实际调用（避免触发平台依赖）：
    // 若 getter 退回 `Future`（Future<dynamic>），此处的函数类型赋值无法通过。
    Future<Database> Function() getter = () => AppDatabase.instance.database;
    expect(getter, isNotNull);
  });
}
