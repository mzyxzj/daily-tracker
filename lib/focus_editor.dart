import 'package:flutter/material.dart';
import 'package:sqflite/sqflite.dart';

import 'focus_board.dart';

class FocusEditor extends StatefulWidget {
  final Database db;
  final String date;
  final FocusRow? existing;
  final List<FocusRow> dimensions;
  final List<FocusRow> tasks;

  const FocusEditor({
    super.key,
    required this.db,
    required this.date,
    required this.existing,
    required this.dimensions,
    required this.tasks,
  });

  @override
  State<FocusEditor> createState() => _FocusEditorState();
}

class _FocusEditorState extends State<FocusEditor> {
  static const _ink = Color(0xFF0F172A);
  static const _sub = Color(0xFF64748B);
  static const _faint = Color(0xFF94A3B8);
  static const _line = Color(0xFFE2E8F0);
  static const _soft = Color(0xFFF8FAFC);
  static const _page = Color(0xFFF1F5F9);
  static const _primary = Color(0xFF4F46E5);
  static const _green = Color(0xFF047857);
  static const _amber = Color(0xFFB45309);

  late final TextEditingController _step;
  late final TextEditingController _criteria;
  late final TextEditingController _multiplier;
  final TextEditingController _newDimension = TextEditingController();
  late String _dimension;
  List<FocusRow> _allDimensions = [];
  List<FocusRow> _presets = [];
  bool _saving = false;
  bool _addingDimension = false;
  bool _orderExpanded = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final row = widget.existing;
    _dimension = row == null ? '' : FocusBoardDb.dimension(row['title']);
    _allDimensions = List<FocusRow>.from(widget.dimensions);
    _presets = _visiblePresets(_allDimensions);
    _step = TextEditingController(
      text: row == null ? '' : FocusBoardDb.taskName(row),
    );
    _criteria = TextEditingController(
      text: (row?['done_criteria'] as String?) ?? '',
    );
    _multiplier = TextEditingController(
      text:
          focusPercentNumber((row?['multiplier'] as num?)?.toDouble() ?? 1.0),
    );
  }

  @override
  void dispose() {
    _step.dispose();
    _criteria.dispose();
    _multiplier.dispose();
    _newDimension.dispose();
    super.dispose();
  }

  List<FocusRow> _visiblePresets(List<FocusRow> rows) =>
      rows.where((row) => ((row['hidden'] as int?) ?? 0) == 0).toList();

  Future<void> _refreshCatalog() async {
    final all = await FocusBoardDb.catalog(widget.db);
    _allDimensions = all;
    _presets = _visiblePresets(all);
  }

  Color _dimColor(String name) {
    for (final row in _allDimensions) {
      if (row['name'] == name) {
        return focusDimensionColor(row['id'] as int);
      }
    }
    final seed = name.codeUnits.fold<int>(0, (sum, unit) => sum + unit);
    return focusDimensionColor(seed);
  }

  Future<void> _addPreset() async {
    final name = _newDimension.text.trim();
    if (name.isEmpty || _addingDimension) return;
    setState(() {
      _addingDimension = true;
      _error = null;
    });
    try {
      if (!_presets.any((row) => row['name'] == name)) {
        await FocusBoardDb.addPreset(widget.db, name);
      }
      await _refreshCatalog();
      if (!mounted) return;
      setState(() {
        _dimension = name;
        _newDimension.clear();
        _addingDimension = false;
      });
      FocusScope.of(context).unfocus();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _addingDimension = false;
        _error = '维度没有保存上，请重试';
      });
    }
  }

  Future<void> _removePreset(String name) async {
    if (_saving) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dctx) => AlertDialog(
        backgroundColor: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text(
          '移除维度预设？',
          style:
              TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: _ink),
        ),
        content: Text(
          '「$name」会从预设列表里移除，已经创建的聚焦任务不受影响。',
          style: const TextStyle(fontSize: 13, height: 1.5, color: _sub),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: _amber,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(dctx, true),
            child: const Text('移除'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await FocusBoardDb.removePreset(widget.db, name);
    await _refreshCatalog();
    if (!mounted) return;
    setState(() {
      if (_dimension == name && widget.existing == null) _dimension = '';
    });
  }

  Future<void> _save() async {
    if (_saving) return;
    final step = _step.text.trim();
    if (_dimension.trim().isEmpty) {
      setState(() => _error = '请先选择或新增一个聚焦维度');
      return;
    }
    if (step.isEmpty) {
      setState(() => _error = '请填写下一步要做什么');
      return;
    }
    final percent = double.tryParse(_multiplier.text.trim());
    final multiplier = percent == null || !percent.isFinite || percent <= -100
        ? 1.0
        : focusPercentToMultiplier(percent);
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      // 同一维度内上下顺序就是前置关系，不再手写前置任务。
      final merged = await FocusBoardDb.save(
        widget.db,
        date: widget.date,
        title: FocusBoardDb.dimension(_dimension),
        step: step,
        criteria: _criteria.text.trim(),
        multiplier: multiplier,
        prerequisite: null,
        id: widget.existing?['id'] as int?,
      );
      if (mounted) Navigator.pop(context, merged);
    } on FocusEditException catch (error) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = error.message;
        });
      }
    } catch (error) {
      if (mounted) {
        var msg = error.toString();
        if (msg.length > 140) msg = '${msg.substring(0, 140)}…';
        setState(() {
          _saving = false;
          _error = '保存失败：$msg';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final bottomInset = media.viewInsets.bottom;
    final maxHeight = (media.size.height - bottomInset) * 0.92;
    final accent = _dimension.isEmpty ? _primary : _dimColor(_dimension);
    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Material(
          color: _page,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
          clipBehavior: Clip.antiAlias,
          child: SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _grabber(),
                _header(),
                Flexible(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(14, 4, 14, 14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _taskCard(accent),
                        const SizedBox(height: 10),
                        _dimensionCard(accent),
                        const SizedBox(height: 10),
                        _criteriaCard(),
                        const SizedBox(height: 10),
                        _multiplierCard(accent),
                        if (_dimension.isNotEmpty) ...[
                          const SizedBox(height: 10),
                          _orderCard(accent),
                        ],
                        if (_error != null) ...[
                          const SizedBox(height: 10),
                          _errorBanner(),
                        ],
                      ],
                    ),
                  ),
                ),
                _actionBar(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _grabber() => Center(
        child: Container(
          margin: const EdgeInsets.only(top: 8, bottom: 2),
          width: 40,
          height: 4,
          decoration: BoxDecoration(
            color: const Color(0xFFCBD5E1),
            borderRadius: BorderRadius.circular(2),
          ),
        ),
      );

  Widget _header() => Padding(
        padding: const EdgeInsets.fromLTRB(18, 6, 8, 6),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    widget.existing == null ? '新增战略聚焦' : '编辑战略聚焦',
                    style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      color: _ink,
                    ),
                  ),
                  const SizedBox(height: 2),
                  const Text(
                    '先定维度，再排顺序；同一维度从上到下依次解锁',
                    style: TextStyle(fontSize: 11.5, color: _sub),
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: '关闭',
              onPressed: _saving ? null : () => Navigator.pop(context),
              icon: const Icon(Icons.close, size: 22, color: _sub),
            ),
          ],
        ),
      );

  Widget _fieldLabel(String label) => Text(
        label,
        style: const TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w600,
          color: _sub,
          letterSpacing: .2,
        ),
      );

  Widget _card({required Widget child}) => Container(
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: _line),
          boxShadow: const [
            BoxShadow(
              color: Color(0x0A0F172A),
              blurRadius: 6,
              offset: Offset(0, 2),
            ),
          ],
        ),
        child: child,
      );

  Widget _taskCard(Color accent) => Container(
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: _line),
          boxShadow: const [
            BoxShadow(
              color: Color(0x0A0F172A),
              blurRadius: 6,
              offset: Offset(0, 2),
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(11),
          child: Stack(
            children: [
              Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                child: Container(width: 4, color: accent),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 0, 0, 0),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 10, 10, 6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _fieldLabel('下一步'),
                      TextField(
                        controller: _step,
                        autofocus: widget.existing == null,
                        minLines: 1,
                        maxLines: 4,
                        style: const TextStyle(
                          fontSize: 15,
                          height: 1.4,
                          fontWeight: FontWeight.w600,
                          color: _ink,
                        ),
                        decoration: const InputDecoration(
                          hintText: '具体要做的事，比如：写开头',
                          hintStyle: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w500,
                            color: _faint,
                          ),
                          border: InputBorder.none,
                          isDense: true,
                          contentPadding: EdgeInsets.symmetric(vertical: 6),
                        ),
                        onChanged: (_) => setState(() => _error = null),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      );

  Widget _dimensionCard(Color accent) {
    final presetNames =
        _presets.map((row) => row['name'] as String).toList(growable: false);
    final chips = <String>[
      if (_dimension.isNotEmpty && !presetNames.contains(_dimension))
        _dimension,
      ...presetNames,
    ];
    return _card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Text(
                  '聚焦维度',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: _ink,
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  _presets.isEmpty ? '还没有预设，先加一个' : '点 × 可移除预设',
                  style: const TextStyle(fontSize: 11, color: _faint),
                ),
              ],
            ),
            const SizedBox(height: 10),
            if (chips.isEmpty)
              Container(
                width: double.infinity,
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: _soft,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: _line),
                ),
                child: const Text(
                  '先在下面添加一个维度，比如「写作」「健康」',
                  style: TextStyle(fontSize: 12, color: _faint),
                ),
              )
            else
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final name in chips)
                    _dimensionChip(name, selected: _dimension == name),
                ],
              ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _newDimension,
                    textInputAction: TextInputAction.done,
                    onSubmitted: (_) => _addPreset(),
                    style: const TextStyle(fontSize: 13, color: _ink),
                    decoration: InputDecoration(
                      hintText: '新增维度预设，如：写作',
                      hintStyle: const TextStyle(fontSize: 12.5, color: _faint),
                      isDense: true,
                      filled: true,
                      fillColor: _soft,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 11,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: const BorderSide(color: _line),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: const BorderSide(color: _line),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: BorderSide(color: accent.withOpacity(.55)),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _addingDimension ? null : _addPreset,
                  style: FilledButton.styleFrom(
                    backgroundColor: _primary,
                    foregroundColor: Colors.white,
                    minimumSize: const Size(0, 44),
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                    textStyle: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  child: Text(_addingDimension ? '添加中' : '添加'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            const Text(
              '同一维度内，越靠上的任务越先做；下面的任务要等上面的突破。',
              style: TextStyle(fontSize: 11, color: _faint, height: 1.4),
            ),
          ],
        ),
      ),
    );
  }

  Widget _dimensionChip(String name, {required bool selected}) {
    final color = _dimColor(name);
    final locked = _saving;
    return Material(
      color: selected
          ? Color.alphaBlend(color.withOpacity(.10), Colors.white)
          : _soft,
      borderRadius: BorderRadius.circular(9),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        borderRadius: BorderRadius.circular(9),
        onTap: _saving
            ? null
            : () => setState(() {
                  _dimension = name;
                  _error = null;
                }),
        child: Container(
          padding: const EdgeInsets.fromLTRB(9, 7, 6, 7),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(9),
            border: Border.all(
              color: selected ? color.withOpacity(.60) : _line,
              width: selected ? 1.3 : 1,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 3,
                height: 14,
                decoration: BoxDecoration(
                  color: color,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(width: 6),
              Text(
                name,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: selected ? color : const Color(0xFF334155),
                ),
              ),
              if (selected) ...[
                const SizedBox(width: 4),
                Icon(Icons.check, size: 14, color: color),
              ],
              if (!locked) ...[
                const SizedBox(width: 2),
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => _removePreset(name),
                  child: Padding(
                    padding: const EdgeInsets.all(3),
                    child: Icon(
                      Icons.close,
                      size: 14,
                      color: selected ? color.withOpacity(.75) : _faint,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _orderCard(Color accent) {
    final editingId = widget.existing?['id'] as int?;
    final originalDimension = widget.existing == null
        ? null
        : FocusBoardDb.dimension(widget.existing!['title']);
    final rows = widget.tasks
        .where((row) => FocusBoardDb.dimension(row['title']) == _dimension)
        .toList();
    final statuses = <int, String>{};
    final doneMap = <int, bool>{};
    int? pendingId;
    String? pendingName;
    for (final row in rows) {
      final id = row['id'] as int;
      final done = ((row['done'] as int?) ?? 0) == 1;
      doneMap[id] = done;
      if (done) {
        statuses[id] = '已突破';
      } else if (pendingId != null) {
        statuses[id] = '等待：$pendingName';
      } else {
        statuses[id] = '可推进';
      }
      if (!done) {
        pendingId = id;
        pendingName = FocusBoardDb.taskName(row);
      }
    }
    final movedHere =
        widget.existing != null && originalDimension != _dimension;
    final appendTail = widget.existing == null || movedHere;
    final tailTitle = _step.text.trim().isEmpty
        ? (widget.existing == null ? '本次新增的任务' : '本次修改的任务')
        : _step.text.trim();
    final tailStatus = pendingId == null ? '保存后可推进' : '保存后等待：$pendingName';
    final total = rows.length + (appendTail ? 1 : 0);
    return _card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () =>
                  setState(() => _orderExpanded = !_orderExpanded),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(
                  children: [
                    Container(
                      width: 3,
                      height: 14,
                      decoration: BoxDecoration(
                        color: accent,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        '「$_dimension」执行顺序',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: _ink,
                        ),
                      ),
                    ),
                    Text(
                      '$total 条',
                      style: const TextStyle(fontSize: 11, color: _faint),
                    ),
                    const SizedBox(width: 2),
                    Icon(
                      _orderExpanded
                          ? Icons.expand_less
                          : Icons.expand_more,
                      size: 18,
                      color: _faint,
                    ),
                  ],
                ),
              ),
            ),
            if (!_orderExpanded)
              const Padding(
                padding: EdgeInsets.only(top: 6),
                child: Text(
                  '点开查看同维度顺序：上面没突破，下面的会显示「等待」。',
                  style: TextStyle(fontSize: 11, color: _faint, height: 1.4),
                ),
              ),
            if (_orderExpanded) ...[
              const SizedBox(height: 6),
              if (rows.isEmpty && !appendTail)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    '这个维度还没有任务。',
                    style: TextStyle(fontSize: 12, color: _faint),
                  ),
                ),
              for (var i = 0; i < rows.length; i++) ...[
                if (i > 0)
                  const Divider(
                      height: 1, thickness: 1, color: Color(0xFFF1F5F9)),
                _orderRow(
                  index: i + 1,
                  title: rows[i]['id'] == editingId
                      ? (_step.text.trim().isEmpty
                          ? '（当前任务）'
                          : _step.text.trim())
                      : FocusBoardDb.taskName(rows[i]),
                  status: statuses[rows[i]['id']] ?? '',
                  done: doneMap[rows[i]['id']] ?? false,
                  editing: rows[i]['id'] == editingId,
                  accent: accent,
                ),
              ],
              if (appendTail) ...[
                if (rows.isNotEmpty)
                  const Divider(
                      height: 1, thickness: 1, color: Color(0xFFF1F5F9)),
                _orderRow(
                  index: rows.length + 1,
                  title: tailTitle,
                  status: tailStatus,
                  editing: true,
                  placeholder: true,
                  accent: accent,
                ),
              ],
              const SizedBox(height: 8),
              const Text(
                '顺序即前置关系：上面没突破，下面的会显示「等待」。保存后可回到聚焦页拖动调整顺序。',
                style: TextStyle(fontSize: 11, color: _faint, height: 1.4),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _orderRow({
    required int index,
    required String title,
    required String status,
    required Color accent,
    bool done = false,
    bool editing = false,
    bool placeholder = false,
  }) {
    final waiting = status.startsWith('等待') || status.startsWith('保存后等待');
    final statusColor =
        done ? _sub : (waiting ? _amber : (placeholder ? _faint : _green));
    final label =
        placeholder ? (widget.existing == null ? '新条目' : '本次条目') : '编辑中';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        children: [
          Container(
            width: 22,
            height: 22,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: accent.withOpacity(editing ? .14 : .08),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              '$index',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: accent,
              ),
            ),
          ),
          const SizedBox(width: 9),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.3,
                    fontWeight: FontWeight.w600,
                    color: done ? _faint : (placeholder ? _sub : _ink),
                    decoration: done ? TextDecoration.lineThrough : null,
                    decorationColor: _faint,
                  ),
                ),
                const SizedBox(height: 2),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (done)
                      const Icon(Icons.check_circle_outline,
                          size: 11, color: _sub)
                    else
                      Container(
                        width: 5,
                        height: 5,
                        decoration: BoxDecoration(
                          color: statusColor,
                          shape: BoxShape.circle,
                        ),
                      ),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(
                        status,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: statusColor,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (editing)
            Container(
              margin: const EdgeInsets.only(left: 8),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: accent.withOpacity(.10),
                borderRadius: BorderRadius.circular(5),
              ),
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w600,
                  color: accent,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _criteriaCard() => _card(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _fieldLabel('完成标准'),
              TextField(
                controller: _criteria,
                minLines: 1,
                maxLines: 2,
                style:
                    const TextStyle(fontSize: 13.5, color: _ink, height: 1.35),
                decoration: const InputDecoration(
                  hintText: '做到什么程度算完（可选）',
                  hintStyle: TextStyle(fontSize: 13, color: _faint),
                  border: InputBorder.none,
                  isDense: true,
                  contentPadding: EdgeInsets.symmetric(vertical: 6),
                ),
              ),
            ],
          ),
        ),
      );

  Widget _multiplierCard(Color accent) => _card(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
          child: Row(
            children: [
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '乘数效应',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: _sub,
                        letterSpacing: .2,
                      ),
                    ),
                    SizedBox(height: 2),
                    Text(
                      '突破后连乘进帝国信号',
                      style: TextStyle(fontSize: 11, color: _faint),
                    ),
                  ],
                ),
              ),
              SizedBox(
                width: 100,
                child: TextField(
                  controller: _multiplier,
                  textAlign: TextAlign.right,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: _ink,
                  ),
                  decoration: InputDecoration(
                    suffixText: ' %',
                    suffixStyle: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: accent,
                    ),
                    hintText: '0',
                    hintStyle: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: _faint,
                    ),
                    isDense: true,
                    filled: true,
                    fillColor: _soft,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 10,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(9),
                      borderSide: const BorderSide(color: _line),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(9),
                      borderSide: const BorderSide(color: _line),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(9),
                      borderSide: BorderSide(color: accent.withOpacity(.55)),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );

  Widget _errorBanner() => Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: const Color(0xFFFEF2F2),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: const Color(0xFFFECACA)),
        ),
        child: Row(
          children: [
            const Icon(Icons.error_outline, size: 16, color: Color(0xFFB91C1C)),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                _error!,
                style: const TextStyle(
                  fontSize: 12,
                  color: Color(0xFFB91C1C),
                  height: 1.4,
                ),
              ),
            ),
          ],
        ),
      );

  Widget _actionBar() => Container(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
        decoration: const BoxDecoration(
          color: Colors.white,
          border: Border(top: BorderSide(color: _line)),
        ),
        child: Row(
          children: [
            TextButton(
              onPressed: _saving ? null : () => Navigator.pop(context),
              style: TextButton.styleFrom(
                minimumSize: const Size(72, 46),
                foregroundColor: _sub,
                textStyle: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              child: const Text('取消'),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: FilledButton(
                onPressed: _saving ? null : _save,
                style: FilledButton.styleFrom(
                  backgroundColor: _primary,
                  foregroundColor: Colors.white,
                  minimumSize: const Size(0, 46),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                  textStyle: const TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                child: _saving
                    ? const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          ),
                          SizedBox(width: 8),
                          Text('保存中…'),
                        ],
                      )
                    : const Text('保存'),
              ),
            ),
          ],
        ),
      );
}
