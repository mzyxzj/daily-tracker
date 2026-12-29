// 「滑一下就走」。
//
// 主界面左右各挂一页：右滑是家庭，左滑是工具箱。这两页都是高频编辑的，
// 进去要快，出来也要快——否则每回一趟都得抬手指够左上角那个箭头，
// 好不容易省下的两步又还回去了。
//
// 只做松手判定，不做跟手位移：推入本身 240ms 就滑到位，再叠一层手动
// 拖拽，反而把「一下就到」拖成「拖着走」。

import 'dart:async';

import 'package:flutter/gestures.dart';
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

/// 当前有多少个「自管手势」的区域正被手指按着（导图缩放/平移区域等）。
///
/// 这些区域自己接管缩放和拖动：只要手指落在里面，全局左右滑和双指上滑
/// 就让路；手指抬起后立刻恢复，不影响其它页面。
int _gestureReservations = 0;

/// 全局手势是否该让路。GlobalSwipeLayer 在指针按下/判定时读它。
bool get gestureReserved => _gestureReservations > 0;

/// 手势占用区域：子区域里按下时占位，抬起/取消/销毁时释放。
///
/// 用 Listener 而不是 GestureDetector，免得和内部导图的缩放、长按拖动抢
/// 手势竞技场；这里只负责告诉 GlobalSwipeLayer「这一下归我」。
class GestureReservation extends StatefulWidget {
  final Widget child;

  const GestureReservation({super.key, required this.child});

  @override
  State<GestureReservation> createState() => _GestureReservationState();
}

class _GestureReservationState extends State<GestureReservation> {
  final Set<int> _pointers = <int>{};
  bool _reserved = false;
  int _releaseToken = 0;

  void _onDown(PointerDownEvent e) {
    _pointers.add(e.pointer);
    if (!_reserved) {
      _reserved = true;
      _gestureReservations++;
    }
    _releaseToken++;
  }

  void _onUp(int pointer) {
    _pointers.remove(pointer);
    if (_pointers.isNotEmpty) return;
    // 指针抬起后，父级的 Listener / 拖拽结算还要在同一轮事件里读到
    // 「仍被占用」，所以等这一轮派发完再释放。
    final token = ++_releaseToken;
    scheduleMicrotask(() {
      if (!mounted) return;
      if (token != _releaseToken || _pointers.isNotEmpty) return;
      _release();
    });
  }

  void _release() {
    if (!_reserved) return;
    _reserved = false;
    _gestureReservations--;
  }

  @override
  void dispose() {
    _release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _onDown,
      onPointerUp: (e) => _onUp(e.pointer),
      onPointerCancel: (e) => _onUp(e.pointer),
      child: widget.child,
    );
  }
}

/// 侧页（家庭 / 工具箱 / 聚焦执行）此刻盖在最上面。
/// 盖着的时候全局手势不重复触发——否则在侧页里再滑一下会再盖一层。
bool sidePageOpen = false;

/// 全局手势层：任何界面右滑家庭、左滑工具箱、双指上滑聚焦执行。
///
/// 包在 MaterialApp.builder 里，盖在所有路由之上。横向走手势竞技场——
/// 子页面自己的横向拖动（帝国倾斜、图片翻页、侧页反滑）会优先，
/// 全局层只在没人接横向手势时兜底；竖向用双指上滑，和单指滚动天然
/// 不冲突（列表都是单指滚的），所以不用靠速度去猜。
class GlobalSwipeLayer extends StatefulWidget {
  final Widget child;
  const GlobalSwipeLayer({super.key, required this.child});
  @override
  State<GlobalSwipeLayer> createState() => _GlobalSwipeLayerState();
}

/// 全局横向拖动识别器：指针落在有手势占用的区域（导图等）时，直接不加入
/// 竞技场——否则横向拖动的 18px 阈值会比导图自身的识别器更早抢到手势。
class _YieldingHorizontalDragRecognizer
    extends HorizontalDragGestureRecognizer {
  _YieldingHorizontalDragRecognizer({super.debugOwner});

  @override
  void addAllowedPointer(PointerDownEvent event) {
    if (gestureReserved) return;
    super.addAllowedPointer(event);
  }
}

class _GlobalSwipeLayerState extends State<GlobalSwipeLayer> {
  double _dx = 0;

  // 双指上滑：会话式跟踪。第一根手指落下开一个会话，全部抬起时结算。
  final Map<int, Offset> _downs = {};
  int _maxFingers = 0;
  final List<double> _upDys = [];

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: _onDown,
      onPointerUp: _onUp,
      onPointerCancel: _onCancel,
      child: RawGestureDetector(
        behavior: HitTestBehavior.translucent,
        gestures: <Type, GestureRecognizerFactory>{
          _YieldingHorizontalDragRecognizer:
              GestureRecognizerFactoryWithHandlers<
                  _YieldingHorizontalDragRecognizer>(
            () => _YieldingHorizontalDragRecognizer(debugOwner: this),
            (instance) {
              instance.onStart = (_) {
                _dx = 0;
              };
              instance.onUpdate = (d) {
                if (gestureReserved) {
                  _dx = 0;
                  return;
                }
                _dx += d.delta.dx;
              };
              instance.onEnd = (d) {
                final v = d.primaryVelocity ?? 0;
                final side = gestureReserved ? 0 : swipeSideOf(_dx, v);
                _dx = 0;
                if (side == 0) return;
                _fire(side > 0 ? 'family' : 'toolbox');
              };
            },
          ),
        },
        child: widget.child,
      ),
    );
  }

  void _onDown(PointerDownEvent e) {
    if (sidePageOpen || gestureReserved) return;
    if (_downs.isEmpty) {
      // 新手势会话。
      _upDys.clear();
      _maxFingers = 0;
    }
    _downs[e.pointer] = e.position;
    if (_downs.length > _maxFingers) _maxFingers = _downs.length;
  }

  void _onUp(PointerUpEvent e) {
    final down = _downs.remove(e.pointer);
    if (down == null) return;
    _upDys.add(e.position.dy - down.dy); // 向上为负
    if (_downs.isEmpty) _judge();
  }

  void _onCancel(PointerCancelEvent e) {
    _downs.remove(e.pointer);
  }

  void _judge() {
    if (sidePageOpen || gestureReserved) return;
    if (_maxFingers < 2) return; // 不是双指
    var up = 0;
    for (final dy in _upDys) {
      if (dy < -40) up++;
    }
    if (up < 2) return; // 至少两根都往上
    _fire('focus');
  }

  void _fire(String which) {
    if (sidePageOpen || gestureReserved) return;
    final op = openSidePage;
    if (op != null) op(which);
  }
}
