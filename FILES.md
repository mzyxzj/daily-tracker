# Empire-V5.7 覆盖清单（5.7.0）

整包必须**全量覆盖**：`lib/` + `pubspec.yaml` + `.github/workflows/build.yml` + `.android-inject/`。
`lib/culture_feed.dart` 在 5.1 已删除，若你的工程里还有，先删掉。

> 5.7 做的是「把顺序倒过来」：先给一件事，模块退到后面。
>
> 1. 新增 `lib/battery.dart`（**这份必须一起放进去**，缺了首页会白）
>    - 全 App 唯一的一份「现在几档」。之前 `ui_states.routine_energy`（首页）
>      和 `medical_logs.battery`（医疗）各写各的，同一时刻两个答案。
>    - 4 小时过期，超过按时间段猜。写入时顺带补一条 `medical_logs`，历史曲线不断层。
> 2. 新增 `lib/nav_intent.dart`
>    - 全局投递口，执行页的「跳转」工具往这里丢意图，MainShell 接。
>    - tab 用名字（`family` / `today` / `medical`…），不用下标。
> 3. `lib/routine.dart`
>    - 新增 `routine_feedback` 表、`kFb*` 信号常量、`energySlot`、
>      `LearnScore`、`computeLearnScores`（分桶 / 平滑 / 回退）；
>    - `pickRoutine` 多一个 `learn` 参数，分数加 `lb.score`，理由里带上「N 次里成 M 次」；
>    - `RoutineDb.energy/setEnergy` 改读写 `battery_logs`；
>    - 新增 `recordFeedback` / `recordShown`（同一天只记一次曝光）/ `learnScores`。
> 4. `lib/routine_page.dart`
>    - 标题「今天」→「现在」；卡面只留「开始 / 不是这个」，
>      改这条 / 看看还有什么 / 今天不看了收进右上角 ⋮ 的 `_cardMenu`；
>    - 连点三次「不是这个」走 `_pickFromThree`（三条挑一），不再无限换；
>    - 读完执行页记 `kFbDoneUp` 或 `kFbDone`（做完后电量升档算强正反馈）；
>    - 工具点击加 `kToolGo` 分支：关掉执行页再投递。
> 5. `lib/routine_tool.dart` / `lib/routine_tools.dart`
>    - 第 5 类 `kToolGo`（跳转），录入时 `_addGo` 先查成员/板块/医疗 tab/最近素材再弹窗。
> 6. `lib/medical_page.dart`
>    - `_tier` / `_battery` 从 `battery_logs` 读；`_setTier` 写 `2 - i`；
>    - 右上角显示「x 小时前记的」，老数据退成「今天记过」；
>    - 新增 `initialTab` / `intentTick`，深链能直接落到急救/治疗/预防。
> 7. `lib/culture_page.dart`
>    - `CulturePage` 不再给 `onOpenShelf`（素材库入口搬到文化 tab）；
>    - 新增 `CultureHubPage`：素材库 + 事件管理两张卡。
> 8. `lib/main.dart`
>    - DB 22 → 23，`onCreate`/`onUpgrade` 建 `battery_logs` + `routine_feedback`；
>    - 底部 8 个：现在 / 今日 / 查找 / 家庭 / 帝国 / 规划 / 文化 / 医疗，默认 `_idx = 0`；
>    - `navIntent` 监听 + `_navTick`，深链参数传给今日/查找/家庭/医疗；
>    - `_reflectExtra()`：反思正文拼上近 7 天医疗与事件汇总（只发汇总）。
> 9. `lib/pages_extra.dart`
>    - `SearchPage(initialQuery)`、`FamilyPage(initialMemberId)` 支持深链。
>
> 数据库改动可以覆盖安装：老库自动升到 23，`routines` / `medical_logs` 里的东西都在。
> `routine_feedback` 从空开始，所以**头两周推荐还是纯规则**，用够一个月才看得出差别。

### 全量 MD5

| 文件 | 字节 | MD5 |
|---|---|---|
| `lib/app_picker.dart` | 8,012 | `2b6eab75f257009918fe16379eb9033b` |
| `lib/app_update.dart` | 19,846 | `55a2527f92f9727491b9116792616502` |
| `lib/battery.dart` | 5,097 | `a56c8dc2cb5446faab8cc3cb8e3e115c` |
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
| `lib/empire_data.dart` | 19,564 | `aaca4183f71cc53fce9777e9181e76c2` |
| `lib/empire_page.dart` | 71,718 | `9bab00fac714fa2db5694fe15d00041d` |
| `lib/main.dart` | 147,958 | `f7b073c29c559dbe96cc7a5c9f87aa01` |
| `lib/medical_page.dart` | 80,976 | `e10d613c1c7f616ee11362a8d9b8830f` |
| `lib/native_clip.dart` | 7,430 | `0b36583f1fd34fff83a2e5020db0f2fa` |
| `lib/nav_intent.dart` | 2,551 | `79a5145c25dbd24607dd7e11caea5c45` |
| `lib/pages_extra.dart` | 139,856 | `c7553fbd1268a491a1be1b7f1483537a` |
| `lib/player_target.dart` | 6,822 | `89994578d532502da9d6ceac81320087` |
| `lib/routine.dart` | 36,689 | `379f255f15bf5ac08d39381c5c95012a` |
| `lib/routine_edit.dart` | 52,590 | `f92240b59acde9386adbc9c273fac54e` |
| `lib/routine_page.dart` | 48,656 | `0570b32b70bca4608c11093c78201f4b` |
| `lib/routine_tool.dart` | 10,753 | `b38464139edf45fb62fc481d0b1cba53` |
| `lib/routine_tools.dart` | 42,850 | `91a1ec0d33ceeea871fc62d587c5bde1` |
| `pubspec.yaml` | 558 | `e25f58f03c35d9b3bfc6fb55ba7d0b14` |
| `.github/workflows/build.yml` | 9,510 | `8bf57bcb3475baac480584878f35875b` |
| `.android-inject/ApkProvider.kt` | 1,937 | `7c62fa727307282c4ac3b31494cd6b2b` |
| `.android-inject/ClipPromptActivity.kt` | 7,346 | `7bb2d5f83cbfafeb33ccab85619b3e22` |
| `.android-inject/ClipWatchService.kt` | 30,140 | `6d26333b7226dbbb0e3813907f79cc18` |
| `.android-inject/MainActivity.kt` | 14,399 | `8e8aa94354eb566cf872d5f989faa77b` |
| `.android-inject/dt-release.jks` | 2,704 | `4ad915351096720f929147c9554d725a` |
| `.android-inject/patch.py` | 12,628 | `b13de4492b3227b93ab319ec2cc5c0ad` |
