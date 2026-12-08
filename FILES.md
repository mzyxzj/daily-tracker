# Empire-V5.8 覆盖清单（5.8.0）

整包必须**全量覆盖**：`lib/` + `pubspec.yaml` + `.github/workflows/build.yml` + `.android-inject/`。

> 5.8 做的是「一件事走到哪儿，工具跟到哪儿」。
>
> 1. 新增 `lib/active_routine.dart`（**这份必须一起放进去**）
>    - `activeRoutine` 全局状态 + 底部那条 `RoutineToolBar`；
>    - `openRoutineTool()` 是一份公用点击逻辑，工具条 / 工具库 / 执行页行为一致。
> 2. 新增 `lib/overlay_bubble.dart`
>    - 原生悬浮球的 Dart 侧：`canDraw()` / `show()` / `hide()`；
>    - 走 `daily_tracker/overlay` 通道，原生实现见 `.android-inject/OverlayBubble.kt`。
> 3. 新增 `.android-inject/OverlayBubble.kt`
>    - 46dp 圆球，可拖；点开是工具清单（最多全部列出，可滚）；
>    - 链接/App 由原生直接开，文本/图片/内部跳转把 App 拉回前台；
>    - `patch.py` 里已加进注入清单，manifest 的 `SYSTEM_ALERT_WINDOW` 早就有。
> 4. `lib/battery.dart`
>    - `kChaosTier = 3`：混乱不在 0-2 那根轴上；
>    - `batteryName(3)` = 「混乱」，`batteryRep(3)` = 8（历史曲线取最低档）；
>    - `set/current` 都放行 3，不再 clamp 成 2。
> 5. `lib/routine_page.dart`
>    - 三档旁边加红色「乱」（`_chaosChip`），点它记一笔并直接进急救；
>    - 混乱时首页不推事件，显示 `_chaosCard`（一个按钮：打开急救）；
>    - `_openTarget` / `_useTool` 跳外部后调 `OverlayBubble.show`；
>    - `kToolGo` 跳内部前写 `activeRoutine`，并标 `_jumped` 不记中途退出；
>    - `_stepBody` 的 `_idx` 加 clamp；`dispose` 补记 `aborted_at`。
> 6. `lib/empire_data.dart`
>    - `EmpireDay.routineDone`、`kRoutineGain = 10`；
>    - 每日结算 `+10 × 次数 × 乘数`；
>    - 「内政混乱 -100」与「修养生息 -10」都加上 `routineDone == 0` 的前提。
> 7. `lib/empire_page.dart`
>    - 聚合 `routine_runs WHERE completed = 1` 按天计数；
>    - 繁荣度页头部加「行动 N」。
> 8. `lib/medical_page.dart`
>    - 档位卡认 `kChaosTier`：显示「混乱中」，三档都不选中，直接给急救按钮。
> 9. `lib/main.dart`
>    - 离开 ≥30 分钟再回来，`popUntil` 回根并落在「现在」；
>    - `resumed` 时 `OverlayBubble.hide()`（球只在别人家里出现）；
>    - Stack 底部挂 `RoutineToolBar`。
> 10. `lib/routine_tools.dart`
>    - 没开悬浮窗权限时，顶部一条提示，点了跳系统设置。
>
> 数据库版本仍是 23，不需要迁移；`battery_logs.tier` 多了个合法值 3。
> 覆盖安装数据都在。

### 全量 MD5

| 文件 | 字节 | MD5 |
|---|---|---|
| `lib/active_routine.dart` | 9,240 | `790e1ad03d6c2882c17720e8441429fe` |
| `lib/app_picker.dart` | 8,012 | `2b6eab75f257009918fe16379eb9033b` |
| `lib/app_update.dart` | 19,846 | `55a2527f92f9727491b9116792616502` |
| `lib/battery.dart` | 6,097 | `d3c1162ffe422b2b2b88b7236ec17013` |
| `lib/content_feed.dart` | 14,941 | `c477ce3b9f98a85a1099be539f3337a1` |
| `lib/content_fetch.dart` | 23,847 | `d4d49bbb91d7c81f4fcd25dfa38d32e0` |
| `lib/content_intake.dart` | 24,009 | `2a32372206f7d35d0e717b34681c04e9` |
| `lib/culture_focus.dart` | 10,451 | `b2e5481b0fd4cd8f56ab68e904dbf520` |
| `lib/culture_library.dart` | 48,070 | `b43d18a30dceaf120f2b30af3fecbc85` |
| `lib/culture_page.dart` | 60,089 | `9d51070cdc015e83b3d9da766665cf7c` |
| `lib/culture_shelf.dart` | 16,719 | `e9f4558d30d509658ce6a4d1f78456e4` |
| `lib/culture_techtree.dart` | 11,834 | `35eb78ffc982fcd9d06f24b021d86d69` |
| `lib/deepseek_service.dart` | 12,063 | `8a4d9a670b3a9378ceeda3e3ba7d4210` |
| `lib/deepseek_sheet.dart` | 72,621 | `ccd3d91379d101cfbbc0ada026a813e3` |
| `lib/empire_assets.dart` | 897,977 | `61e06d9173a85e0dc101524597d8acc6` |
| `lib/empire_data.dart` | 21,015 | `f3c696ded3b8507f4cfcf3f712f80d27` |
| `lib/empire_page.dart` | 72,777 | `3d4e276226dde40f36deae7392598a57` |
| `lib/main.dart` | 149,690 | `125635f42566aa95b9bd9134ab30e9ea` |
| `lib/medical_page.dart` | 81,514 | `ed39a5531b6fb2ae64768f5dda247ae8` |
| `lib/native_clip.dart` | 7,430 | `0b36583f1fd34fff83a2e5020db0f2fa` |
| `lib/nav_intent.dart` | 2,551 | `79a5145c25dbd24607dd7e11caea5c45` |
| `lib/overlay_bubble.dart` | 1,522 | `963953dcbcbc652957d8bf4ac4688ee1` |
| `lib/pages_extra.dart` | 139,856 | `c7553fbd1268a491a1be1b7f1483537a` |
| `lib/player_target.dart` | 6,822 | `89994578d532502da9d6ceac81320087` |
| `lib/routine.dart` | 36,689 | `379f255f15bf5ac08d39381c5c95012a` |
| `lib/routine_edit.dart` | 52,590 | `f92240b59acde9386adbc9c273fac54e` |
| `lib/routine_page.dart` | 55,301 | `2757837865fd3a087fd571ff99e27731` |
| `lib/routine_tool.dart` | 10,753 | `b38464139edf45fb62fc481d0b1cba53` |
| `lib/routine_tools.dart` | 44,700 | `7c0343ae7b502d48942f95216461ef3d` |
| `pubspec.yaml` | 558 | `d137155c2551a5169f676f30bcf93ab9` |
| `.github/workflows/build.yml` | 9,510 | `8bf57bcb3475baac480584878f35875b` |
| `.android-inject/ApkProvider.kt` | 1,937 | `7c62fa727307282c4ac3b31494cd6b2b` |
| `.android-inject/ClipPromptActivity.kt` | 7,346 | `7bb2d5f83cbfafeb33ccab85619b3e22` |
| `.android-inject/ClipWatchService.kt` | 30,140 | `6d26333b7226dbbb0e3813907f79cc18` |
| `.android-inject/MainActivity.kt` | 15,278 | `831ef0985f8e4d9f45a60b38127c4d5f` |
| `.android-inject/OverlayBubble.kt` | 8,103 | `78e8a2af228bdfdf832ce51a9d3f8e00` |
| `.android-inject/dt-release.jks` | 2,704 | `4ad915351096720f929147c9554d725a` |
| `.android-inject/patch.py` | 12,665 | `f2137376319e72b6aee229026b0fbc99` |
