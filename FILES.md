# Empire-V5.1 覆盖清单（5.1.0）

整包必须**全量覆盖**：`lib/` + `pubspec.yaml` + `.github/workflows/build.yml` + `.android-inject/`。
**注意：先删掉 `lib/culture_feed.dart`**，这一版把视频流整个文件删了；
留着它反而会因为 import 了已删除的符号而编译失败。

> 这一版做两件事：删掉视频模块，把事件模块变成可编辑。
>
> 1. **删除 `lib/culture_feed.dart`**（3,669 行）：全屏上下滑、内嵌播放器、
>    AI 工具包工作室、工具包列表全部下线。它回答「看哪条」，不是「现在干什么」。
> 2. **新文件 `lib/culture_shelf.dart`**：素材库。一列库 + 条数 + 未看，
>    点进去是目录，点条目直接跳原 App；粘链接 / 手动填 / 对一遍科技树都在这。
> 3. **新文件 `lib/routine_edit.dart`**：事件列表 + 编辑页。
>    新建 / 改 / 删 / 停用；字段含时间窗、星期、结束条件、配额、最低电量、
>    执行方式（步骤 / 打开 App）、素材来源、2 分钟版；改步骤自动升版本，旧版留档。
> 4. `lib/routine.dart`：`RoutineDef` 加 `enabled` / `quickSteps`；
>    `pickRoutine` 跳过停用的；新增 `save`（带版本比较）/ `setEnabled` / `remove` /
>    `versionsOf` / `fillQuickDefaults`。
> 5. `lib/routine_page.dart`：首页右上角改成「素材库 / 管理事件」两个入口；
>    卡片右上角 `v1 ✎` 可点进编辑；有 2 分钟版的事件多一行「只有 2 分钟」；
>    执行页支持 2 分钟版与「没有步骤」兜底。
> 6. `lib/culture_page.dart`：入口改为素材库 + 事件管理；补 `kFeedBg/kFeedInk` 常量。
> 7. `lib/culture_library.dart`：点条目不再进内置播放器，直接跳原 App。
> 8. `lib/culture_focus.dart`：改从 `culture_page.dart` 取常量。
> 9. `lib/main.dart`：数据库 17 → **18**，`routines` 补 `enabled` / `quick_json`，
>    升级时给两条内置事件补默认 2 分钟版。
> 10. 版本号 5.0.0+19 → **5.1.0+20**；依赖不变。
> 11. 测试 118 条全绿（新增 `routine_edit_test.dart` 7 条）；`flutter analyze` 无 error。

| 文件 | 字节 | MD5 |
|---|---|---|
| `pubspec.yaml` | 558 | `3be6b74c552bcd39741783beb227c37f` |
| `README.md` | 50,188 | `f577141b3b3e113c3e7f03c2565b0f1b` |
| `.github/workflows/build.yml` | 9,510 | `8bf57bcb3475baac480584878f35875b` |
| `lib/app_update.dart` | 18,991 | `be846d186d8133b72a28e257c3d7e120` |
| `lib/content_feed.dart` | 14,941 | `c477ce3b9f98a85a1099be539f3337a1` |
| `lib/content_fetch.dart` | 23,847 | `d4d49bbb91d7c81f4fcd25dfa38d32e0` |
| `lib/content_intake.dart` | 24,009 | `2a32372206f7d35d0e717b34681c04e9` |
| `lib/culture_focus.dart` | 10,451 | `b2e5481b0fd4cd8f56ab68e904dbf520` |
| `lib/culture_library.dart` | 47,824 | `06b985964e9b67750405c31f4c545203` |
| `lib/culture_page.dart` | 54,577 | `768101b87b347b0d1418bdf5559af28a` |
| `lib/culture_shelf.dart` | 15,160 | `d97aab2419c3c7ea809a0b12fddc7f77` |
| `lib/culture_techtree.dart` | 11,834 | `35eb78ffc982fcd9d06f24b021d86d69` |
| `lib/deepseek_service.dart` | 12,063 | `8a4d9a670b3a9378ceeda3e3ba7d4210` |
| `lib/deepseek_sheet.dart` | 72,621 | `ccd3d91379d101cfbbc0ada026a813e3` |
| `lib/empire_assets.dart` | 897,977 | `61e06d9173a85e0dc101524597d8acc6` |
| `lib/empire_data.dart` | 19,564 | `aaca4183f71cc53fce9777e9181e76c2` |
| `lib/empire_page.dart` | 71,718 | `9bab00fac714fa2db5694fe15d00041d` |
| `lib/main.dart` | 139,668 | `877f16045007966fabe10f5ae9471a96` |
| `lib/medical_page.dart` | 66,637 | `cac60111718de4e5939b357a29719d6c` |
| `lib/native_clip.dart` | 7,430 | `0b36583f1fd34fff83a2e5020db0f2fa` |
| `lib/pages_extra.dart` | 138,365 | `b0f000e5b91e1c8b3575c3cefb5712e6` |
| `lib/player_target.dart` | 6,822 | `89994578d532502da9d6ceac81320087` |
| `lib/routine.dart` | 26,190 | `963addbce8eed509b5398d1ec4dc38b4` |
| `lib/routine_edit.dart` | 40,227 | `9ce5e29d6c8ad9aa02d08693836b243e` |
| `lib/routine_page.dart` | 33,575 | `fb7c122a1d57328fcc182772ee3d7469` |
| `.android-inject/MainActivity.kt` | 12,848 | `7a2e94ce8135a7d61e33e937c8c73dd9` |
| `.android-inject/ClipWatchService.kt` | 30,140 | `6d26333b7226dbbb0e3813907f79cc18` |
| `.android-inject/ClipPromptActivity.kt` | 7,346 | `7bb2d5f83cbfafeb33ccab85619b3e22` |
| `.android-inject/ApkProvider.kt` | 1,937 | `7c62fa727307282c4ac3b31494cd6b2b` |
| `.android-inject/patch.py` | 11,142 | `e3187f554e526518c3a1befa50771057` |
| `.android-inject/dt-release.jks` | 2,704 | `4ad915351096720f929147c9554d725a` |
