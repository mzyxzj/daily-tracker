import 'package:daily_tracker/family_entry_row.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _longTitle = '省下放纵餐的钱，存到支付宝里，然后每周发给宝宝看余额';

FamilyEntryTile _tile({
  int index = 3,
  String content = _longTitle,
  String date = '',
  List<String> images = const [],
  VoidCallback? onEdit,
  VoidCallback? onPickDate,
  VoidCallback? onAddImages,
  Future<void> Function()? onDelete,
}) {
  return FamilyEntryTile(
    index: index,
    content: content,
    date: date,
    images: images,
    onEdit: onEdit ?? () {},
    onPickDate: onPickDate ?? () {},
    onAddImages: onAddImages ?? () {},
    onDelete: onDelete ?? () async {},
    dragHandle: const SizedBox(
      key: ValueKey('family_entry_drag'),
      width: 44,
      height: 44,
      child: Icon(Icons.drag_indicator, size: 20),
    ),
  );
}

/// 390dp 屏：弹层左边距 12、右边距 0，所以行内容宽 378dp。
Widget _wrap(Widget child) {
  return MaterialApp(
    home: Scaffold(
      backgroundColor: Colors.white,
      body: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(width: 378, child: child),
      ),
    ),
  );
}

void main() {
  testWidgets('单行高 44、双行 54；标题 15px/21px、最多两行省略', (tester) async {
    await tester.pumpWidget(_wrap(_tile(content: '买草莓或者葡萄')));
    expect(tester.getSize(find.byType(FamilyEntryTile)).height, 44);

    await tester.pumpWidget(_wrap(_tile()));
    expect(tester.getSize(find.byType(FamilyEntryTile)).height, 54);
    final text = tester.widget<Text>(find.text(_longTitle));
    expect(text.style?.fontSize, 15);
    expect(text.style?.height, 1.4);
    expect(text.maxLines, 2);
    expect(text.overflow, TextOverflow.ellipsis);
  });

  testWidgets('390 宽下标题列 256dp、行内图标 24×44、拖动柄 44×44', (tester) async {
    await tester.pumpWidget(_wrap(_tile()));
    expect(
        tester.getSize(find.byKey(const ValueKey('family_entry_title'))).width,
        256);
    expect(
        tester.getSize(find.byKey(const ValueKey('family_entry_title'))).height,
        greaterThanOrEqualTo(44));

    final date =
        tester.getSize(find.byKey(const ValueKey('family_entry_date')));
    final image =
        tester.getSize(find.byKey(const ValueKey('family_entry_image')));
    final drag =
        tester.getSize(find.byKey(const ValueKey('family_entry_drag')));
    expect(date, const Size(24, 44));
    expect(image, const Size(24, 44));
    expect(drag, const Size(44, 44));
  });

  testWidgets('7 条在列表视口（560dp）内全部可见', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 378,
              height: 560,
              child: ListView(
                physics: const NeverScrollableScrollPhysics(),
                children: [
                  for (var i = 1; i <= 7; i++)
                    Column(
                      key: ValueKey('row_$i'),
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _tile(index: i, content: '待办条目 $i'),
                        if (i != 7) const Divider(height: 1, thickness: 1),
                      ],
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    final bottom = tester.getRect(find.byKey(const ValueKey('row_7'))).bottom;
    expect(bottom, lessThanOrEqualTo(560));
    expect(find.text('待办条目 7'), findsOneWidget);
  });

  testWidgets('点标题/长按标题进编辑，点日期/图片回调各自动作', (tester) async {
    var edits = 0;
    var picks = 0;
    var adds = 0;
    await tester.pumpWidget(
      _wrap(_tile(
        onEdit: () => edits++,
        onPickDate: () => picks++,
        onAddImages: () => adds++,
      )),
    );

    await tester.tap(find.byKey(const ValueKey('family_entry_date')));
    await tester.tap(find.byKey(const ValueKey('family_entry_image')));
    await tester.tap(find.byKey(const ValueKey('family_entry_title')));
    await tester.pump();
    expect(picks, 1);
    expect(adds, 1);
    expect(edits, 1);

    await tester.longPress(find.byKey(const ValueKey('family_entry_title')));
    await tester.pumpAndSettle();
    expect(edits, 2);
  });

  testWidgets('左滑露出删除按钮，点击后触发删除', (tester) async {
    var deletes = 0;
    await tester.pumpWidget(
      _wrap(_tile(onDelete: () async => deletes++)),
    );

    // 未左滑时删除按钮被前景遮住，点不到
    expect(find.text('删除').hitTestable(), findsNothing);

    await tester.drag(
        find.byKey(const ValueKey('family_entry_title')), const Offset(-80, 0));
    await tester.pumpAndSettle();
    expect(find.text('删除').hitTestable(), findsOneWidget);

    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(deletes, 1);
  });
}
