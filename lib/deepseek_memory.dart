// V6.11：反思分析的「连续记忆」。
//
// 每天把同一套东西分析一遍，如果每次都是空手进去，结论当然每次长得一样：
// 看不出来「这个问题上周就在、这周真的轻了」，也看不出「上次给的建议没动」。
// 但把历史对话全塞给模型，上下文会越滚越长，最后又贵又慢、质量还掉。
//
// 所以按窗口滚动：
//   - 每 10 次对话做一次总结，只留下总结后的结果，之前的对话全部清空；
//   - 总结本身也算一次对话，所以之后再聊 9 次，凑满 10 次再总结一次；
//   - 每次请求把「滚动摘要 + 最近几轮对话」一起带上，长度有上限，记忆不断线。
//
// 数据放在 ui_states 的 deepseek_memory 里（JSON），跟导出备份一起走。

import 'dart:convert';

/// 窗口大小：凑满 10 次对话（滚动摘要算 1 次）就整理一次。
const int kMemoryWindow = 10;

/// 总结失败时的兜底上限：留最近这么多轮原文，下一轮再试。
const int kMemoryMaxTurns = 14;

/// 总结时，单轮问答放进提示词的截断长度。
const int kMemoryClipPrompt = 900;
const int kMemoryClipAnswer = 3200;

/// 一次对话。userPrompt 是真正发给模型的完整请求（可能很长），
/// bubble 只是界面上那句短话，不参与上下文。
class MemoryTurn {
  final String userPrompt;
  final String bubble;
  final String answer;
  final String date;
  final bool isFinal;

  const MemoryTurn({
    required this.userPrompt,
    this.bubble = '',
    required this.answer,
    this.date = '',
    this.isFinal = false,
  });

  Map<String, dynamic> toJson() => {
        'u': userPrompt,
        'b': bubble,
        'a': answer,
        'd': date,
        'f': isFinal,
      };

  static MemoryTurn? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final a = '${raw['a'] ?? ''}'.trim();
    final u = '${raw['u'] ?? ''}';
    if (a.isEmpty && u.trim().isEmpty) return null;
    return MemoryTurn(
      userPrompt: u,
      bubble: '${raw['b'] ?? ''}',
      answer: a,
      date: '${raw['d'] ?? ''}',
      isFinal: raw['f'] == true,
    );
  }
}

class DeepSeekMemory {
  /// 滚动摘要。非空时它占一次对话的名额。
  final String summary;

  /// 摘要之后、还没被压缩进摘要的对话。
  final List<MemoryTurn> turns;

  /// 一共做过几次总结。
  final int summaries;

  /// 累计对话数（跨所有窗口）。
  final int total;

  const DeepSeekMemory({
    this.summary = '',
    this.turns = const [],
    this.summaries = 0,
    this.total = 0,
  });

  static const DeepSeekMemory empty = DeepSeekMemory();

  /// 当前窗口里占了几次对话：摘要本身算 1 次。
  int get count => turns.length + (summary.trim().isEmpty ? 0 : 1);

  bool get needsSummary => count >= kMemoryWindow;

  bool get hasMemory => summary.trim().isNotEmpty || turns.isNotEmpty;

  DeepSeekMemory addTurn(MemoryTurn t) {
    var list = <MemoryTurn>[...turns, t];
    // 正常路径到 10 就总结；只有总结请求失败时才可能堆长，留个上限。
    if (list.length > kMemoryMaxTurns) {
      list = list.sublist(list.length - kMemoryMaxTurns);
    }
    return DeepSeekMemory(
      summary: summary,
      turns: list,
      summaries: summaries,
      total: total + 1,
    );
  }

  /// 用一份新摘要替换旧摘要和所有未压缩对话。
  /// 摘要本身算一次对话，所以之后要再聊 9 次才会触发下一次总结。
  DeepSeekMemory applySummary(String text) => DeepSeekMemory(
        summary: text.trim(),
        turns: const [],
        summaries: summaries + 1,
        total: total,
      );

  Map<String, dynamic> toJson() => {
        'summary': summary,
        'turns': [for (final t in turns) t.toJson()],
        'summaries': summaries,
        'total': total,
      };

  static DeepSeekMemory fromJson(Map<String, dynamic> j) {
    final rawTurns = j['turns'];
    final list = <MemoryTurn>[];
    if (rawTurns is List) {
      for (final e in rawTurns) {
        final t = MemoryTurn.fromJson(e);
        if (t != null) list.add(t);
      }
    }
    return DeepSeekMemory(
      summary: '${j['summary'] ?? ''}',
      turns: list,
      summaries: (j['summaries'] as num?)?.toInt() ?? 0,
      total: (j['total'] as num?)?.toInt() ?? 0,
    );
  }

  static DeepSeekMemory decode(String? raw) {
    if (raw == null || raw.trim().isEmpty) return empty;
    try {
      final d = jsonDecode(raw);
      if (d is Map) return fromJson(Map<String, dynamic>.from(d));
    } catch (_) {}
    return empty;
  }

  /// 每次请求要带上的历史：滚动摘要在前（当作已确认的对话），
  /// 后面跟最近几轮原文。这个列表长度有上限，不会无限增长。
  List<Map<String, String>> toHistory() {
    final out = <Map<String, String>>[];
    final s = summary.trim();
    if (s.isNotEmpty) {
      out.add({
        'role': 'user',
        'content': '【连续分析记忆 · 滚动摘要】\n$s\n\n'
            '请在这次分析里与此前对比：哪些是反复出现的，哪些真的变了；'
            '不要重复此前相同的结论。',
      });
      out.add({
        'role': 'assistant',
        'content': '已了解此前的连续记录，会把这次的情况与此前对比着看。',
      });
    }
    for (final t in turns) {
      if (t.userPrompt.trim().isNotEmpty) {
        out.add({'role': 'user', 'content': t.userPrompt});
      }
      if (t.answer.trim().isNotEmpty) {
        out.add({'role': 'assistant', 'content': t.answer});
      }
    }
    return out;
  }

  /// 总结请求的系统提示。
  static const String summarySystemPrompt =
      '你是记忆整理助手。把「此前的滚动摘要」和「最近若干轮反思分析对话」'
      '合并成一份新的滚动记忆，供之后的反思分析接着用。\n'
      '要求：\n'
      '- 保留会随时间对比才有价值的线索：反复出现的问题与根因、真实变化'
      '（具体数字 / 日期）、给过的建议以及用户是否照做、还没解决的疑问、'
      '用户明确的偏好与目标。\n'
      '- 合并重复项，删掉客套和泛泛的建议；不要编造对话里没出现的事实。\n'
      '- 用 Markdown，分「长期画像 / 反复出现 / 最近变化 / 未解决」四块，'
      '某块没有就写「暂无」，总长不超过 700 字，只输出摘要正文。';

  /// 总结请求的用户输入：旧摘要 + 这一窗口里的对话。
  String buildSummaryInput() {
    final buf = StringBuffer();
    final s = summary.trim();
    if (s.isNotEmpty) {
      buf.writeln('【此前滚动摘要】');
      buf.writeln(s);
      buf.writeln();
    }
    buf.writeln('【最近 ${turns.length} 轮对话】');
    for (var i = 0; i < turns.length; i++) {
      final t = turns[i];
      buf.writeln('--- 第 ${i + 1} 轮${t.date.isEmpty ? '' : '（${t.date}）'} ---');
      buf.writeln('问：${clipForMemory(t.userPrompt, kMemoryClipPrompt)}');
      buf.writeln('答：${clipForMemory(t.answer, kMemoryClipAnswer)}');
    }
    buf.writeln();
    buf.writeln('请合并成新的滚动摘要，直接输出正文，不加解释。');
    return buf.toString();
  }
}

/// 太长的单轮内容留头留尾：头是结论，尾往往是收口。
String clipForMemory(String s, int max) {
  final t = s.trim();
  if (t.length <= max) return t;
  final head = (max * 2 / 3).floor();
  final tail = max - head;
  return '${t.substring(0, head)}\n…（中间省略）…\n'
      '${t.substring(t.length - tail)}';
}
