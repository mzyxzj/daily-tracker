import 'dart:io';

import 'package:flutter/material.dart';

/// 家庭清单的单行：序号 · 标题 · 行内日期/图片 · 拖动柄，支持左滑露出删除。
///
/// 只负责展示与手势回调；数据读写、日期/图片存取仍由清单弹层处理。
class FamilyEntryTile extends StatefulWidget {
  final int index;
  final String content;

  /// `yyyy-MM-dd` 或空字符串。
  final String date;

  /// 图片绝对路径列表。
  final List<String> images;

  final VoidCallback onEdit;
  final VoidCallback onPickDate;
  final VoidCallback onAddImages;
  final Future<void> Function() onDelete;

  /// 由列表传入的拖动柄（保持 ReorderableListView 的排序能力）。
  final Widget dragHandle;

  const FamilyEntryTile({
    super.key,
    required this.index,
    required this.content,
    required this.date,
    required this.images,
    required this.onEdit,
    required this.onPickDate,
    required this.onAddImages,
    required this.onDelete,
    required this.dragHandle,
  });

  @override
  State<FamilyEntryTile> createState() => _FamilyEntryTileState();
}

class _FamilyEntryTileState extends State<FamilyEntryTile> {
  static const Color _ink = Color(0xFF111827);
  static const Color _accent = Color(0xFF4F46E5);
  static const Color _icon = Color(0xFF64748B);
  static const Color _badgeBg = Color(0xFFEEF2FF);
  static const Color _delete = Color(0xFFDC2626);
  static const double _actionWidth = 72;

  double _offset = 0;
  bool _busy = false;

  String get _shortDate {
    final d = widget.date;
    if (d.length >= 10) return '${d.substring(5, 7)}/${d.substring(8, 10)}';
    return d;
  }

  Widget _dateControl() {
    final hasDate = widget.date.isNotEmpty;
    return Semantics(
      button: true,
      label: hasDate ? '修改日期 $_shortDate' : '设日期',
      child: GestureDetector(
        key: const ValueKey('family_entry_date'),
        behavior: HitTestBehavior.opaque,
        onTap: widget.onPickDate,
        child: SizedBox(
          width: 24,
          height: 44,
          child: Center(
            child: hasDate
                ? FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      _shortDate,
                      maxLines: 1,
                      style: const TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w500,
                        color: _accent,
                        height: 1.2,
                      ),
                    ),
                  )
                : const Icon(Icons.event_outlined, size: 16, color: _icon),
          ),
        ),
      ),
    );
  }

  Widget _imageControl() {
    final imgs = widget.images;
    if (imgs.isEmpty) {
      return Semantics(
        button: true,
        label: '加图',
        child: GestureDetector(
          key: const ValueKey('family_entry_image'),
          behavior: HitTestBehavior.opaque,
          onTap: widget.onAddImages,
          child: const SizedBox(
            width: 24,
            height: 44,
            child: Center(
              child: Icon(Icons.add_photo_alternate_outlined,
                  size: 17, color: _icon),
            ),
          ),
        ),
      );
    }
    return Semantics(
      button: true,
      label: '图片 ${imgs.length} 张，点击编辑',
      child: GestureDetector(
        key: const ValueKey('family_entry_image'),
        behavior: HitTestBehavior.opaque,
        onTap: widget.onEdit,
        child: SizedBox(
          width: 24,
          height: 44,
          child: Center(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: Image.file(
                File(imgs.first),
                width: 22,
                height: 22,
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) => Container(
                    width: 22, height: 22, color: const Color(0xFFE2E8F0)),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _row() {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        SizedBox(
          width: 24,
          height: 24,
          child: Center(
            child: Container(
              width: 24,
              height: 24,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: _badgeBg,
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                '${widget.index}',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: _accent,
                  height: 1.2,
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: GestureDetector(
            key: const ValueKey('family_entry_title'),
            behavior: HitTestBehavior.opaque,
            onTap: widget.onEdit,
            onLongPress: widget.onEdit,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Align(
                  alignment: Alignment.centerLeft,
                  heightFactor: 1,
                  child: Text(
                    widget.content,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 15,
                      height: 1.4,
                      fontWeight: FontWeight.w500,
                      color: _ink,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        _dateControl(),
        _imageControl(),
        widget.dragHandle,
      ],
    );
  }

  void _close() {
    if (_offset != 0) setState(() => _offset = 0);
  }

  Future<void> _handleDelete() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.onDelete();
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _offset = 0;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final opened = _offset != 0;
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragUpdate: _busy
            ? null
            : (d) => setState(() {
                  _offset = (_offset + (d.primaryDelta ?? 0))
                      .clamp(-_actionWidth, 0.0);
                }),
        onHorizontalDragEnd: _busy
            ? null
            : (_) => setState(() {
                  _offset = _offset < -_actionWidth * 0.5 ? -_actionWidth : 0;
                }),
        onHorizontalDragCancel: _busy ? null : _close,
        child: Stack(
          children: [
            if (_offset != 0)
              Positioned.fill(
                child: ColoredBox(
                  color: _delete,
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: SizedBox(
                      width: _actionWidth,
                      height: double.infinity,
                      child: Material(
                        color: Colors.transparent,
                        child: InkWell(
                          onTap: _busy ? null : _handleDelete,
                          child: const Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(Icons.delete_outline,
                                  size: 20, color: Colors.white),
                              SizedBox(height: 1),
                              Text(
                                '删除',
                                style: TextStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w500,
                                    color: Colors.white),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            Transform.translate(
              offset: Offset(_offset, 0),
              child: ColoredBox(color: Colors.white, child: _row()),
            ),
            if (opened)
              Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                right: _actionWidth,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: _close,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
