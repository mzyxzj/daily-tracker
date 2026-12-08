# Empire-V6.1 覆盖清单（6.1.0）

整包必须**全量覆盖**：`lib/` + `pubspec.yaml` + `.github/workflows/build.yml` + `.android-inject/`。

> 6.1 做的是「事件归各模块」：文化页只列文化类，治疗搬进事件表，
> 「现在」页当调度方。
>
> 1. 新增 `lib/event_domain.dart`（**必须一起放**，缺了编译不过）
>    - 七个来源的 key / 名字 / 图标 / 一句说明；
>    - `normalizeDomain()` 把老库的空值和脏值收成 `self`。
> 2. `lib/routine.dart`
>    - `RoutineDef` 加 `domain` / `gain` / `minutes`，`copyWith`；
>    - 建表补三列；`_backfillDomain()` 把 `material='culture'` 的标成文化（一次）；
>    - `migrateMedicalTreats()`：治疗搬进事件表，`to_event` 打标记，幂等；
>    - `restoreDefaultTreats()`：删光之后能补回八条；
>    - `recordMedicalDone()`：医疗事件做完只记流水，不动电量；
>    - 种子判据排除 medical，避免「先搬了治疗，种子就不种了」。
> 3. `lib/routine_edit.dart`
>    - 列表页可按 `domain` 过滤，标题 / 计数 / 来源标签跟着变；
>    - 编辑页加来源 chips，新建默认落在进来的模块。
> 4. `lib/culture_page.dart`
>    - 文化入口改成「文化事件」，badge 只数 `domain = culture`。
> 5. `lib/medical_page.dart`
>    - 治疗 tab 读 `domain = medical` 的事件；排序按旧规矩（见底只留 10 分钟内的）；
>    - 开始走 `RoutineRunPage`，做完问一句「好一点了吗」，记 `medical_events`；
>    - 卡片 ⋯ 改成「编辑事件 / 先不推 / 删除」；
>    - 「恢复内置动作」同时补急救预防与八条治疗。
> 6. `lib/routine_page.dart`
>    - 卡面标来源（自己的事不标）；做完医疗事件顺手记流水。
> 7. `lib/main.dart`
>    - DB 25；文化深链进文化事件列表；`MedicalDb` / `RoutineDb` 都补齐。
>
> 覆盖安装数据都在。事件表只加列，步骤仍是 `routine_versions.steps_json`。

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
| `lib/main.dart` | 155,270 | `4a675a956b6a4cf60daf14fdd5781ccb` |
| `lib/medical_page.dart` | 85,217 | `04b48d36d7da703dde91fa34ed2263b7` |
| `lib/module_peek.dart` | 2,824 | `94f841a24d32a303ce58fd963fe1fba4` |
| `lib/module_pick.dart` | 13,940 | `0445ae2e6361798958020f62c590c65b` |
| `lib/modules_drawer.dart` | 8,284 | `42220f66aa62c0ffbac4fb5f6b28c9d5` |
| `lib/native_clip.dart` | 7,430 | `0b36583f1fd34fff83a2e5020db0f2fa` |
| `lib/nav_intent.dart` | 2,551 | `79a5145c25dbd24607dd7e11caea5c45` |
| `lib/overlay_bubble.dart` | 1,522 | `963953dcbcbc652957d8bf4ac4688ee1` |
| `lib/pages_extra.dart` | 139,856 | `c7553fbd1268a491a1be1b7f1483537a` |
| `lib/player_target.dart` | 6,822 | `89994578d532502da9d6ceac81320087` |
| `lib/routine.dart` | 47,078 | `2371c4ca6e68d19f73ba291bc15a1e41` |
| `lib/routine_edit.dart` | 60,518 | `6fbab35b5af68423f90f2ae52adcb68e` |
| `lib/routine_page.dart` | 61,415 | `0509888e6edb632eb501eda8a7d492b7` |
| `lib/routine_tool.dart` | 11,902 | `c6f72d014cdbeab79b9d5acaa810fc0c` |
| `lib/routine_tools.dart` | 49,659 | `9c61fb8cc4e0f4bee99d15c18f14c972` |
| `pubspec.yaml` | 558 | `0b8f0ff45f85395e44797c6751318b47` |
| `.github/workflows/build.yml` | 9,510 | `8bf57bcb3475baac480584878f35875b` |
| `.android-inject/ApkProvider.kt` | 1,937 | `7c62fa727307282c4ac3b31494cd6b2b` |
| `.android-inject/ClipPromptActivity.kt` | 7,346 | `7bb2d5f83cbfafeb33ccab85619b3e22` |
| `.android-inject/ClipWatchService.kt` | 30,140 | `6d26333b7226dbbb0e3813907f79cc18` |
| `.android-inject/MainActivity.kt` | 15,278 | `831ef0985f8e4d9f45a60b38127c4d5f` |
| `.android-inject/OverlayBubble.kt` | 8,103 | `78e8a2af228bdfdf832ce51a9d3f8e00` |
| `.android-inject/dt-release.jks` | 2,704 | `4ad915351096720f929147c9554d725a` |
| `.android-inject/patch.py` | 12,665 | `f2137376319e72b6aee229026b0fbc99` |
