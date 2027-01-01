// 反思页（V6.25）
//
// 只保留「推给 DSH 分析」：七个模板入口 + 直接问 DSH。
// 原来的「问一句 / 今日复盘 / 实验」三块已移除；取数聚合在 reflect_bridge.dart。

import 'package:flutter/material.dart';
import 'package:sqflite/sqflite.dart';

import 'app_update.dart';
import 'native_clip.dart';
import 'overlay_bubble.dart';
import 'reflect_bridge.dart';
import 'routine_tool.dart';

const Color _ink = Color(0xFF0F172A);
const Color _sub = Color(0xFF64748B);
const Color _line = Color(0xFFE2E8F0);
const Color _accent = Color(0xFF4F46E5);
const Color _bg = Color(0xFFF1F5F9);
const Color _card = Colors.white;

Future<void> openReflectPage(
  BuildContext context, {
  required Database db,
  String? date,
  int initialTab = 1,
  String? contextLine,
}) async {
  await Navigator.of(context).push(MaterialPageRoute(
    builder: (_) => ReflectPage(
      db: db,
      date: date,
      initialTab: initialTab,
      contextLine: contextLine,
    ),
  ));
}

class ReflectPage extends StatefulWidget {
  final Database db;
  final String? date;
  final int initialTab;
  final String? contextLine;
  const ReflectPage({
    super.key,
    required this.db,
    this.date,
    this.initialTab = 1,
    this.contextLine,
  });

  @override
  State<ReflectPage> createState() => _ReflectPageState();
}

class _ReflectPageState extends State<ReflectPage> {
  late String _date;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _date = widget.date ?? _today();
  }

  static String _today() {
    final d = DateTime.now();
    return '${d.year.toString().padLeft(4, '0')}-'
        '${d.month.toString().padLeft(2, '0')}-'
        '${d.day.toString().padLeft(2, '0')}';
  }

  static String _yesterday() {
    final d = DateTime.now().subtract(const Duration(days: 1));
    return '${d.year.toString().padLeft(4, '0')}-'
        '${d.month.toString().padLeft(2, '0')}-'
        '${d.day.toString().padLeft(2, '0')}';
  }

  void _switchDate({required bool yesterday}) {
    final target = yesterday ? _yesterday() : _today();
    if (target == _date) return;
    setState(() => _date = target);
  }

  Future<void> _push(String template) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final req = await ReflectBridge.build(
        widget.db,
        template: template,
        date: _date,
      );
      await ReflectBridge.share(req);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('生成模板数据失败：$e')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openDsh() async {
    // 跳到 DSH 之后要挂「工具箱」工具球，没悬浮窗权限球出不来：
    // 先提示去开，别硬跳。
    final canDraw = await OverlayBubble.canDraw();
    if (!canDraw) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: const Text('想让工具箱跟到 DSH 上：去开「显示在其他应用上层」'),
        action: SnackBarAction(
          label: '去开',
          onPressed: () => NativeClip.openOverlaySettings(),
        ),
      ));
      return;
    }
    var ok = await AppNative.openUrl('dshgo://open/');
    if (!ok) ok = await AppNative.openUrl('dshgo://open/phone');
    if (!ok) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('没能打开 DSH：确认已安装 dsh-go')),
        );
      }
      return;
    }
    await OverlayBubble.show('工具箱', [
      const RoutineTool(
        id: 0,
        routineId: 0,
        kind: kToolGo,
        title: '工具箱',
        target: 'toolbox',
      ),
    ]);
  }

  Widget _dateSwitch() {
    final isYesterday = _date == _yesterday();
    Widget chip(String label, bool on, VoidCallback onTap) {
      return Expanded(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 7),
            decoration: BoxDecoration(
              color: on ? _accent : _card,
              borderRadius: BorderRadius.circular(9),
              border: Border.all(color: on ? _accent : _line),
            ),
            alignment: Alignment.center,
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: on ? FontWeight.w700 : FontWeight.w500,
                color: on ? Colors.white : _sub,
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      margin: const EdgeInsets.fromLTRB(0, 2, 0, 4),
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: _line.withOpacity(0.4),
        borderRadius: BorderRadius.circular(11),
      ),
      child: Row(children: [
        chip('今日', !isYesterday, () => _switchDate(yesterday: false)),
        const SizedBox(width: 4),
        chip('昨日', isYesterday, () => _switchDate(yesterday: true)),
      ]),
    );
  }

  Widget _tile(Map<String, String> t) {
    return Material(
      color: _card,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: _busy ? null : () => _push(t['id']!),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: _line),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Row(children: [
                Text('${t['label']}',
                    style: const TextStyle(
                        fontSize: 14, fontWeight: FontWeight.w700, color: _ink)),
                const Spacer(),
                Text('${t['id']}',
                    style: const TextStyle(fontSize: 10, color: _sub)),
              ]),
              const SizedBox(height: 3),
              Text('${t['desc']}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 10.5, color: _sub)),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _bg,
      appBar: AppBar(
        backgroundColor: _bg,
        elevation: 0,
        foregroundColor: _ink,
        title: const Text('反思',
            style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(14, 4, 14, 24),
          children: [
            _dateSwitch(),
            const SizedBox(height: 10),
            Material(
              color: _accent,
              borderRadius: BorderRadius.circular(12),
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: _openDsh,
                child: const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  child: Row(children: [
                    Icon(Icons.chat_bubble_outline,
                        size: 18, color: Colors.white),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text('有问题？直接问 DSH',
                          style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                              color: Colors.white)),
                    ),
                    Icon(Icons.arrow_forward, size: 16, color: Colors.white),
                  ]),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(11),
              decoration: BoxDecoration(
                color: _card,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: _line),
              ),
              child: const Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('七个模板',
                      style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: _ink)),
                  SizedBox(height: 4),
                  Text('点一个模板，App 会把这个模板要的数据聚合后分享给 DSH，由 DSH 来复盘。',
                      style: TextStyle(
                          fontSize: 11.5, color: _sub, height: 1.45)),
                ],
              ),
            ),
            const SizedBox(height: 10),
            GridView.count(
              crossAxisCount: 2,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              mainAxisSpacing: 8,
              crossAxisSpacing: 8,
              childAspectRatio: 3.0,
              children: [for (final t in kPushTemplates) _tile(t)],
            ),
            if (_busy)
              const Padding(
                padding: EdgeInsets.only(top: 14),
                child: Center(
                  child: Text('正在生成并分享…',
                      style: TextStyle(fontSize: 12, color: _sub)),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
