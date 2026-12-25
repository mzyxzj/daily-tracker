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
  late final TextEditingController _dimension;
  late final TextEditingController _step;
  late final TextEditingController _criteria;
  late final TextEditingController _multiplier;
  int _prerequisite = 0;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final row = widget.existing;
    _dimension = TextEditingController(
      text: row == null ? '' : FocusBoardDb.dimension(row['title']),
    );
    _step = TextEditingController(
      text: row == null ? '' : FocusBoardDb.taskName(row),
    );
    _criteria = TextEditingController(
      text: (row?['done_criteria'] as String?) ?? '',
    );
    _multiplier = TextEditingController(text: '${row?['multiplier'] ?? 1.05}');
    _prerequisite = (row?['prerequisite_id'] as int?) ?? 0;
  }

  @override
  void dispose() {
    _dimension.dispose();
    _step.dispose();
    _criteria.dispose();
    _multiplier.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    final step = _step.text.trim();
    if (step.isEmpty) {
      setState(() => _error = '请填写下一步要做什么');
      return;
    }
    final multiplier = double.tryParse(_multiplier.text.trim()) ?? 1.0;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final merged = await FocusBoardDb.save(
        widget.db,
        date: widget.date,
        title: FocusBoardDb.dimension(_dimension.text),
        step: step,
        criteria: _criteria.text.trim(),
        multiplier: multiplier.isFinite && multiplier > 0 ? multiplier : 1.0,
        prerequisite: _prerequisite == 0 ? null : _prerequisite,
        id: widget.existing?['id'] as int?,
      );
      if (mounted) Navigator.pop(context, merged);
    } on FocusEditException catch (error) {
      if (mounted)
        setState(() {
          _saving = false;
          _error = error.message;
        });
    } catch (_) {
      if (mounted)
        setState(() {
          _saving = false;
          _error = '保存失败，请重试';
        });
    }
  }

  @override
  Widget build(BuildContext context) {
    final choices = <int, String>{
      0: '无前置任务',
      for (final row in widget.tasks)
        if (row['id'] != widget.existing?['id'])
          row['id'] as int:
              '${FocusBoardDb.dimension(row['title'])} · ${FocusBoardDb.taskName(row)}',
    };
    final previous = widget.existing?['prerequisite_id'] as int?;
    if (previous != null && !choices.containsKey(previous)) {
      final existing = widget.existing!;
      choices[previous] = existing['predecessor_dimension'] == null
          ? '已删除的任务'
          : '历史任务 · ${FocusBoardDb.taskName({'title': existing['predecessor_dimension'], 'next_step': existing['predecessor_step']})}';
    }
    return AlertDialog(
      title: Text(widget.existing == null ? '新增战略聚焦' : '编辑战略聚焦'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _step,
                minLines: 1,
                maxLines: 3,
                autofocus: widget.existing == null,
                decoration: const InputDecoration(
                  labelText: '下一步',
                  hintText: '具体要做的事',
                ),
              ),
              const SizedBox(height: 14),
              DropdownMenu<String>(
                controller: _dimension,
                expandedInsets: EdgeInsets.zero,
                menuHeight: 240,
                enableFilter: true,
                requestFocusOnTap: true,
                label: const Text('聚焦维度'),
                hintText: '选择已有维度或输入新维度',
                dropdownMenuEntries: [
                  for (final row in widget.dimensions)
                    DropdownMenuEntry(
                      value: row['name'] as String,
                      label: row['name'] as String,
                    ),
                ],
              ),
              const SizedBox(height: 14),
              DropdownButtonFormField<int>(
                initialValue: _prerequisite,
                decoration: const InputDecoration(labelText: '前置任务'),
                isExpanded: true,
                menuMaxHeight: 280,
                items: [
                  for (final entry in choices.entries)
                    DropdownMenuItem(
                      value: entry.key,
                      child: Text(
                        entry.value,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: _saving
                    ? null
                    : (id) => setState(() => _prerequisite = id ?? 0),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _criteria,
                decoration: const InputDecoration(labelText: '完成标准'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _multiplier,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: const InputDecoration(
                  labelText: '乘数效应',
                  hintText: '如 1.05，突破后连乘进帝国',
                ),
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    _error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: Text(_saving ? '保存中…' : '保存'),
        ),
      ],
    );
  }
}
