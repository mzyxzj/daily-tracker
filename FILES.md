# Empire-V6.2 覆盖清单（6.2.0）

整包必须**全量覆盖**：`lib/` + `pubspec.yaml` + `.github/workflows/build.yml` + `.android-inject/`。

> 6.2 做的是「少一步」：事件可多时段、治疗页重排、首页去按钮、右滑整页、
> 家庭页一行即时记录、桌面长按快捷方式。
>
> 1. 新增 `lib/quick_entry.dart`（**必须一起放**）
>    - 桌面长按「记一件家事」的通道 `daily_tracker/quick`；
>    - 冷启动 `getInitial`，运行中 `onOpen` 回调。
> 2. `lib/routine.dart`
>    - `RoutineDef.windows`；`spans` 兼容老数据（空＝原来那一段）；
>    - `inWindow` / `minutesLeft` 改成遍历所有段，跨零点照旧；
>    - `windowLabel` 多段用「 / 」连；
>    - `routines.windows_json`（只有一段时不写）。
> 3. `lib/routine_edit.dart`
>    - 时段区改成一行一段：能加、能删、点哪段套模板就套哪段。
> 4. `lib/medical_page.dart`
>    - 治疗 tab 重排：状态行 + 主卡 + 「其它 N 个」+「新建治疗事件」；
>    - 细行点击换主卡、长按出菜单。
> 5. `lib/routine_page.dart`
>    - 卡片去掉两个按钮：点＝开始、左滑＝不是这个、长按＝工具库；
>    - 工具库用 `fullscreenDialog` 打开。
> 6. `lib/modules_drawer.dart`
>    - 抽出 `_content`，新增整页版 `ModulesPage`（选完 pop 回 tab）。
> 7. `lib/main.dart`
>    - 去掉右边缘把手与 `endDrawer`；`GestureDetector` 右滑 → `_openModules()`；
>    - DB 26；`_wireQuick()` 接桌面快捷方式。
> 8. `lib/pages_extra.dart`
>    - 家庭页顶部一行即时记录，回车即存草稿，提示条「补步骤」进编辑。
> 9. `.android-inject/MainActivity.kt` / `patch.py`
>    - `dailytracker://quick/family` 走独立通道，不再当分享链接；
>    - 写 `res/xml/shortcuts.xml`，MainActivity 挂 `android.app.shortcuts`。
>
> 覆盖安装数据都在；DB 25→26 只加一列。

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
| `lib/culture_page.dart` | 60,440 | `d7d91164ded0a546369e498330adf761` |
| `lib/culture_shelf.dart` | 16,719 | `e9f4558d30d509658ce6a4d1f78456e4` |
| `lib/culture_techtree.dart` | 11,834 | `35eb78ffc982fcd9d06f24b021d86d69` |
| `lib/deepseek_service.dart` | 12,063 | `8a4d9a670b3a9378ceeda3e3ba7d4210` |
| `lib/deepseek_sheet.dart` | 72,621 | `ccd3d91379d101cfbbc0ada026a813e3` |
| `lib/empire_assets.dart` | 897,977 | `61e06d9173a85e0dc101524597d8acc6` |
| `lib/empire_data.dart` | 21,015 | `f3c696ded3b8507f4cfcf3f712f80d27` |
| `lib/empire_page.dart` | 72,777 | `3d4e276226dde40f36deae7392598a57` |
| `lib/event_domain.dart` | 1,875 | `0fc033bd8a648e2d4853e830f28b992b` |
| `lib/main.dart` | 155,884 | `1f8a8ff2b9ba251a3ef1b37ace88239d` |
| `lib/medical_page.dart` | 91,038 | `bfa6783490d5a0fb0d5c7a305c0a3960` |
| `lib/module_peek.dart` | 2,824 | `94f841a24d32a303ce58fd963fe1fba4` |
| `lib/module_pick.dart` | 13,940 | `0445ae2e6361798958020f62c590c65b` |
| `lib/modules_drawer.dart` | 9,871 | `ac1a130f5d7d7536d7b930a19853beed` |
| `lib/native_clip.dart` | 7,430 | `0b36583f1fd34fff83a2e5020db0f2fa` |
| `lib/nav_intent.dart` | 2,551 | `79a5145c25dbd24607dd7e11caea5c45` |
| `lib/overlay_bubble.dart` | 1,522 | `963953dcbcbc652957d8bf4ac4688ee1` |
| `lib/pages_extra.dart` | 143,465 | `85387dce6512c5445db068e29278ba77` |
| `lib/player_target.dart` | 6,822 | `89994578d532502da9d6ceac81320087` |
| `lib/quick_entry.dart` | 1,003 | `3fca5b18a6c0826130181fed8f044cdb` |
| `lib/routine.dart` | 49,633 | `7958f5c9c1de745ec65e5d432f5feced` |
| `lib/routine_edit.dart` | 63,863 | `4524c7e309ab7f4551b615773463be14` |
| `lib/routine_page.dart` | 62,098 | `2462b1e68dbd8e572cf98555cd5b9517` |
| `lib/routine_tool.dart` | 11,902 | `c6f72d014cdbeab79b9d5acaa810fc0c` |
| `lib/routine_tools.dart` | 49,659 | `9c61fb8cc4e0f4bee99d15c18f14c972` |
| `pubspec.yaml` | 558 | `e65fc71fc31480e51f5becdba469c2f2` |
| `.github/workflows/build.yml` | 9,510 | `8bf57bcb3475baac480584878f35875b` |
| `.android-inject/ApkProvider.kt` | 1,937 | `7c62fa727307282c4ac3b31494cd6b2b` |
| `.android-inject/ClipPromptActivity.kt` | 7,346 | `7bb2d5f83cbfafeb33ccab85619b3e22` |
| `.android-inject/ClipWatchService.kt` | 30,140 | `6d26333b7226dbbb0e3813907f79cc18` |
| `.android-inject/MainActivity.kt` | 16,627 | `f1b39a3753692b6da002694d57d03b06` |
| `.android-inject/OverlayBubble.kt` | 8,103 | `78e8a2af228bdfdf832ce51a9d3f8e00` |
| `.android-inject/dt-release.jks` | 2,704 | `4ad915351096720f929147c9554d725a` |
| `.android-inject/patch.py` | 14,005 | `40c9eae17f55413883792608656255b0` |
