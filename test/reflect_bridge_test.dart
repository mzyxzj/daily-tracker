import 'package:daily_tracker/reflect_bridge.dart';
import 'package:daily_tracker/routine.dart';
import 'package:flutter_test/flutter_test.dart';

RoutineDef _def({
  int quota = 1,
  String weekdays = '',
  int windowStart = 0,
  int windowEnd = 0,
  List<List<int>> windows = const [],
  String goal = '',
}) =>
    RoutineDef(
      id: 1,
      name: '测试事件',
      kind: 'neutral',
      icon: '',
      windowStart: windowStart,
      windowEnd: windowEnd,
      weekdays: weekdays,
      endCondition: '',
      minEnergy: 0,
      quotaPerDay: quota,
      mode: 'steps',
      openPackage: '',
      openUrl: '',
      activeVersion: 1,
      material: '',
      windows: windows,
      planGoal: goal,
    );

void main() {
  test('七个模板都在入口里', () {
    expect(kPushTemplates.map((e) => e['id']).toList(),
        ['T1', 'T2', 'T3', 'T4', 'T5', 'T6', 'T7']);
  });

  test('frequencyText：每天 / 指定星期', () {
    expect(frequencyText(_def()), '每天1次');
    expect(frequencyText(_def(quota: 2)), '每天2次');
    expect(frequencyText(_def(weekdays: '1,3,5')), '周一三五 · 每天1次');
  });

  test('windowText：单段 / 全天 / 多段', () {
    expect(windowText(_def(windowStart: 7 * 60, windowEnd: 8 * 60)), '07:00–08:00');
    expect(windowText(_def()), '全天');
    expect(
      windowText(_def(windows: [
        [7 * 60, 8 * 60],
        [21 * 60, 23 * 60],
      ])),
      '07:00–08:00 / 21:00–23:00',
    );
  });

  test('goalLevelOf：无 / 根 / 浅 / 深', () {
    expect(goalLevelOf(''), '无');
    expect(goalLevelOf('   '), '无');
    expect(goalLevelOf('健康'), '根');
    expect(goalLevelOf('科技树 › 健康'), '浅');
    expect(goalLevelOf('科技树 › 健康 › 体重减到105斤'), '浅');
    expect(goalLevelOf('科技树 › 家庭 › 小待办 › 提升幸福感'), '深');
  });
}
