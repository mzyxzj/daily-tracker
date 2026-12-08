# Empire-V5.9 覆盖清单（5.9.0）

整包必须**全量覆盖**：`lib/` + `pubspec.yaml` + `.github/workflows/build.yml` + `.android-inject/`。

> 5.9 做的是「把入口收成一个」：主页面只回答「现在干什么」，八个模块进抽屉。
>
> 1. 新增 `lib/modules_drawer.dart`（**这份必须一起放进去**，缺了会白屏）
>    - 八个模块的列表 + 底部电量胶囊；左右两边挂同一份；
>    - 点条目切 tab 并关抽屉，当前项打勾。
> 2. `lib/main.dart`
>    - 去掉 `bottomNavigationBar`；加 `drawer` / `endDrawer`、`_scaffoldKey`、`_go(tab)`；
>    - 右边缘一条 5×46 的把手（「现在」页不显示，那页右上角有 ≡）；
>    - 工具条在「现在」页不出现（会压住「开始」按钮）；
>    - DB 23 → 24，`onUpgrade` 加 `compareTo(24)` 分支调 `ToolDb.ensureTables`。
> 3. `lib/medical_page.dart`
>    - 删 `_tierCard` / `_tierButton` / `_setTier` / `_agoText`，`kMedicalTiers` 也删；
>    - `_tier` / `_battery` 仍从 `battery_logs` 读（治疗筛时长、急救判 15%）；
>    - `_treatBody` 把「提示 + 卡片」整组居中，替代原来的「提示贴顶 + 卡片居中」。
> 4. `lib/routine_tool.dart`
>    - `min_tier` 列（CREATE 里带上，老库 `ALTER TABLE` 兜底）；
>    - `RoutineTool.minTier`、`usableAt(tier)`、`needLabel()`；
>    - `ToolDb.add/update` 收 `minTier`。
> 5. `lib/routine_page.dart`
>    - `RoutineHomePage.onOpenMenu`（右上角 ≡）；工具区按电量过滤 + 「还有 N 个」；
>    - `RoutineRunPage.tier`（传 -1 就当场读），`_start` 传首页当前档；
>    - `ActiveRoutine` 带上 tier。
> 6. `lib/routine_tools.dart`
>    - 跳转录入多一步「什么电量下值得去」（累也行 / 一般以上 / 得清醒）；
>    - 长按菜单加「什么时候用：…」；列表副标题带门槛。
> 7. `lib/active_routine.dart`
>    - `ActiveRoutine.tier`；工具条按档过滤，末尾 `+N`。
> 8. `lib/culture_page.dart`
>    - `CulturePage.onOpenMenu`，透传给 `RoutineHomePage`。
>
> 覆盖安装数据都在，DB 自动升到 24。老工具一律按「累也行」，不用手动改。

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
| `lib/main.dart` | 152,667 | `625ce6391d8ec45bccbca740232f1b80` |
| `lib/medical_page.dart` | 77,573 | `46242bd0317321cff18f6fbecdf26207` |
| `lib/modules_drawer.dart` | 8,284 | `42220f66aa62c0ffbac4fb5f6b28c9d5` |
| `lib/native_clip.dart` | 7,430 | `0b36583f1fd34fff83a2e5020db0f2fa` |
| `lib/nav_intent.dart` | 2,551 | `79a5145c25dbd24607dd7e11caea5c45` |
| `lib/overlay_bubble.dart` | 1,522 | `963953dcbcbc652957d8bf4ac4688ee1` |
| `lib/pages_extra.dart` | 139,856 | `c7553fbd1268a491a1be1b7f1483537a` |
| `lib/player_target.dart` | 6,822 | `89994578d532502da9d6ceac81320087` |
| `lib/routine.dart` | 36,689 | `379f255f15bf5ac08d39381c5c95012a` |
| `lib/routine_edit.dart` | 52,590 | `f92240b59acde9386adbc9c273fac54e` |
| `lib/routine_page.dart` | 57,120 | `d43ad8129904c9e64e16885c936b749e` |
| `lib/routine_tool.dart` | 11,902 | `c6f72d014cdbeab79b9d5acaa810fc0c` |
| `lib/routine_tools.dart` | 48,597 | `1a353d6325006efb5cf0bdc8e2153bbd` |
| `pubspec.yaml` | 558 | `154c5c8456b650fc85b120a8c0ad2713` |
| `.github/workflows/build.yml` | 9,510 | `8bf57bcb3475baac480584878f35875b` |
| `.android-inject/ApkProvider.kt` | 1,937 | `7c62fa727307282c4ac3b31494cd6b2b` |
| `.android-inject/ClipPromptActivity.kt` | 7,346 | `7bb2d5f83cbfafeb33ccab85619b3e22` |
| `.android-inject/ClipWatchService.kt` | 30,140 | `6d26333b7226dbbb0e3813907f79cc18` |
| `.android-inject/MainActivity.kt` | 15,278 | `831ef0985f8e4d9f45a60b38127c4d5f` |
| `.android-inject/OverlayBubble.kt` | 8,103 | `78e8a2af228bdfdf832ce51a9d3f8e00` |
| `.android-inject/dt-release.jks` | 2,704 | `4ad915351096720f929147c9554d725a` |
| `.android-inject/patch.py` | 12,665 | `f2137376319e72b6aee229026b0fbc99` |
