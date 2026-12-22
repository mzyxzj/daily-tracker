// 一条事件长什么样——文化事件、治疗事件、全部事件共用这一张。
//
// 之前是两个模块各写一套：文化是深色卡片 + 开关，治疗是白卡 + 一张大推荐卡，
// 同一条事件在两处看着像两个人做的。现在合成一个：40 的图标块、名称、
// 类型标签、一行元信息，右边留给这一页自己要放的东西（开关 / 开始）。
//
// 配色不写死：调用方给一组浅底色，文化走暖粉，医疗走薄荷。
// 这一版开始，这两页都是亮色——治不治愈先不说，至少不像药盒背面。

import 'package:flutter/material.dart';

import 'routine.dart';

class EventTile extends StatelessWidget {
  final RoutineDef routine;

  /// 副行片段，调用方按自己的语境拼（时段、频率、工具数、本周完成…）。
  final List<String> lines;

  final Color accent;
  final Color ink;
  final Color sub;
  final Color card;
  final Color line;

  /// 右边那个控件：文化是 Switch，治疗是「开始」。
  final Widget? trailing;

  /// 名称后面的一枚小标（「推荐」「停用」）。
  final String? badge;

  /// 停用的事件整行压暗，但仍然点得进去改。
  final bool dim;

  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  const EventTile({
    super.key,
    required this.routine,
    required this.lines,
    required this.accent,
    required this.ink,
    required this.sub,
    required this.card,
    required this.line,
    this.trailing,
    this.badge,
    this.dim = false,
    this.onTap,
    this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    final icon = routine.icon.trim().isEmpty ? '·' : routine.icon.trim();
    return Material(
      color: dim ? card.withOpacity(0.55) : card,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        onLongPress: onLongPress,
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: line),
          ),
          padding: const EdgeInsets.fromLTRB(13, 11, 9, 11),
          child: Row(children: [
            Container(
              width: 40,
              height: 40,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: accent.withOpacity(0.13),
                borderRadius: BorderRadius.circular(11),
              ),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Padding(
                  padding: const EdgeInsets.all(5),
                  child: Text(icon, style: const TextStyle(fontSize: 19)),
                ),
              ),
            ),
            const SizedBox(width: 11),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    Flexible(
                      child: Text(routine.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w600,
                              color: dim ? sub : ink)),
                    ),
                    const SizedBox(width: 6),
                    Text(routine.kindLabel,
                        style: TextStyle(fontSize: 9.5, color: accent)),
                    if (badge != null) ...[
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 5, vertical: 1),
                        decoration: BoxDecoration(
                          color: accent.withOpacity(0.13),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(badge!,
                            style: TextStyle(
                                fontSize: 9,
                                fontWeight: FontWeight.w600,
                                color: accent)),
                      ),
                    ],
                  ]),
                  const SizedBox(height: 3),
                  Text(lines.join(' · '),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 10.5, height: 1.5, color: sub)),
                ],
              ),
            ),
            if (trailing != null) ...[
              const SizedBox(width: 4),
              trailing!,
            ],
          ]),
        ),
      ),
    );
  }
}
