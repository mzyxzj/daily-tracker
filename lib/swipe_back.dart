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

/// 全局手势的回调：'family' = 家庭，'toolbox' = 工具箱，'focus' = 聚焦执行。
/// MainShell 启动时把自己挂上来，全局手势层识别到滑动就调它。
typedef SidePageOpener = Future<void> Function(String which);

/// 全局手势层的出口。只有 MainShell 注册；没注册时滑动什么都不做。
SidePageOpener? openSidePage;

/// 侧页（家庭 / 工具箱 / 聚焦执行）此刻盖在最上面。
/// 盖着的时候全局手势不重复触发——否则在侧页里再滑一下会再盖一层。
bool sidePageOpen = false;

/// 全局手势层：任何界面右滑家庭、左滑工具箱、快速上甩聚焦执行。
///
/// 包在 MaterialApp.builder 里，盖在所有路由之上。横向走手势竞技场——
/// 子页面自己的横向拖动（帝国倾斜、图片翻页、侧页反滑）会优先，
/// 全局层只在没人接横向手势时兜底；竖向走 Listener 不抢滚动，只测
/// 「快速上甩」这一下，慢慢拖、滚动都不理。
class GlobalSwipeLayer extends StatefulWidget {
  final Widget child;
  const GlobalSwipeLayer({super.key, required this.child});
  @override
  State<GlobalSwipeLayer> createState() => _GlobalSwipeLayerState();
}

class _GlobalSwipeLayerState extends State<GlobalSwipeLayer> {
  double _dx = 0;

  // 竖向 fling：只跟第一根手指。
  int _pointer = -1;
  Offset _down = Offset.zero;
  DateTime _downAt = DateTime.now();

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: _onDown,
      onPointerUp: _onUp,
      onPointerCancel: _onCancel,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onHorizontalDragStart: (_) => _dx = 0,
        onHorizontalDragUpdate: (d) => _dx += d.delta.dx,
        onHorizontalDragEnd: (d) {
          final v = d.primaryVelocity ?? 0;
          final side = swipeSideOf(_dx, v);
          _dx = 0;
          if (side == 0) return;
          _fire(side > 0 ? 'family' : 'toolbox');
        },
        child: widget.child,
      ),
    );
  }

  void _onDown(PointerDownEvent e) {
    if (_pointer != -1) return; // 已有手指在跟踪，忽略第二根
    if (sidePageOpen) return;
    _pointer = e.pointer;
    _down = e.position;
    _downAt = DateTime.now();
  }

  void _onUp(PointerUpEvent e) {
    if (e.pointer != _pointer) return;
    _pointer = -1;
    if (sidePageOpen) return;
    final dtMs = DateTime.now().difference(_downAt).inMilliseconds;
    if (dtMs <= 0 || dtMs > 360) return; // 太久 = 慢慢拖，不是甩
    final dy = e.position.dy - _down.dy; // 向上为负
    final dx = e.position.dx - _down.dx;
    if (dy > -24) return; // 没往上划
    if (dx.abs() > dy.abs()) return; // 横向主导，交给左右滑
    final vy = dy / dtMs * 1000; // px/s，向上为负
    if (vy > -900) return; // 不够快
    _fire('focus');
  }

  void _onCancel(PointerCancelEvent e) {
    if (e.pointer == _pointer) _pointer = -1;
  }

  void _fire(String which) {
    if (sidePageOpen) return;
    final op = openSidePage;
    if (op != null) op(which);
  }
}
