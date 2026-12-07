# Empire-V5.4 覆盖清单（5.4.0）

整包必须**全量覆盖**：`lib/` + `pubspec.yaml` + `.github/workflows/build.yml` + `.android-inject/`。
`lib/culture_feed.dart` 在 5.1 已删除，若你的工程里还有，先删掉。

> 5.4 只做一件事：给事件加**工具库**——主程序还是「打开 App」，
> 但地图工具、今日规划、配装截图这些「次程序」收到同一个页面里。
>
> 1. **新文件 `lib/routine_tool.dart`**：`RoutineTool` 模型 + `ToolDb`
>    （增删改查、`touch` 记用量、`copyTo` 跨事件搬、`counts` 统计）+
>    `ToolImages`（图片存 `tool_images/` 的一份副本，原图删了也不裂）。
>    新表 `routine_tools`，排序 `pinned DESC, use_count DESC, sort ASC`。
> 2. **新文件 `lib/routine_tools.dart`**：管理页。四类条目（链接 / 文本 /
>    另一个 App / 图片）、长按菜单（改名、钉住、复制到别的事件、删除）、
>    「从别的事件搬」批量勾选、空库时「按名字搜攻略」一键生成 B 站搜索链接。
>    另含只读文本页、文本编辑页、图片查看页。
> 3. `lib/routine.dart`：`ensureTables` 里建 `routine_tools`；`remove` 事件时
>    连工具带图片一起清（`ToolDb.removeAllOf`）。
> 4. `lib/routine_page.dart`：执行页（mode=open）下半屏加「辅助工具」2 列格子，
>    最多 6 个、超出折叠；`_useTool` 打开即计数（链接/App 要真跳成功才算）；
>    右上角加工具库入口；没配时给一条引导。首页 `RoutineHomePage` 接受可选
>    `now`（快照测试用，避免随时钟漂）。
> 5. `lib/routine_edit.dart`：「工具库」段落，点进管理页；事件列表的副标题
>    多一项「N 个工具」。
> 6. `lib/main.dart`：数据库 19 → **20**，补建 `routine_tools`。
>
> **没有新的原生改动**：图片走已有的 `image_picker` + `path_provider`，
> 链接和 App 走 5.2/5.3 已有的 `openUrl` / `openApp` / `listApps`。
> `.android-inject/` 六个文件与 5.3 完全一致，可以不动。

## 文件指纹（本版实测）

| 文件 | 字节 | MD5 |
|---|---:|---|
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
| `lib/main.dart` | 140,072 | `97fa944d98bbe8ee66891abceecdb1b4` |
| `lib/medical_page.dart` | 66,637 | `cac60111718de4e5939b357a29719d6c` |
| `lib/native_clip.dart` | 7,430 | `0b36583f1fd34fff83a2e5020db0f2fa` |
| `lib/pages_extra.dart` | 138,365 | `b0f000e5b91e1c8b3575c3cefb5712e6` |
| `lib/player_target.dart` | 6,822 | `89994578d532502da9d6ceac81320087` |
| `lib/routine.dart` | 29,658 | `ae45b7c3819b9473dadb34bf520f525f` |
| `lib/routine_edit.dart` | 52,590 | `f92240b59acde9386adbc9c273fac54e` |
| `lib/routine_page.dart` | 43,272 | `2b37a782c57d4c702ac6f23e685eecae` |
| `lib/routine_tool.dart` | 10,512 | `bf99d32bb7f576a38ff85a6f6d9a9ff8` |
| `lib/routine_tools.dart` | 38,096 | `b2fb3054f339d1efb7382ab525efda65` |
| `.android-inject/MainActivity.kt` | 14,399 | `8e8aa94354eb566cf872d5f989faa77b` |
| `.android-inject/ClipWatchService.kt` | 30,140 | `6d26333b7226dbbb0e3813907f79cc18` |
| `.android-inject/ClipPromptActivity.kt` | 7,346 | `7bb2d5f83cbfafeb33ccab85619b3e22` |
| `.android-inject/ApkProvider.kt` | 1,937 | `7c62fa727307282c4ac3b31494cd6b2b` |
| `.android-inject/patch.py` | 12,628 | `b13de4492b3227b93ab319ec2cc5c0ad` |
| `.android-inject/dt-release.jks` | 2,704 | `4ad915351096720f929147c9554d725a` |
