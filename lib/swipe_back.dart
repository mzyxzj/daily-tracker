// 「滑一下就走」。
//
// 主界面左右各挂一页：右滑是家庭，左滑是工具箱。这两页都是高频编辑的，
// 进去要快，出来也要快——否则每回一趟都得抬手指够左上角那个箭头，
// 好不容易省下的两步又还回去了。
//
// 只做松手判定，不做跟手位移：推入本身 240ms 就滑到位，再叠一层手动
// 拖拽，反而把「一下就到」拖成「拖着走」。

import 'package:flutter/material.dart';

/// 松手时该往哪边开：1 = 家庭（向右滑），-1 = 工具箱（向左滑），0 = 不动。
///
/// 位移够，或者轻扫一下够快，都算数。速度阈值比位移严一点：
/// 竖着滚的时候手会带一点横向分量，别让它把整页推走。
int swipeSideOf(double dx, double v,
    {double distance = 56, double speed = 620}) {
  if (dx > distance || v > speed) return 1;
  if (dx < -distance || v < -speed) return -1;
  return 0;
}

class SwipeBack extends StatefulWidget {
  final Widget child;

  /// 手指往哪边滑算退出：1 = 向右，-1 = 向左。
  ///
  /// 和进来时的动作相反——右滑把家庭推出来，往回就是左滑。
  final int dir;

  /// 累计位移过这个数就走。手机上 40 出头大概是拇指一个自然的小动作。
  final double distance;

  /// 或者松手速度过这个数（px/s）。轻扫一下也算数。
  final double speed;

  const SwipeBack({
    super.key,
    required this.child,
    required this.dir,
    this.distance = 40,
    this.speed = 460,
  });

  @override
  State<SwipeBack> createState() => _SwipeBackState();
}

class _SwipeBackState extends State<SwipeBack> {
  double _dx = 0;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      // 页面里大片的空白也得能滑，所以不把命中判定交给子树。
      behavior: HitTestBehavior.translucent,
      onHorizontalDragStart: (_) => _dx = 0,
      onHorizontalDragUpdate: (d) => _dx += d.delta.dx,
      onHorizontalDragEnd: (d) {
        final v = d.primaryVelocity ?? 0;
        final dx = _dx * widget.dir;
        final sp = v * widget.dir;
        _dx = 0;
        if (dx > widget.distance || sp > widget.speed) {
          Navigator.of(context).maybePop();
        }
      },
      child: widget.child,
    );
  }
}
