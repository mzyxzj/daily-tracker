# Empire-V5.3 覆盖清单（5.3.0）

整包必须**全量覆盖**：`lib/` + `pubspec.yaml` + `.github/workflows/build.yml` + `.android-inject/`。
`lib/culture_feed.dart` 在 5.1 已删除，若你的工程里还有，先删掉。

> 5.3 只改一处：把「检查更新」补回来（5.1 删视频流时把它一起删了）。
> 首页右上角「有新版才亮」的图标 + 素材库 ⋮ 菜单里的常驻项。
> 其余文件与 5.2 相同，仍然要全量覆盖（清单里是本版实测的 MD5）。
>
> 5.2 的两件事（选 App、时间模板可编辑）尚未装过的，这一版一并带上。
>
> 1. **新文件 `lib/app_picker.dart`**：选 App 页。列出手机里能点开的应用，
>    搜索框输名字即可，点一条返回「名字 + 包名」。右上角保留手填包名兜底。
> 2. **新文件里没有新表**：模板存 `ui_states` 的 `routine_time_presets`，
>    没存过给内置五档（含「上班 08:30–17:30」），全删了不会再塞回默认。
> 3. `lib/routine.dart`：新增 `TimePreset` / `hhmm` / `kDefaultTimePresets` /
>    `suggestPresetName`；`RoutineDb.loadPresets` / `savePresets`；
>    `RoutineDef` 加 `openAppName`（数据库多一列 `open_app_name`）。
> 4. `lib/routine_edit.dart`：「App 包名（可选）」输入框换成选择器行；
>    时间预设从写死四档改成可编辑的五档 + 「＋ 存这一档」，长按能改名 /
>    覆盖 / 删除。只改时间不升版本，改步骤才升。
> 5. `lib/routine_page.dart`：执行时包名打不开，会去已装列表按名字再认一次
>    （救回以前手填成中文名的老数据）。
> 6. `lib/app_update.dart`：新增 `InstalledApp` 与 `AppNative.listApps()`。
> 7. `lib/main.dart`：数据库 18 → **19**，补 `routines.open_app_name`。
> 8. `lib/culture_library.dart`：`CultureLibraryPage` 加可选 `now`，
>    快照测试注入固定时间，不再隔天报假失败。
> 9. `.android-inject/MainActivity.kt`：新增 `listApps`（MAIN/LAUNCHER，
>    中文 Collator 排序，排除自己）。
> 10. `.android-inject/patch.py`：manifest 注入 `<queries>`（只声明 MAIN/LAUNCHER，
>     **不申请 QUERY_ALL_PACKAGES**）。已注入过的会跳过。
> 11. 版本号 5.1.0+20 → **5.2.0+21**；依赖不变。
> 12. 测试 123 条全绿；`flutter analyze` 无 error。

| 文件 | 字节 | MD5 |
|---|---|---|
| `pubspec.yaml` | 558 | `6442768fe04f2432c6cef904308af54c` |
| `README.md` | 53,957 | `44d7d1e75825c9a52fbb22b86a32bd00` |
| `.github/workflows/build.yml` | 9,510 | `8bf57bcb3475baac480584878f35875b` |
| `lib/app_picker.dart` | 8,012 | `2b6eab75f257009918fe16379eb9033b` |
| `lib/app_update.dart` | 19,846 | `55a2527f92f9727491b9116792616502` |
| `lib/content_feed.dart` | 14,941 | `c477ce3b9f98a85a1099be539f3337a1` |
| `lib/content_fetch.dart` | 23,847 | `d4d49bbb91d7c81f4fcd25dfa38d32e0` |
| `lib/content_intake.dart` | 24,009 | `2a32372206f7d35d0e717b34681c04e9` |
| `lib/culture_focus.dart` | 10,451 | `b2e5481b0fd4cd8f56ab68e904dbf520` |
| `lib/culture_library.dart` | 48,070 | `b43d18a30dceaf120f2b30af3fecbc85` |
| `lib/culture_page.dart` | 54,577 | `768101b87b347b0d1418bdf5559af28a` |
| `lib/culture_shelf.dart` | 16,719 | `e9f4558d30d509658ce6a4d1f78456e4` |
| `lib/culture_techtree.dart` | 11,834 | `35eb78ffc982fcd9d06f24b021d86d69` |
| `lib/deepseek_service.dart` | 12,063 | `8a4d9a670b3a9378ceeda3e3ba7d4210` |
| `lib/deepseek_sheet.dart` | 72,621 | `ccd3d91379d101cfbbc0ada026a813e3` |
| `lib/empire_assets.dart` | 897,977 | `61e06d9173a85e0dc101524597d8acc6` |
| `lib/empire_data.dart` | 19,564 | `aaca4183f71cc53fce9777e9181e76c2` |
| `lib/empire_page.dart` | 71,718 | `9bab00fac714fa2db5694fe15d00041d` |
| `lib/main.dart` | 139,867 | `c1cff9bf896d5f7ee99fe95438d27d4c` |
| `lib/medical_page.dart` | 66,637 | `cac60111718de4e5939b357a29719d6c` |
| `lib/native_clip.dart` | 7,430 | `0b36583f1fd34fff83a2e5020db0f2fa` |
| `lib/pages_extra.dart` | 138,365 | `b0f000e5b91e1c8b3575c3cefb5712e6` |
| `lib/player_target.dart` | 6,822 | `89994578d532502da9d6ceac81320087` |
| `lib/routine.dart` | 29,466 | `3447eeec132d3e6b407e0bd938d6892e` |
| `lib/routine_edit.dart` | 50,595 | `347f17de16e135876ea707e85e8ad8d1` |
| `lib/routine_page.dart` | 35,166 | `b690bfcdcfcd7b8b2c77beb27b071d7a` |
| `.android-inject/MainActivity.kt` | 14,399 | `8e8aa94354eb566cf872d5f989faa77b` |
| `.android-inject/ClipWatchService.kt` | 30,140 | `6d26333b7226dbbb0e3813907f79cc18` |
| `.android-inject/ClipPromptActivity.kt` | 7,346 | `7bb2d5f83cbfafeb33ccab85619b3e22` |
| `.android-inject/ApkProvider.kt` | 1,937 | `7c62fa727307282c4ac3b31494cd6b2b` |
| `.android-inject/patch.py` | 12,628 | `b13de4492b3227b93ab319ec2cc5c0ad` |
| `.android-inject/dt-release.jks` | 2,704 | `4ad915351096720f929147c9554d725a` |
