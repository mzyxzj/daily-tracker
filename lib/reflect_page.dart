// 反思页（V6.15）。
//
// 把「反思」从今日摘要卡里的一个按钮，变成随时能进的三个面：
//   1. 问一句：带着此刻的事实（时间 / 电量 / 刚发生的事）直接问，回答很短；
//   2. 今日复盘：把带编号的事实清单交给模型，输出「判断卡 + 唯一一个实验」；
//   3. 实验：到期结算上次让试的事，结算结果进入下一次复盘。
//
// 关键约束：模型只能引用事实清单里的编号；没有证据的判断不许写，
// 并且界面会把「AI 看到的事实」摊开给用户核对。

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:sqflite/sqflite.dart';

import 'deepseek_service.dart';
import 'reflect_bridge.dart';
import 'reflect_pack.dart';

const Color _ink = Color(0xFF0F172A);
const Color _sub = Color(0xFF64748B);
const Color _line = Color(0xFFE2E8F0);
const Color _accent = Color(0xFF4F46E5);
const Color _bg = Color(0xFFF1F5F9);
const Color _card = Colors.white;
const Color _amber = Color(0xFFD97706);
const Color _green = Color(0xFF059669);

const String kQuickSystemPrompt = '你是我的现场「副驾」。只帮我把眼前这件事往前推一小步。\n'
    '总字数不超过 220 字，直接用中文回答：\n'
    '1. 一句话复述你理解的问题；如果信息不够，只问一个最关键的问题，然后停下。\n'
    '2. 一条判断：到底卡在哪（不超过 30 字）。\n'
    '3. 一个现在 10 分钟内能做的下一步：写清具体动作，以及「怎么算做到了」。\n'
    '规则：只依据我给的事实；没记录的事写「未记录」，不要编数字或时段。'
    '电量档是我随手点的自评，不是传感器，不能写成「做某事导致电量变化」。'
    '不要说「加油」「别焦虑」这类空话；不要超过 3 个要点。';

const String kReviewSystemPrompt = '你是我的复盘官。只根据下面带编号的事实记录做判断，不复述原文，不做情绪安慰。\n'
    '规则：\n'
    '- 每条判断必须引用至少一条证据编号（E 开头），没有证据支持的判断不要写。\n'
    '- 禁止给「早睡 / 多运动 / 少玩手机」这类没有对应记录的通用建议。\n'
    '- 电量档是随手点的自评，只说明当时觉得怎样，不是传感器：不要写成'
    '「某事件导致电量/精神变化」，也不要拿「做完电量升了」当作有效的证据。\n'
    '- 「当日推荐与反应」里的拒只是线索，不能单凭次数推出「不喜欢这件事」：'
    '要看清是几点、电量是手记还是推测、连点了几次、拒完之后开始了什么。'
    '引用拒绝时，只能把它当成下面三种解释之一的线索——时机不对 / 这会儿状态不对 / '
    '这件事本身不对，并写明还缺什么证据、哪个解释更可能。\n'
    '- 「近 7 天需关注」只列了异常事件（最多 5 条），其余事件折在最后一行：没列出≠没问题，但不要推测没列出的事件；引用时按里面写的次数说，不把次数换算成「喜欢 / 不喜欢」。\n'
    '- 「今日目标对照」是判断「跑没跑偏」的尺子：先说今天推进了哪个目标、哪些事在「规划外」、核心有没有丢；把力气花在规划外时要直说，不许用「完成率高」来给好话。\n'
    '- 只允许一个实验；动作必须是 30 分钟内能做完的具体动作，写明什么时候做、怎么算成功。\n'
    '- 如果证据不足，就在 findings 里写「数据不足：缺少 X」，不要编造数字或时段。\n'
    '- findings 最多 3 条。\n'
    '- 只输出一个 JSON 对象，不要 Markdown 代码块，不要任何额外文字：\n'
    '{"verdict":"不超过30字，落到核心有没有推进、跑没跑偏",'
    '"findings":[{"claim":"不超过40字","evidence":["E3"],"confidence":"high|mid|low"}],'
    '"experiment":{"hypothesis":"不超过30字","action":"不超过30字的具体动作","when":"什么时候做","criteria":"怎么算成功","days":2},'
    '"stop_doing":"不超过25字，没有就留空字符串"}';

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
  late int _tab;
  String _apiKey = '';
  String _reviewModel = 'deepseek-v4-pro';
  String _reviewEffort = 'low'; // 低=快，高=慢但更细

  // 问一句
  final TextEditingController _askCtrl = TextEditingController();
  bool _asking = false;
  String _quickAnswer = '';
  String _quickError = '';
  List<Map<String, dynamic>> _quickHistory = [];
  bool _templatesExpanded = false;
  bool _shareBusy = false;

  // 复盘
  bool _packLoading = false;
  ReflectPack? _pack;
  bool _showEvidence = false;
  bool _reviewRunning = false;
  String _reviewError = '';
  String _liveReview = '';
  Map<String, dynamic>? _review;
  Map<String, String> _reviewEvidence = {};
  String _reviewRaw = '';
  bool _adopted = false;

  // 实验
  bool _ledgerLoading = true;
  List<ReflectExperiment> _active = [];
  List<ReflectExperiment> _recent = [];

  @override
  void initState() {
    super.initState();
    _date = widget.date ?? _today();
    _tab = widget.initialTab.clamp(0, 2);
    _loadConfig();
    _loadQuickHistory();
    _loadLedger();
    _loadLatestReview();
    if (_tab == 1) _ensurePack();
    if (_tab == 0) _ensurePack(quick: true);
  }

  @override
  void dispose() {
    _askCtrl.dispose();
    super.dispose();
  }

  /// 在「今日 / 昨日」之间切换复盘日期，并重置与日期绑定的所有结果。
  void _switchDate({required bool yesterday}) {
    final target = yesterday ? _yesterday() : _today();
    if (target == _date) return;
    setState(() {
      _date = target;
      _pack = null;
      _packLoading = false;
      _review = null;
      _reviewRaw = '';
      _reviewEvidence = {};
      _reviewError = '';
      _liveReview = '';
      _quickAnswer = '';
      _quickError = '';
      _adopted = false;
    });
    _loadQuickHistory();
    _loadLatestReview();
    if (_tab == 1) _ensurePack();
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

  /// 复盘提问模板：从「事件对不对 → 怎么改 → 执行好不好 → 到没到上限 → 下一步」逐条套用。
  static const List<Map<String, String>> _reviewTemplates = [
    {'label': '哪些事件不符合规划？', 'question': '客观分析：哪些事件本身不符合规划要求？为什么不符合？'},
    {'label': '这些事件该怎么改？', 'question': '不符合要求的事件该怎么改？是删除、保留，还是换频率/时间？'},
    {'label': '哪些事件没执行好？', 'question': '哪些事件没执行好？'},
    {'label': '为什么没执行好？', 'question': '这些事件为什么没执行好？是事件设计问题，还是执行力/精力问题？'},
    {'label': '是否到执行力上限？', 'question': '我现在是不是已经达到执行力上限了？'},
    {'label': '该不该先消化再开新？', 'question': '是不是应该先消化一段时间，再开始新的事件？'},
    {'label': '哪些要聚焦优化？', 'question': '哪些事件值得我聚焦学习去优化？优化时间还是优化效果？'},
  ];

  Future<String?> _getState(String key) async {
    try {
      final rows = await widget.db
          .query('ui_states', where: 'state_key = ?', whereArgs: [key]);
      if (rows.isNotEmpty) return '${rows.first['state_val'] ?? ''}';
    } catch (_) {}
    return null;
  }

  Future<void> _putState(String key, String val) async {
    try {
      await widget.db.insert('ui_states', {'state_key': key, 'state_val': val},
          conflictAlgorithm: ConflictAlgorithm.replace);
    } catch (_) {}
  }

  Future<void> _loadConfig() async {
    String key = '';
    try {
      key = await DeepSeekKeyStore.read();
    } catch (_) {}
    String model = 'deepseek-v4-pro';
    String effort = 'low';
    try {
      final raw = await _getState('deepseek_ai_config');
      if (raw != null && raw.trim().isNotEmpty) {
        final d = jsonDecode(raw);
        if (d is Map) {
          if (key.isEmpty) key = '${d['apiKey'] ?? ''}';
          final m = '${d['reviewModel'] ?? ''}';
          if (m == 'deepseek-flash' || m == 'deepseek-v4-pro') model = m;
          final ef = '${d['reviewEffort'] ?? ''}';
          if (ef == 'low' || ef == 'high') effort = ef;
        }
      }
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _apiKey = key.trim();
      _reviewModel = model;
      _reviewEffort = effort;
    });
  }

  Future<void> _saveConfig() async {
    try {
      await DeepSeekKeyStore.write(_apiKey.trim());
    } catch (_) {}
    try {
      Map<String, dynamic> cfg = {};
      final raw = await _getState('deepseek_ai_config');
      if (raw != null && raw.trim().isNotEmpty) {
        final d = jsonDecode(raw);
        if (d is Map) cfg = Map<String, dynamic>.from(d);
      }
      cfg['reviewModel'] = _reviewModel;
      cfg['reviewEffort'] = _reviewEffort;
      cfg['apiKey'] = '';
      await _putState('deepseek_ai_config', jsonEncode(cfg));
    } catch (_) {}
  }

  Future<bool> _ensureKey() async {
    if (_apiKey.trim().isNotEmpty) return true;
    await _openSettings();
    return _apiKey.trim().isNotEmpty;
  }

  Future<void> _openSettings() async {
    final keyCtrl = TextEditingController(text: _apiKey);
    var model = _reviewModel;
    var effort = _reviewEffort;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: const Text('反思设置', style: TextStyle(fontSize: 16)),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
              controller: keyCtrl,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: 'DeepSeek API Key',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 12),
            Row(children: [
              const Text('复盘模型', style: TextStyle(fontSize: 12.5, color: _sub)),
              const SizedBox(width: 10),
              DropdownButton<String>(
                value: model,
                items: const [
                  DropdownMenuItem(value: 'deepseek-v4-pro', child: Text('v4-pro（深想）', style: TextStyle(fontSize: 12.5))),
                  DropdownMenuItem(value: 'deepseek-flash', child: Text('flash（快）', style: TextStyle(fontSize: 12.5))),
                ],
                onChanged: (v) => setD(() => model = v ?? 'deepseek-v4-pro'),
              ),
            ]),
            const SizedBox(height: 10),
            Row(children: [
              const Text('思考深度', style: TextStyle(fontSize: 12.5, color: _sub)),
              const SizedBox(width: 10),
              DropdownButton<String>(
                value: effort,
                items: const [
                  DropdownMenuItem(value: 'low', child: Text('快（低）', style: TextStyle(fontSize: 12.5))),
                  DropdownMenuItem(value: 'high', child: Text('细（高）', style: TextStyle(fontSize: 12.5))),
                ],
                onChanged: (v) => setD(() => effort = v ?? 'low'),
              ),
            ]),
            const SizedBox(height: 6),
            const Text('「问一句」固定用 flash，延迟低；复盘用 v4-pro。复盘慢的话把思考深度调到「快」。',
                style: TextStyle(fontSize: 10.5, color: _sub)),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
            FilledButton(
              onPressed: () async {
                setState(() {
                  _apiKey = keyCtrl.text.trim();
                  _reviewModel = model;
                  _reviewEffort = effort;
                });
                await _saveConfig();
                if (ctx.mounted) Navigator.pop(ctx);
              },
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
    keyCtrl.dispose();
  }

  // ---------------- 与模型通信 ----------------

  Future<String> _callModel({
    required String system,
    required String user,
    required String model,
    required String effort,
    int timeoutSec = 120,
    void Function(String reasoning, String content)? onDelta,
  }) async {
    Object? lastErr;
    var curEffort = effort;
    // 深想模型 + 长提示词时，DeepSeek 偶尔会在生成中途断连
    // （HttpException: Connection closed while receiving data）。
    // 这类是瞬时网络问题，重试通常能成；鉴权 / 余额 / 参数错误不重试。
    // 思考阶段最容易因网络空闲被掐断，所以第一次失败后降级为「关思考」重试，
    // 更快、也更不容易再断。
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        final res = await DeepSeekCall().run(
          config: DeepSeekConfig(
            apiKey: _apiKey.trim(),
            model: model,
            effort: curEffort,
          ),
          systemPrompt: system,
          userPrompt: user,
          stream: onDelta != null,
          onDelta: onDelta,
          timeout: Duration(seconds: timeoutSec),
        );
        return res.content.trim();
      } catch (e) {
        lastErr = e;
        final m = '$e';
        final transient = m.contains('Connection closed') ||
            m.contains('Connection reset') ||
            m.contains('连接中断') ||
            m.contains('网络连接失败') ||
            m.contains('请求超时');
        if (!transient || attempt == 2) break;
        if (curEffort != 'disabled') curEffort = 'disabled';
        await Future<void>.delayed(const Duration(seconds: 2));
      }
    }
    throw lastErr!;
  }

  // ---------------- 问一句 ----------------

  Future<void> _loadQuickHistory() async {
    final list = await ReflectDb.notesOfDay(widget.db, _date, kind: 'quick', limit: 5);
    if (mounted) setState(() => _quickHistory = list);
  }

  Future<void> _sendAsk() async {
    final q = _askCtrl.text.trim();
    if (q.isEmpty || _asking) return;
    if (!await _ensureKey()) return;
    setState(() {
      _asking = true;
      _quickAnswer = '';
      _quickError = '';
    });
    try {
      final pack = await buildQuickPack(
        widget.db,
        date: _date,
        contextLine: widget.contextLine,
      );
      final user = '${pack.text}\n\n【我的问题】$q';
      final ans = await _callModel(
        system: kQuickSystemPrompt,
        user: user,
        model: 'deepseek-flash',
        effort: 'disabled',
        timeoutSec: 60,
      );
      if (!mounted) return;
      setState(() {
        _quickAnswer = ans.isEmpty ? '（模型没有返回内容）' : ans;
        _asking = false;
      });
      _askCtrl.clear();
      if (ans.isNotEmpty) {
        await ReflectDb.addNote(
          widget.db,
          date: _date,
          kind: 'quick',
          question: q,
          answer: ans,
          meta: {'context': widget.contextLine ?? ''},
        );
        _loadQuickHistory();
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _asking = false;
        _quickError = '$e';
      });
    }
  }

  // ---------------- 今日复盘 ----------------

  Future<void> _ensurePack({bool quick = false}) async {
    if (_pack != null || _packLoading) return;
    setState(() => _packLoading = true);
    try {
      final p = await buildReviewPack(widget.db, date: _date);
      if (mounted) {
        setState(() {
          _pack = p;
          _packLoading = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _packLoading = false);
    }
  }

  Future<void> _loadLatestReview() async {
    final row = await ReflectDb.latestReview(widget.db, _date);
    if (row == null || !mounted) return;
    Map<String, dynamic>? parsed;
    Map<String, String> ev = {};
    try {
      final metaRaw = '${row['meta_json'] ?? ''}'.trim();
      if (metaRaw.isNotEmpty) {
        final meta = jsonDecode(metaRaw);
        if (meta is Map) {
          final p = meta['parsed'];
          if (p is Map) parsed = Map<String, dynamic>.from(p);
          final e = meta['evidence'];
          if (e is Map) {
            e.forEach((k, v) => ev['$k'] = '$v');
          }
        }
      }
    } catch (_) {}
    if (parsed == null) {
      parsed = parseReviewJson('${row['answer'] ?? ''}');
    }
    setState(() {
      _review = parsed;
      _reviewRaw = '${row['answer'] ?? ''}';
      _reviewEvidence = ev;
      _adopted = false;
    });
  }

  Future<void> _runReview() async {
    if (_reviewRunning) return;
    if (!await _ensureKey()) return;
    setState(() {
      _reviewRunning = true;
      _reviewError = '';
      _liveReview = '';
    });
    try {
      final pack = _pack ?? await buildReviewPack(widget.db, date: _date);
      final raw = await _callModel(
        system: kReviewSystemPrompt,
        user: '以下是今天的事实记录，请按规则输出复盘 JSON：\n\n${pack.text}',
        model: _reviewModel,
        effort: _reviewEffort,
        timeoutSec: 300,
        onDelta: (reasoning, content) {
          if (!mounted) return;
          setState(() {
            if (content.trim().isNotEmpty) {
              _liveReview = content;
            } else if (reasoning.trim().isNotEmpty) {
              _liveReview = '正在思考…（已 ${reasoning.trim().length} 字）';
            }
          });
        },
      );
      final parsed = parseReviewJson(raw);
      if (!mounted) return;
      setState(() {
        _pack = pack;
        _reviewRaw = raw;
        _review = parsed;
        _reviewEvidence = pack.evidence;
        _reviewRunning = false;
        _liveReview = '';
        _adopted = false;
        if (parsed == null) {
          _reviewError = '模型没有按 JSON 返回，原文在下面';
        }
      });
      await ReflectDb.addNote(
        widget.db,
        date: _date,
        kind: 'review',
        question: _date == _yesterday() ? '昨日复盘 $_date' : '今日复盘 $_date',
        answer: raw,
        meta: {
          'evidence': pack.evidence,
          if (parsed != null) 'parsed': parsed,
        },
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _reviewRunning = false;
        _reviewError = '$e';
      });
    }
  }

  Future<void> _adoptExperiment(Map<String, dynamic> exp) async {
    if (_adopted) return;
    final hypothesis = '${exp['hypothesis'] ?? ''}'.trim();
    final action = '${exp['action'] ?? ''}'.trim();
    final criteria = '${exp['criteria'] ?? ''}'.trim();
    if (action.isEmpty || criteria.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('这个实验缺动作或判据，没法跟踪')));
      return;
    }
    final days = int.tryParse('${exp['days'] ?? '2'}') ?? 2;
    await ReflectDb.addExperiment(
      widget.db,
      date: _date,
      hypothesis: hypothesis.isEmpty ? action : hypothesis,
      action: action,
      whenText: '${exp['when'] ?? ''}'.trim(),
      criteria: criteria,
      checkDays: days,
    );
    if (!mounted) return;
    setState(() => _adopted = true);
    _loadLedger();
    ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已加入实验台账，$days 天后提醒你结算')));
  }

  // ---------------- 实验台账 ----------------

  Future<void> _loadLedger() async {
    final active = await ReflectDb.activeExperiments(widget.db);
    final recent = await ReflectDb.recentExperiments(widget.db, limit: 20);
    if (!mounted) return;
    setState(() {
      _active = active;
      _recent = recent.where((e) => !e.active).toList();
      _ledgerLoading = false;
    });
  }

  Future<void> _settle(ReflectExperiment e, String status) async {
    await ReflectDb.settleExperiment(widget.db, e.id, status: status);
    _loadLedger();
    if (!mounted) return;
    final label = status == 'done' ? '记为「做到了」' : (status == 'failed' ? '记为「没做到」' : '已放弃');
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('实验#${e.id} $label，下次复盘会带上这个结果')));
  }

  // ---------------- UI ----------------

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _bg,
      appBar: AppBar(
        backgroundColor: _bg,
        elevation: 0,
        foregroundColor: _ink,
        title: const Text('反思', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
        actions: [
          IconButton(
            tooltip: '设置',
            onPressed: _openSettings,
            icon: const Icon(Icons.settings_outlined, size: 20, color: _sub),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(children: [
          _dateSwitch(),
          _tabBar(),
          Expanded(
            child: _tab == 0
                ? _askView()
                : (_tab == 1 ? _reviewView() : _ledgerView()),
          ),
        ]),
      ),
    );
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
      margin: const EdgeInsets.fromLTRB(14, 2, 14, 4),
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

  Widget _tabBar() {
    Widget item(int i, String label, {int? badge}) {
      final on = _tab == i;
      return Expanded(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            setState(() => _tab = i);
            if (i == 1) _ensurePack();
          },
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 9),
            decoration: BoxDecoration(
              color: on ? _card : Colors.transparent,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: on ? _line : Colors.transparent),
            ),
            alignment: Alignment.center,
            child: Text(
              badge != null && badge > 0 ? '$label $badge' : label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: on ? FontWeight.w700 : FontWeight.w500,
                color: on ? _accent : _sub,
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      margin: const EdgeInsets.fromLTRB(14, 4, 14, 8),
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: const Color(0xFFE2E8F0).withOpacity(0.55),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(children: [
        item(0, '问一句'),
        item(1, '今日复盘'),
        item(2, '实验', badge: _active.length),
      ]),
    );
  }

  // ---- 问一句 ----

  Widget _askView() {
    final ctx = (widget.contextLine ?? '').trim();
    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 4, 14, 24),
      children: [
        Container(
          padding: const EdgeInsets.all(11),
          decoration: BoxDecoration(
            color: _card,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: _line),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              const Icon(Icons.bolt, size: 15, color: _accent),
              const SizedBox(width: 4),
              const Text('此刻会带上：时间 · 电量档 · 今天已完成/中断的事',
                  style: TextStyle(fontSize: 11, color: _sub)),
            ]),
            if (ctx.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text('场景：$ctx',
                  style: const TextStyle(fontSize: 12, color: _ink, height: 1.4)),
            ],
          ]),
        ),
        const SizedBox(height: 10),
        Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: _card,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: _line),
          ),
          child: Column(children: [
            TextField(
              controller: _askCtrl,
              minLines: 2,
              maxLines: 4,
              enabled: !_asking,
              style: const TextStyle(fontSize: 13.5, height: 1.45),
              decoration: const InputDecoration(
                hintText: '一句话说清现在卡在哪 / 刚出了什么事（不用整理）',
                hintStyle: TextStyle(fontSize: 12.5, color: _sub),
                border: InputBorder.none,
              ),
            ),
            Row(children: [
              const Spacer(),
              if (_quickAnswer.isNotEmpty || _quickError.isNotEmpty)
                TextButton(
                  onPressed: _asking ? null : () => setState(() {
                    _quickAnswer = '';
                    _quickError = '';
                  }),
                  child: const Text('清空', style: TextStyle(fontSize: 12, color: _sub)),
                ),
              FilledButton.icon(
                onPressed: _asking ? null : _sendAsk,
                style: FilledButton.styleFrom(
                  backgroundColor: _accent,
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  minimumSize: const Size(0, 34),
                ),
                icon: _asking
                    ? const SizedBox(
                        width: 13,
                        height: 13,
                        child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                    : const Icon(Icons.send, size: 14),
                label: Text(_asking ? '在想…' : '问', style: const TextStyle(fontSize: 12.5)),
              ),
            ]),
          ]),
        ),
        const SizedBox(height: 10),
        Container(
          decoration: BoxDecoration(
            color: _card,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: _line),
          ),
          child: Column(children: [
            InkWell(
              onTap: () => setState(() => _templatesExpanded = !_templatesExpanded),
              child: Padding(
                padding: const EdgeInsets.all(11),
                child: Row(children: [
                  const Icon(Icons.help_outline, size: 16, color: _accent),
                  const SizedBox(width: 6),
                  const Expanded(
                    child: Text('复盘提问模板',
                        style: TextStyle(fontSize: 12.5, color: _ink, fontWeight: FontWeight.w600)),
                  ),
                  Text(_templatesExpanded ? '收起' : '展开',
                      style: const TextStyle(fontSize: 11.5, color: _accent)),
                  Icon(_templatesExpanded ? Icons.expand_less : Icons.expand_more,
                      size: 18, color: _sub),
                ]),
              ),
            ),
            if (_templatesExpanded)
              Padding(
                padding: const EdgeInsets.fromLTRB(11, 0, 11, 11),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final t in _reviewTemplates) _templateChip(t),
                  ],
                ),
              ),
          ]),
        ),
        const SizedBox(height: 10),
        Container(
          padding: const EdgeInsets.all(11),
          decoration: BoxDecoration(
            color: _card,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: _line),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Row(children: [
              Icon(Icons.ios_share, size: 15, color: _accent),
              SizedBox(width: 4),
              Text('一键推给 DSH 分析',
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: _ink)),
              SizedBox(width: 6),
              Text('点模板 → 选 dsh-go 分享',
                  style: TextStyle(fontSize: 11, color: _sub)),
            ]),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final t in kPushTemplates)
                  Material(
                    color: const Color(0xFFEEF2FF),
                    borderRadius: BorderRadius.circular(9),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(9),
                      onTap: _shareBusy ? null : () => _shareTemplate(t['id']!),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('${t['label']} · ${t['id']}',
                                style: const TextStyle(
                                    fontSize: 13, fontWeight: FontWeight.w600, color: Color(0xFF4338CA))),
                            Text('${t['desc']}',
                                style: const TextStyle(fontSize: 10.5, color: _sub)),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ]),
        ),
        if (_quickError.isNotEmpty) ...[
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: const Color(0xFFFEF2F2),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0xFFFECACA)),
            ),
            child: Text(_quickError,
                style: const TextStyle(fontSize: 12, color: Color(0xFF991B1B), height: 1.45)),
          ),
        ],
        if (_quickAnswer.isNotEmpty) ...[
          const SizedBox(height: 10),
          _answerCard('刚才这一问的结论', _quickAnswer),
        ],
        if (_quickHistory.isNotEmpty) ...[
          const SizedBox(height: 16),
          const Text('今天问过的', style: TextStyle(fontSize: 11.5, color: _sub)),
          const SizedBox(height: 6),
          for (final n in _quickHistory)
            if (n['id'] != null && '${n['answer'] ?? ''}' != _quickAnswer)
              Container(
                margin: const EdgeInsets.only(bottom: 6),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: _card.withOpacity(0.7),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: _line),
                ),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('${n['question'] ?? ''}',
                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: _ink)),
                  const SizedBox(height: 4),
                  SelectableText('${n['answer'] ?? ''}',
                      style: const TextStyle(fontSize: 11.5, color: _sub, height: 1.5)),
                ]),
              ),
        ],
      ],
    );
  }

  Widget _templateChip(Map<String, String> t) {
    return Material(
      color: const Color(0xFFF1F5F9),
      borderRadius: BorderRadius.circular(9),
      child: InkWell(
        borderRadius: BorderRadius.circular(9),
        onTap: () {
          _askCtrl.text = t['question'] ?? '';
          setState(() {
            _quickAnswer = '';
            _quickError = '';
          });
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          child: Text(
            t['label'] ?? '',
            style: const TextStyle(
              fontSize: 12,
              color: Color(0xFF334155),
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _shareTemplate(String template) async {
    if (_shareBusy) return;
    setState(() => _shareBusy = true);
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
      if (mounted) setState(() => _shareBusy = false);
    }
  }

  Widget _answerCard(String title, String body) {
    return Container(
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: _card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _accent.withOpacity(0.35)),
        boxShadow: [
          BoxShadow(
            color: _accent.withOpacity(0.06),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Icon(Icons.auto_awesome, size: 14, color: _accent),
          const SizedBox(width: 5),
          Text(title, style: const TextStyle(fontSize: 11.5, color: _accent, fontWeight: FontWeight.w700)),
          const Spacer(),
          GestureDetector(
            onTap: () {
              Clipboard.setData(ClipboardData(text: body));
              ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('已复制'), duration: Duration(seconds: 1)));
            },
            child: const Icon(Icons.copy, size: 14, color: _sub),
          ),
        ]),
        const SizedBox(height: 8),
        SelectableText(body,
            style: const TextStyle(fontSize: 13, color: _ink, height: 1.55)),
      ]),
    );
  }

  // ---- 今日复盘 ----

  Widget _reviewView() {
    if (_packLoading && _pack == null) {
      return const Center(
          child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)));
    }
    final pack = _pack;
    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 4, 14, 24),
      children: [
        // 事实清单（可核对）
        if (pack != null)
          Container(
            decoration: BoxDecoration(
              color: _card,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: _line),
            ),
            child: Column(children: [
              InkWell(
                onTap: () => setState(() => _showEvidence = !_showEvidence),
                child: Padding(
                  padding: const EdgeInsets.all(11),
                  child: Row(children: [
                    const Icon(Icons.fact_check_outlined, size: 16, color: _sub),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text('AI 将看到的事实：${pack.evidence.length} 条',
                          style: const TextStyle(fontSize: 12.5, color: _ink, fontWeight: FontWeight.w600)),
                    ),
                    Text(_showEvidence ? '收起' : '核对',
                        style: const TextStyle(fontSize: 11.5, color: _accent)),
                    Icon(_showEvidence ? Icons.expand_less : Icons.expand_more,
                        size: 18, color: _sub),
                  ]),
                ),
              ),
              if (_showEvidence)
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.fromLTRB(11, 0, 11, 11),
                  child: SelectableText(
                    pack.text,
                    style: const TextStyle(fontSize: 10.5, color: _sub, height: 1.55),
                  ),
                ),
            ]),
          ),
        const SizedBox(height: 10),
        SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            onPressed: _reviewRunning ? null : _runReview,
            style: FilledButton.styleFrom(
              backgroundColor: _accent,
              padding: const EdgeInsets.symmetric(vertical: 12),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(11)),
            ),
            icon: _reviewRunning
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                : const Icon(Icons.auto_awesome, size: 16),
            label: Text(
              _reviewRunning
                  ? '正在对照事实清单…'
                  : (_review == null
                      ? (_date == _yesterday() ? '生成昨日复盘' : '生成今日复盘')
                      : '重新生成'),
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
            ),
          ),
        ),
        if (_reviewRunning && _liveReview.isNotEmpty) ...[
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: _card,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: _line),
            ),
            child: SelectableText(
              _liveReview,
              style: const TextStyle(fontSize: 12.5, color: _sub, height: 1.55),
            ),
          ),
        ],
        if (_reviewError.isNotEmpty) ...[
          const SizedBox(height: 10),
          Text(_reviewError,
              style: const TextStyle(fontSize: 11.5, color: Color(0xFFB91C1C), height: 1.45)),
        ],
        if (_review != null) ...[
          const SizedBox(height: 12),
          _reviewCards(_review!),
        ] else if (_reviewRaw.trim().isNotEmpty) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: _card,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: _line),
            ),
            child: SelectableText(_reviewRaw,
                style: const TextStyle(fontSize: 12.5, color: _ink, height: 1.55)),
          ),
        ],
        const SizedBox(height: 14),
        const Text(
          '规则：每条判断都要引用事实编号；没有证据的判断会显示「无依据」；一次只给一个实验。',
          style: TextStyle(fontSize: 10.5, color: _sub, height: 1.5),
        ),
      ],
    );
  }

  Widget _reviewCards(Map<String, dynamic> r) {
    final verdict = '${r['verdict'] ?? ''}'.trim();
    final findingsRaw = r['findings'];
    final findings = <Map<String, dynamic>>[];
    if (findingsRaw is List) {
      for (final e in findingsRaw) {
        if (e is Map) findings.add(Map<String, dynamic>.from(e));
      }
    }
    final expRaw = r['experiment'];
    Map<String, dynamic>? exp;
    if (expRaw is Map) exp = Map<String, dynamic>.from(expRaw);
    final stop = '${r['stop_doing'] ?? ''}'.trim();

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (verdict.isNotEmpty)
        Container(
          padding: const EdgeInsets.all(13),
          decoration: BoxDecoration(
            color: _accent,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('总判断',
                style: TextStyle(fontSize: 10.5, color: Colors.white70, fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            SelectableText(verdict,
                style: const TextStyle(
                    fontSize: 15, color: Colors.white, fontWeight: FontWeight.w700, height: 1.35)),
          ]),
        ),
      if (findings.isNotEmpty) ...[
        const SizedBox(height: 10),
        for (final f in findings) ...[
          Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: _card,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: _line),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SelectableText('${f['claim'] ?? ''}'.trim(),
                  style: const TextStyle(fontSize: 13, color: _ink, fontWeight: FontWeight.w600, height: 1.4)),
              const SizedBox(height: 7),
              _evidenceLine(f),
            ]),
          ),
        ],
      ],
      if (exp != null) ...[
        const SizedBox(height: 2),
        Container(
          padding: const EdgeInsets.all(13),
          decoration: BoxDecoration(
            color: _card,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: _green.withOpacity(0.45)),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              const Icon(Icons.science_outlined, size: 15, color: _green),
              const SizedBox(width: 5),
              const Text('接下来 1 个实验',
                  style: TextStyle(fontSize: 12, color: _green, fontWeight: FontWeight.w700)),
              const Spacer(),
              Text('${exp['days'] ?? 2} 天后结算',
                  style: const TextStyle(fontSize: 10.5, color: _sub)),
            ]),
            const SizedBox(height: 8),
            _kv('假设', '${exp['hypothesis'] ?? ''}'),
            _kv('动作', '${exp['action'] ?? ''}'),
            _kv('何时', '${exp['when'] ?? ''}'),
            _kv('判据', '${exp['criteria'] ?? ''}'),
            const SizedBox(height: 6),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: _adopted ? null : () => _adoptExperiment(exp!),
                style: OutlinedButton.styleFrom(
                  foregroundColor: _green,
                  side: BorderSide(color: _green.withOpacity(0.5)),
                  padding: const EdgeInsets.symmetric(vertical: 9),
                ),
                icon: Icon(_adopted ? Icons.check : Icons.add, size: 15),
                label: Text(_adopted ? '已加入台账' : '采纳，开始跟踪',
                    style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
              ),
            ),
          ]),
        ),
      ],
      if (stop.isNotEmpty) ...[
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: const Color(0xFFFEF2F2),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: const Color(0xFFFECACA)),
          ),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('先别做', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: Color(0xFFB91C1C))),
            const SizedBox(width: 8),
            Expanded(
              child: SelectableText(stop,
                  style: const TextStyle(fontSize: 12.5, color: Color(0xFF7F1D1D), height: 1.4)),
            ),
          ]),
        ),
      ],
    ]);
  }

  Widget _kv(String k, String v) {
    final val = v.trim();
    if (val.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(
          width: 30,
          child: Text(k, style: const TextStyle(fontSize: 11.5, color: _sub)),
        ),
        Expanded(
          child: SelectableText(val,
              style: const TextStyle(fontSize: 12.5, color: _ink, height: 1.4)),
        ),
      ]),
    );
  }

  Widget _evidenceLine(Map<String, dynamic> f) {
    final raw = f['evidence'];
    final ids = <String>[];
    if (raw is List) {
      for (final e in raw) {
        final s = '$e'.trim();
        if (s.isNotEmpty) ids.add(s);
      }
    }
    final conf = '${f['confidence'] ?? ''}'.trim();
    final resolved = <String>[];
    for (final id in ids) {
      final txt = _reviewEvidence[id];
      if (txt != null && txt.trim().isNotEmpty) {
        final t = txt.length > 46 ? '${txt.substring(0, 46)}…' : txt;
        resolved.add('[$id] $t');
      } else {
        resolved.add('[$id]');
      }
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (resolved.isEmpty)
        const Text('无依据（模型没有引用事实编号，这条请打问号）',
            style: TextStyle(fontSize: 10.5, color: Color(0xFFB91C1C)))
      else
        for (final s in resolved)
          Padding(
            padding: const EdgeInsets.only(bottom: 2),
            child: Text(s, style: const TextStyle(fontSize: 10.5, color: _sub, height: 1.4)),
          ),
      if (conf.isNotEmpty) ...[
        const SizedBox(height: 3),
        Text(
          conf == 'high' ? '把握：高' : (conf == 'low' ? '把握：低' : '把握：中'),
          style: const TextStyle(fontSize: 10, color: _sub),
        ),
      ],
    ]);
  }

  // ---- 实验台账 ----

  Widget _ledgerView() {
    if (_ledgerLoading) {
      return const Center(
          child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)));
    }
    final today = _today();
    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 4, 14, 24),
      children: [
        const Text(
          '复盘给出的建议，采纳后变成这里的实验。到期回来点一下结果——下次复盘会带上它，模型才能知道上次那招到底有没有用。',
          style: TextStyle(fontSize: 11, color: _sub, height: 1.5),
        ),
        const SizedBox(height: 10),
        if (_active.isEmpty && _recent.isEmpty)
          Container(
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              color: _card,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: _line),
            ),
            child: const Text('还没有实验。先去「今日复盘」生成一次，把里面那个实验采纳进来。',
                style: TextStyle(fontSize: 12, color: _sub, height: 1.5)),
          ),
        for (final e in _active) ...[
          _expCard(e, today),
          const SizedBox(height: 8),
        ],
        if (_recent.isNotEmpty) ...[
          const SizedBox(height: 8),
          const Text('已结算', style: TextStyle(fontSize: 11.5, color: _sub)),
          const SizedBox(height: 6),
          for (final e in _recent) ...[
            Container(
              margin: const EdgeInsets.only(bottom: 6),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: _card.withOpacity(0.7),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: _line),
              ),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                _statusPill(e.statusLabel, e.status),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(e.hypothesis,
                        style: const TextStyle(fontSize: 12, color: _ink, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 2),
                    Text('${e.action}${e.whenText.isEmpty ? '' : ' · ${e.whenText}'}',
                        style: const TextStyle(fontSize: 11, color: _sub, height: 1.4)),
                  ]),
                ),
              ]),
            ),
          ],
        ],
      ],
    );
  }

  Widget _statusPill(String label, String status) {
    final color = status == 'done'
        ? _green
        : (status == 'skipped' ? _sub : const Color(0xFFB91C1C));
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withOpacity(0.10),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(label, style: TextStyle(fontSize: 10, color: color, fontWeight: FontWeight.w600)),
    );
  }

  Widget _expCard(ReflectExperiment e, String today) {
    final overdue = today.compareTo(e.dueDate) > 0;
    final dueToday = today == e.dueDate;
    return Container(
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: _card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: overdue ? _amber.withOpacity(0.6) : _line,
          width: overdue ? 1.3 : 1,
        ),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(
            child: Text(e.hypothesis,
                style: const TextStyle(fontSize: 13, color: _ink, fontWeight: FontWeight.w700, height: 1.35)),
          ),
          const SizedBox(width: 8),
          Text(
            overdue ? '已到期' : (dueToday ? '今天到期' : '${e.dueDate} 到期'),
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: (overdue || dueToday) ? FontWeight.w700 : FontWeight.w400,
              color: (overdue || dueToday) ? _amber : _sub,
            ),
          ),
        ]),
        const SizedBox(height: 7),
        _kv('动作', e.action),
        if (e.whenText.isNotEmpty) _kv('何时', e.whenText),
        _kv('判据', e.criteria),
        const SizedBox(height: 4),
        Row(children: [
          Expanded(
            child: OutlinedButton(
              onPressed: () => _settle(e, 'done'),
              style: OutlinedButton.styleFrom(
                foregroundColor: _green,
                side: BorderSide(color: _green.withOpacity(0.5)),
                padding: const EdgeInsets.symmetric(vertical: 7),
                minimumSize: const Size(0, 32),
              ),
              child: const Text('做到了', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600)),
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: OutlinedButton(
              onPressed: () => _settle(e, 'failed'),
              style: OutlinedButton.styleFrom(
                foregroundColor: const Color(0xFFB91C1C),
                side: BorderSide(color: const Color(0xFFB91C1C).withOpacity(0.35)),
                padding: const EdgeInsets.symmetric(vertical: 7),
                minimumSize: const Size(0, 32),
              ),
              child: const Text('没做到', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600)),
            ),
          ),
          const SizedBox(width: 6),
          TextButton(
            onPressed: () => _settle(e, 'skipped'),
            style: TextButton.styleFrom(
              foregroundColor: _sub,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
              minimumSize: const Size(0, 32),
            ),
            child: const Text('放弃', style: TextStyle(fontSize: 11.5)),
          ),
        ]),
      ]),
    );
  }
}
