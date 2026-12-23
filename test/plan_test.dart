import 'package:flutter_test/flutter_test.dart';

import 'package:daily_tracker/plan.dart';

void main() {
  test('flattenPlan：展平成带路径的节点，根不入列表', () {
    const json = '{"text":"思考","children":['
        '{"text":"科技树","children":['
        '{"text":"健康","children":[{"text":"体重减到105斤"}]},'
        '{"text":"家庭"}]},'
        '{"text":"军事建设"}]}';
    final nodes = flattenPlan(json);
    final keys = nodes.map((n) => n.key).toList();
    expect(keys, contains('科技树'));
    expect(keys, contains('科技树 › 健康'));
    expect(keys, contains('科技树 › 健康 › 体重减到105斤'));
    expect(keys, contains('科技树 › 家庭'));
    expect(keys, contains('军事建设'));
    expect(keys, isNot(contains('思考')));

    final leaf = nodes.firstWhere((n) => n.text == '体重减到105斤');
    expect(leaf.isLeaf, isTrue);
    expect(leaf.path, ['科技树', '健康', '体重减到105斤']);
  });

  test('flattenPlan：坏 JSON 返回空列表，不崩', () {
    expect(flattenPlan(''), isEmpty);
    expect(flattenPlan('not-json'), isEmpty);
    expect(flattenPlan('{"no_children":1}'), isEmpty);
  });
}
