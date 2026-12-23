import 'package:flutter_test/flutter_test.dart';
import 'package:daily_tracker/reflect_pack.dart';

void main() {
  test('parseReviewJson 容忍代码围栏与前后闲话', () {
    const raw = '''好的，下面是结果：
```json
{"verdict":"睡眠债在累积",
 "findings":[{"claim":"晚上断电后仍在做耗电的事","evidence":["E3"],"confidence":"high"}],
 "experiment":{"hypothesis":"先降强度","action":"22:30 后只做 2 分钟版","when":"今晚起 2 天","criteria":"连续两晚 23:00 前结束","days":2},
 "stop_doing":"睡前不碰新游戏"}
```
希望有帮助''';
    final d = parseReviewJson(raw);
    expect(d, isNotNull);
    expect(d!['verdict'], '睡眠债在累积');
    expect((d['findings'] as List).length, 1);
    expect((d['experiment'] as Map)['days'], 2);
  });

  test('parseReviewJson 不是 JSON 时返回 null', () {
    expect(parseReviewJson('今天整体还行，建议早点睡。'), isNull);
    expect(parseReviewJson(''), isNull);
  });
}
