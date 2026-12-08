# Empire-V6.0 覆盖清单（6.0.0）

整包必须**全量覆盖**：`lib/` + `pubspec.yaml` + `.github/workflows/build.yml` + `.android-inject/`。

> 6.0 做的是「步骤长到别的模块里」：一步不只一句话，还能指定去哪个模块的哪一块。
>
> 1. 新增 `lib/module_pick.dart`（**必须一起放**，缺了编辑页编译不过）
>    - 七个模块的挑选表；今日四块 / 医疗三件 / 文化两块 / 查找关键词；
>    - 家庭读 `modules.is_member = 1`；两级底部弹窗，选完返回 `ModuleTarget`；
>    - `describeGo()` 把 `today:focus` 说成「今日 · 焦点」；
>    - 文件末尾是 `openModulePeek` 钩子（由 MainShell 挂实现）。
> 2. 新增 `lib/module_peek.dart`
>    - 「去某一块」那一层壳：顶部写着「第 2 步 · 事件名 / 家庭 · 老婆」；
>    - 退回按钮只 pop 这一层，执行页还在栈里。
> 3. `lib/routine.dart`
>    - `RoutineStep` 加 `go` / `goLabel`，`toJson` / `fromJson` 带上；
>    - `hasGo`；老 JSON 没有这两个键时读成空字符串。
> 4. `lib/routine_edit.dart`
>    - `_addStep` 先问「自己写一句 / 去某个模块做」；
>    - `_stepDialog` 多一颗去处 chip（换 / 去掉）；只选去处不写字也能「定了」；
>    - 步骤副标题显示「去 今日 · 焦点」（和时长、用素材库并列）。
> 5. `lib/routine_page.dart`
>    - 执行页步骤下加「去 · 今日 · 焦点」卡；点击走 `openModulePeek`；
>    - 没有宿主时退回旧路（设 `activeRoutine` → pop → `requestNav`）。
> 6. `lib/main.dart`
>    - `openModulePeek = _openPeek`；`_peekPage()` 按 tab 造对应页面；
>    - `_peekTick` 与 `_navTick` 分开，关子页不推进主页面的深链；
>    - 新增 import：`module_pick` / `module_peek` / `culture_shelf` / `routine_edit`。
> 7. `lib/routine_tools.dart`
>    - 添加菜单里的「跳到 App 里」改成说明（`_explainGoMoved`）；
>    - `_addGo` 保留（旧数据仍可维护），标了 `unused_element`。
>
> 覆盖安装数据都在，DB 仍是 24：步骤存在 `routine_versions.steps_json` 里，
> 加字段不动表结构。

### 全量 MD5

| 文件 | 字节 | MD5 |
|---|---|---|
| `lib/active_routine.dart` | 10,161 | `567bf8f9e3640a566c4fbd6563cc10b1` |
| `lib/app_picker.dart` | 8,012 | `2b6eab75f257009918fe16379eb9033b` |
| `lib/app_update.dart` | 19,846 | `55a2527f92f9727491b9116792616502` |
| `lib/battery.dart` | 6,097 | `d3c1162ffe422b2b2b88b7236ec17013` |
| `lib/content_feed.dart` | 14,941 | `c477ce3b9f98a85a1099be539f3337a1` |
| `lib/content_fetch.dart` | 23,847 | `d4d49bbb91d7c81f4fcd25dfa38d32e0` |
| `lib/content_intake.dart` | 24,009 | `2a32372206f7d35d0e717b34681c04e9` |
| `lib/culture_focus.dart` | 10,451 | `b2e5481b0fd4cd8f56ab68e904dbf520` |
| `lib/culture_library.dart` | 48,070 | `b43d18a30dceaf120f2b30af3fecbc85` |
| `lib/culture_page.dart` | 60,292 | `0451d07c2e85a135e7021c739f45de3f` |
| `lib/culture_shelf.dart` | 16,719 | `e9f4558d30d509658ce6a4d1f78456e4` |
| `lib/culture_techtree.dart` | 11,834 | `35eb78ffc982fcd9d06f24b021d86d69` |
| `lib/deepseek_service.dart` | 12,063 | `8a4d9a670b3a9378ceeda3e3ba7d4210` |
| `lib/deepseek_sheet.dart` | 72,621 | `ccd3d91379d101cfbbc0ada026a813e3` |
| `lib/empire_assets.dart` | 897,977 | `61e06d9173a85e0dc101524597d8acc6` |
| `lib/empire_data.dart` | 21,015 | `f3c696ded3b8507f4cfcf3f712f80d27` |
| `lib/empire_page.dart` | 72,777 | `3d4e276226dde40f36deae7392598a57` |
| `lib/main.dart` | 154,781 | `9fa8ea911cfb4d9666b00485426292e4` |
| `lib/medical_page.dart` | 77,573 | `46242bd0317321cff18f6fbecdf26207` |
| `lib/module_peek.dart` | 2,853 | `3bb0e469697b563a7582634b493ceb9d` |
| `lib/module_pick.dart` | 13,909 | `6efa5b9ad9ea65df861991e7cd72af36` |
| `lib/modules_drawer.dart` | 8,284 | `42220f66aa62c0ffbac4fb5f6b28c9d5` |
| `lib/native_clip.dart` | 7,430 | `0b36583f1fd34fff83a2e5020db0f2fa` |
| `lib/nav_intent.dart` | 2,551 | `79a5145c25dbd24607dd7e11caea5c45` |
| `lib/overlay_bubble.dart` | 1,522 | `963953dcbcbc652957d8bf4ac4688ee1` |
| `lib/pages_extra.dart` | 139,856 | `c7553fbd1268a491a1be1b7f1483537a` |
| `lib/player_target.dart` | 6,822 | `89994578d532502da9d6ceac81320087` |
| `lib/routine.dart` | 37,421 | `809db1a432df107cdb5d6a31a7aad691` |
| `lib/routine_edit.dart` | 58,528 | `8a0e843940c56372c578701746ea5855` |
| `lib/routine_page.dart` | 60,369 | `8fb995a20d87440cd625345098f0eb40` |
| `lib/routine_tool.dart` | 11,902 | `c6f72d014cdbeab79b9d5acaa810fc0c` |
| `lib/routine_tools.dart` | 49,659 | `9c61fb8cc4e0f4bee99d15c18f14c972` |
| `pubspec.yaml` | 558 | `359db56ca97494bf0c687fa305f52fed` |
| `.github/workflows/build.yml` | 9,510 | `8bf57bcb3475baac480584878f35875b` |
| `.android-inject/ApkProvider.kt` | 1,937 | `7c62fa727307282c4ac3b31494cd6b2b` |
| `.android-inject/ClipPromptActivity.kt` | 7,346 | `7bb2d5f83cbfafeb33ccab85619b3e22` |
| `.android-inject/ClipWatchService.kt` | 30,140 | `6d26333b7226dbbb0e3813907f79cc18` |
| `.android-inject/MainActivity.kt` | 15,278 | `831ef0985f8e4d9f45a60b38127c4d5f` |
| `.android-inject/OverlayBubble.kt` | 8,103 | `78e8a2af228bdfdf832ce51a9d3f8e00` |
| `.android-inject/dt-release.jks` | 2,704 | `4ad915351096720f929147c9554d725a` |
| `.android-inject/patch.py` | 12,665 | `f2137376319e72b6aee229026b0fbc99` |
