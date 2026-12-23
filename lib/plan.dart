// 规划（思维导图）解析工具（V6.20）。
//
// 规划模块本身不改：它还是一张 XMind 导图，存在 mindmaps.root_json 里。
// 这里只做「把树展平成带路径的节点列表」——事件要能挂到某个目标上，
// 复盘要能按目标聚合今天做了什么，都得先有这一步。
//
// 节点结构（pages_extra 里写入的）：{id, text, children:[...]}，
// id 是随机串、每次重导入都会变，所以对外一律用「路径文本」当键：
// 只要标题没改，重导入后关联还在。

import 'dart:convert';

import 'package:sqflite/sqflite.dart';

/// 展平后的一个规划节点。
class PlanNode {
  final String text;
  /// 从一级分支到本节点的路径（不含根节点标题），如 ['科技树','健康','体重减到105斤']。
  final List<String> path;
  final bool isLeaf;

  const PlanNode({
    required this.text,
    required this.path,
    required this.isLeaf,
  });

  /// 事件挂靠 / 复盘聚合用的稳定键，如「科技树 › 健康 › 体重减到105斤」。
  String get key => path.join(' › ');

  /// 展示用的缩进标签。
  String get label => path.isEmpty ? text : key;
}

/// 把 root_json 里的树展平成节点列表（先序），根节点不放进结果。
///
/// 坏数据返回空列表——宁可让目标选择器显示「还没有规划」，也不崩。
List<PlanNode> flattenPlan(String rootJson) {
  final out = <PlanNode>[];
  if (rootJson.trim().isEmpty) return out;
  Map<String, dynamic>? root;
  try {
    final d = jsonDecode(rootJson);
    if (d is Map<String, dynamic>) {
      root = d;
    } else if (d is Map) {
      root = Map<String, dynamic>.from(d);
    }
  } catch (_) {
    return out;
  }
  if (root == null) return out;

  void walk(Map<String, dynamic> node, List<String> parents) {
    final text = '${node['text'] ?? ''}'.trim();
    final childrenRaw = node['children'];
    final children = <Map<String, dynamic>>[];
    if (childrenRaw is List) {
      for (final c in childrenRaw) {
        if (c is Map) children.add(Map<String, dynamic>.from(c));
      }
    }
    if (text.isEmpty) {
      for (final c in children) {
        walk(c, parents);
      }
      return;
    }
    // 完整路径含自身：一级分支是「科技树」，叶子是「科技树 › 健康 › 减重」。
    final myPath = [...parents, text];
    out.add(PlanNode(
      text: text,
      path: myPath,
      isLeaf: children.isEmpty,
    ));
    for (final c in children) {
      walk(c, myPath);
    }
  }

  // 根节点（整张导图标题）自身不放进结果，从它的一级分支开始。
  final rootChildren = root['children'];
  if (rootChildren is List) {
    for (final c in rootChildren) {
      if (c is Map) {
        walk(Map<String, dynamic>.from(c), const []);
      }
    }
  }
  return out;
}

/// 读最新一条 mindmap 的 root_json；没有返回 ''。
Future<String> latestPlanJson(Database db) async {
  try {
    final rows = await db.query('mindmaps',
        columns: ['root_json'], orderBy: 'id DESC', limit: 1);
    if (rows.isEmpty) return '';
    return '${rows.first['root_json'] ?? ''}';
  } catch (_) {
    return '';
  }
}

/// 读最新规划的展平节点。没有规划或解析失败返回空列表。
Future<List<PlanNode>> loadPlanNodes(Database db) async {
  return flattenPlan(await latestPlanJson(db));
}
