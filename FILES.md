# Empire-V5.0 覆盖清单（5.0.0）

整包必须**全量覆盖**：`lib/` + `pubspec.yaml` + `.github/workflows/build.yml` + `.android-inject/`。

> 这一版换的是「推荐单位」：从推视频改成推事件。
>
> 1. **新文件 `lib/routine.dart`**：事件模型 + 调度器 + 三张表。事件带时间窗（可跨零点）、
>    结束条件、每日配额、最低电量；分类用「耗电 / 回电」而不是「学习 / 娱乐」，
>    所以累的时候只会推回电的事。`pickRoutine()` 只返回一条，附带一句「为什么是它」。
> 2. **新文件 `lib/routine_page.dart`**：节目单首页（一屏一条 + 电量三档 + 长按换一条）
>    和执行页（一屏一步、做完/跳过/太难了、结束时记强度）。
> 3. `lib/culture_page.dart`：首页从 `CultureFeedPage` 换成 `RoutineHomePage`，
>    老的信息流挪到右上角「全部内容」。
> 4. `lib/main.dart`：数据库 16 → **17**，建 routine 三张表并落四条种子。
> 5. `lib/app_update.dart`：加 `AppNative.openApp(package)`。
> 6. **`.android-inject/MainActivity.kt`**：`openUrl` 放行 App scheme（只拦 file/content），
>    新增 `openApp` 按包名拉起、没装退市场。**这一处改了原生，必须一起覆盖。**
> 7. 版本号 4.6.1+18 → **5.0.0+19**；依赖不变；数据库其余表不动。
> 8. 测试 111 条全绿（新增 `routine_test.dart` 11 条）；`flutter analyze` 无 error。

| 文件 | 字节 | MD5 |
|---|---|---|
| `pubspec.yaml` | 558 | `3d4a1d2248a312d493e5dc2ae5956f00` |
| `README.md` | 47,400 | `7fe33c871417eaeb42d158729369c837` |
| `.github/workflows/build.yml` | 9,510 | `8bf57bcb3475baac480584878f35875b` |
| `lib/app_update.dart` | 18,991 | `be846d186d8133b72a28e257c3d7e120` |
| `lib/content_feed.dart` | 14,941 | `c477ce3b9f98a85a1099be539f3337a1` |
| `lib/content_fetch.dart` | 23,847 | `d4d49bbb91d7c81f4fcd25dfa38d32e0` |
| `lib/content_intake.dart` | 24,009 | `2a32372206f7d35d0e717b34681c04e9` |
| `lib/culture_feed.dart` | 131,499 | `b3345bfe052d3555f5a41c049d3b3696` |
| `lib/culture_focus.dart` | 10,445 | `26a4bef8170b5c0f5b8cd9e1fe1067f7` |
| `lib/culture_library.dart` | 47,563 | `31bea4b29cde74c39c072a53b4a8b1e1` |
| `lib/culture_page.dart` | 53,919 | `1748f059a0fca7161205c41ae15766a8` |
| `lib/culture_techtree.dart` | 11,834 | `35eb78ffc982fcd9d06f24b021d86d69` |
| `lib/routine.dart` | 18,440 | `82ab84ca903cfd41a2e4f3ee9b5abe2d` |
| `lib/routine_page.dart` | 29,503 | `8b9b49ce541f36c9d7c2e2596b548b34` |
| `lib/deepseek_service.dart` | 12,063 | `8a4d9a670b3a9378ceeda3e3ba7d4210` |
| `lib/deepseek_sheet.dart` | 72,621 | `ccd3d91379d101cfbbc0ada026a813e3` |
| `lib/empire_assets.dart` | 897,977 | `61e06d9173a85e0dc101524597d8acc6` |
| `lib/empire_data.dart` | 19,564 | `aaca4183f71cc53fce9777e9181e76c2` |
| `lib/empire_page.dart` | 71,718 | `9bab00fac714fa2db5694fe15d00041d` |
| `lib/main.dart` | 139,404 | `57b1415d841bd24b57c40d009e2a1aa0` |
| `lib/medical_page.dart` | 66,637 | `cac60111718de4e5939b357a29719d6c` |
| `lib/native_clip.dart` | 7,430 | `0b36583f1fd34fff83a2e5020db0f2fa` |
| `lib/pages_extra.dart` | 138,365 | `b0f000e5b91e1c8b3575c3cefb5712e6` |
| `lib/player_target.dart` | 6,822 | `89994578d532502da9d6ceac81320087` |
| `.android-inject/MainActivity.kt` | 12,848 | `7a2e94ce8135a7d61e33e937c8c73dd9` |
| `.android-inject/ClipWatchService.kt` | 30,140 | `6d26333b7226dbbb0e3813907f79cc18` |
| `.android-inject/ClipPromptActivity.kt` | 7,346 | `7bb2d5f83cbfafeb33ccab85619b3e22` |
| `.android-inject/ApkProvider.kt` | 1,937 | `7c62fa727307282c4ac3b31494cd6b2b` |
| `.android-inject/patch.py` | 11,142 | `e3187f554e526518c3a1befa50771057` |
| `.android-inject/dt-release.jks` | 2,704 | `4ad915351096720f929147c9554d725a` |

## 覆盖后自检

```bash
grep -n '^version' pubspec.yaml                      # 期望 5.0.0+19
grep -c 'routines' lib/routine.dart                  # 期望 ≥ 3
grep -c 'pickRoutine' lib/routine_page.dart          # 期望 ≥ 1
grep -c 'openApp' .android-inject/MainActivity.kt    # 期望 3（分支 + 方法 + 注释外）
grep -c 'RoutineHomePage' lib/culture_page.dart      # 期望 ≥ 1
grep -c 'version: 17' lib/main.dart                  # 期望 1
md5sum lib/routine.dart lib/routine_page.dart        # 应等于上表
```
