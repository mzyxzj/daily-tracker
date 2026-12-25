#!/usr/bin/env python3
# 把「复制即弹」的原生部分注入到 CI 生成的 Android 壳里。
#
# 仓库只放 lib/ + pubspec + 这份注入脚本，Android 工程由 CI 里的
# `flutter create` 生成，所以原生文件必须在生成之后再写进去。
#
# 幂等：重复执行不会重复插入 <service> 或权限。

import glob
import os
import re
import shutil
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)


def fail(msg):
    print("INJECT FAILED: " + msg)
    sys.exit(1)


def read(p):
    with open(p, encoding="utf-8") as f:
        return f.read()


def write(p, s):
    os.makedirs(os.path.dirname(p), exist_ok=True)
    with open(p, "w", encoding="utf-8") as f:
        f.write(s)


def main():
    mains = glob.glob(
        os.path.join(ROOT, "android/app/src/main/**/MainActivity.kt"),
        recursive=True,
    )
    if not mains:
        fail("MainActivity.kt not found（是不是漏了 Generate Android shell 这一步？）")
    main_kt = mains[0]
    pkg_dir = os.path.dirname(main_kt)

    src = read(main_kt)
    m = re.search(r"^\s*package\s+([\w.]+)", src, re.M)
    if not m:
        fail("package 声明没找到")
    pkg = m.group(1)
    print("package = " + pkg)
    print("dir     = " + pkg_dir)

    for name in ("MainActivity.kt", "ClipWatchService.kt",
                 "ClipPromptActivity.kt", "ApkProvider.kt",
                 "OverlayBubble.kt", "EventReminderReceiver.kt",
                 "StepTimerService.kt"):
        body = read(os.path.join(HERE, name)).replace("__PKG__", pkg)
        write(os.path.join(pkg_dir, name), body)
        print("wrote " + name)

    # V6.24.6 起到点提醒只震动不出声：清掉旧版本拷贝进来的提示音文件。
    old_raw = os.path.join(ROOT, "android/app/src/main/res/raw/dt_alarm.wav")
    if os.path.exists(old_raw):
        os.remove(old_raw)
        print("removed res/raw/dt_alarm.wav")

    res_xml = os.path.join(ROOT, "android/app/src/main/res/xml/clip_service.xml")
    # 事件类型给全：很多 ROM 复制时只回 typeWindowContentChanged 甚至只回点击事件，
    # 只监听 typeWindowStateChanged 会整片漏掉。服务启动后还会用代码再设一遍。
    write(res_xml, """<?xml version="1.0" encoding="utf-8"?>
<accessibility-service xmlns:android="http://schemas.android.com/apk/res/android"
    android:accessibilityEventTypes="typeAllMask"
    android:accessibilityFeedbackType="feedbackGeneric"
    android:accessibilityFlags="flagDefault|flagRetrieveInteractiveWindows|flagIncludeNotImportantViews"
    android:canRetrieveWindowContent="true"
    android:notificationTimeout="80"
    android:description="@string/dt_clip_service_desc" />
""")
    print("wrote res/xml/clip_service.xml")

    strings = os.path.join(ROOT, "android/app/src/main/res/values/dt_strings.xml")
    write(strings, """<?xml version="1.0" encoding="utf-8"?>
<resources>
    <string name="dt_clip_service_desc">复制抖音、B站等分享链接时，在屏幕上方问你要不要整理进「文化」。只读剪贴板里的链接，不看别的内容。</string>
</resources>
""")
    print("wrote res/values/dt_strings.xml")

    # ---- 固定签名 ----
    # 模板默认 release 用 debug keystore，而 CI 每次 runner 的 debug 都是新生成的，
    # 结果就是「每个版本的签名都不一样」——覆盖安装必失败，卸掉重装就丢数据。
    # 这里放一把固定密钥，以后所有版本同签名，可以直接覆盖升级。
    #
    # 注意：不同 Flutter 版本的模板写法不一样（Groovy 是 `signingConfig signingConfigs.debug`，
    # Kotlin DSL 是 `signingConfig = signingConfigs.getByName("debug")`），
    # 只认一种就会静默落空——上一版在 CI 上其实仍然用 debug key 签名。
    ks_src = os.path.join(HERE, "dt-release.jks")
    ks_dst = os.path.join(ROOT, "android/app/dt-release.jks")
    if os.path.exists(ks_src):
        shutil.copyfile(ks_src, ks_dst)
        print("wrote app/dt-release.jks")

        gp = None
        for cand in ("android/app/build.gradle.kts", "android/app/build.gradle"):
            f = os.path.join(ROOT, cand)
            if os.path.exists(f):
                gp = f
                break
        if gp is None:
            fail("android/app/build.gradle(.kts) 都不存在")
        g = read(gp)
        kts = gp.endswith(".kts")

        if kts:
            rel_block = (
                '        create("rel") {\n'
                '            storeFile = file("dt-release.jks")\n'
                '            storePassword = "dt-release-2026"\n'
                '            keyAlias = "dt"\n'
                '            keyPassword = "dt-release-2026"\n'
                '        }\n'
            )
        else:
            rel_block = (
                '        rel {\n'
                '            storeFile file("dt-release.jks")\n'
                '            storePassword "dt-release-2026"\n'
                '            keyAlias "dt"\n'
                '            keyPassword "dt-release-2026"\n'
                '        }\n'
            )

        has_rel = ('create("rel")' in g) or re.search(r"(?m)^[ \t]*rel[ \t]*\{", g)
        if not has_rel:
            m = re.search(r"(?m)^[ \t]*signingConfigs[ \t]*\{[ \t]*\n", g)
            if m:
                # 新版模板自带 signingConfigs（里面给 debug 配了一个），把 rel 塞进去
                g = g[:m.end()] + rel_block + g[m.end():]
                print("injected rel into existing signingConfigs")
            else:
                block = "    signingConfigs {\n" + rel_block + "    }\n"
                m2 = re.search(r"android\s*\{\n", g)
                if not m2:
                    fail("android { 块没找到，无法注入签名配置")
                g = g[:m2.end()] + block + g[m2.end():]
                print("added signingConfigs block")

        # 把模板里指向 debug 的三种写法都换掉
        before = g
        g = g.replace('signingConfig = signingConfigs.getByName("debug")',
                      'signingConfig = signingConfigs.getByName("rel")')
        if kts:
            g = g.replace('signingConfig = signingConfigs.debug',
                          'signingConfig = signingConfigs.getByName("rel")')
        else:
            g = g.replace('signingConfig = signingConfigs.debug',
                          'signingConfig = signingConfigs.rel')
            g = g.replace('signingConfig signingConfigs.debug',
                          'signingConfig signingConfigs.rel')
        if g != before:
            print("release buildType -> rel")

        write(gp, g)
        wired = ('getByName("rel")' in g) or ('signingConfigs.rel' in g)
        if not wired:
            fail("build.gradle 里没接上 rel 签名（模板写法又变了？），否则每个版本签名都不同")
        print("release signing -> dt-release.jks")
    else:
        print("no dt-release.jks, keep template signing")

    manifest = os.path.join(ROOT, "android/app/src/main/AndroidManifest.xml")
    if not os.path.exists(manifest):
        fail("AndroidManifest.xml 不存在")
    mf = read(manifest)
    changed = False

    # Flutter 模板给 MainActivity 写了 android:taskAffinity=""：空 affinity + NEW_TASK
    # 在后台新建任务时，ColorOS 会把这个任务静默丢掉（和 ClipPromptActivity 踩过的坑一样）。
    # 步骤计时到点要靠系统闹钟直接拉起 MainActivity，必须去掉空 affinity，
    # 让它能被正常创建 / 复用到本应用的任务里。
    def _strip_main_affinity(manifest_text):
        def _fix(m):
            block = m.group(0)
            if ".MainActivity" not in block:
                return block
            return re.sub(r'\s*android:taskAffinity=""', "", block)
        return re.sub(r"<activity\b[^>]*?>", _fix, manifest_text, flags=re.S)

    mf2 = _strip_main_affinity(mf)
    if mf2 != mf:
        mf = mf2
        changed = True
        print("removed empty taskAffinity from MainActivity")

    perms = [
        "android.permission.INTERNET",
        # 悬浮条优先用「显示在其他应用上层」窗口类型，MIUI/HyperOS 上比
        # 无障碍专属窗口更不容易被拦。没授权时自动退回无障碍窗口，不影响使用。
        "android.permission.SYSTEM_ALERT_WINDOW",
        # 复制到链接时抖一下，视觉被系统吞了也知道有反应。
        "android.permission.VIBRATE",
        # 到点震动时保住 CPU，锁屏 / 后台也能一直震到用户处理。
        "android.permission.WAKE_LOCK",
        # ColorOS 拦「后台弹出界面」时，改为发通知提醒——没这个权限通知会被静默丢弃。
        "android.permission.POST_NOTIFICATIONS",
        "android.permission.SCHEDULE_EXACT_ALARM",
        # Android 13+ 自动授予、不可撤销的精确闹钟权限（应用商店外分发），保证 setAlarmClock 不被拒。
        "android.permission.USE_EXACT_ALARM",
        "android.permission.USE_FULL_SCREEN_INTENT",
        "android.permission.RECEIVE_BOOT_COMPLETED",
        # 步骤计时期间的前台服务：ColorOS 后台速冻会冻结进程、闹钟广播进不来，
        # 用常驻通知把进程钉在「正在运行」，到点才可靠。Android 14+ 还要声明具体类型。
        "android.permission.FOREGROUND_SERVICE",
        "android.permission.FOREGROUND_SERVICE_SPECIAL_USE",
        # 引导用户把本应用放进「忽略电池优化」白名单，避免熄屏后被系统压住闹钟。
        "android.permission.REQUEST_IGNORE_BATTERY_OPTIMIZATIONS",
        # App 内检查更新后直接装新包（还要用户在系统里开「安装未知应用」）。
        "android.permission.REQUEST_INSTALL_PACKAGES",
    ]
    for perm in perms:
        if perm not in mf:
            tag = '    <uses-permission android:name="%s"/>\n' % perm
            mf = re.sub(r"(<manifest[^>]*>\n)", lambda x: x.group(1) + tag, mf, count=1)
            changed = True
            print("added permission " + perm)

    # Android 11+ 不看 <queries> 就一个 App 都列不出来（queryIntentActivities 返回空）。
    # 只声明 MAIN/LAUNCHER 这一类，等价于「桌面能点开的」，不碰 QUERY_ALL_PACKAGES。
    #
    # 坑：flutter create 生成的壳里本来就有个 <queries>（PROCESS_TEXT，给复制粘贴用的）。
    # 早先按「有 <queries> 就跳过」写，结果 MAIN/LAUNCHER 永远加不上，
    # 装到手机上「选 App」一列空白。所以这里认的是 action，不是 <queries> 这个标签。
    qm = re.search(r"<queries>([\s\S]*?)</queries>", mf)
    if qm is None or "android.intent.category.LAUNCHER" not in qm.group(1):
        our = """    <queries>
        <intent>
            <action android:name="android.intent.action.MAIN" />
            <category android:name="android.intent.category.LAUNCHER" />
        </intent>
"""
        if qm is not None:
            # 壳里已有 PROCESS_TEXT 那一块：整块重排，我们的放最前，别的原样留着
            inner = qm.group(1).rstrip()
            mf = mf[:qm.start()] + our + inner + "\n    </queries>" + mf[qm.end():]
            print("added MAIN/LAUNCHER into existing <queries>")
        else:
            idx = mf.find("<application")
            if idx < 0:
                fail("<application 没找到，没法插 <queries>")
            mf = mf[:idx] + our + "    </queries>\n" + mf[idx:]
            print("added <queries> for listApps")
        changed = True

    if 'android:name=".ClipWatchService"' not in mf:
        service = """        <service
            android:name=".ClipWatchService"
            android:exported="true"
            android:label="文化 · 复制即整理"
            android:permission="android.permission.BIND_ACCESSIBILITY_SERVICE">
            <intent-filter>
                <action android:name="android.accessibilityservice.AccessibilityService" />
            </intent-filter>
            <meta-data
                android:name="android.accessibilityservice"
                android:resource="@xml/clip_service" />
        </service>
"""
        if "</application>" not in mf:
            fail("</application> 没找到")
        mf = mf.replace("</application>", service + "    </application>", 1)
        changed = True
        print("added ClipWatchService")

    if 'android:name=".ClipPromptActivity"' not in mf:
        # 不要 taskAffinity=""：空 affinity + NEW_TASK 会让系统在后台新建任务，
        # ColorOS 直接把这个任务丢掉（不报错也不显示）。留在本任务里更稳。
        # 也不要 noHistory：部分 ROM 会在窗口真正上屏前就把它回收。
        prompt = """        <activity
            android:name=".ClipPromptActivity"
            android:exported="false"
            android:excludeFromRecents="true"
            android:launchMode="singleTop"
            android:theme="@android:style/Theme.Translucent.NoTitleBar" />
"""
        if "</application>" not in mf:
            fail("</application> 没找到")
        mf = mf.replace("</application>", prompt + "    </application>", 1)
        changed = True
        print("added ClipPromptActivity")

    if 'android:name=".ApkProvider"' not in mf:
        provider = """        <provider
            android:name=".ApkProvider"
            android:authorities="${applicationId}.apk"
            android:exported="false"
            android:grantUriPermissions="true" />
"""
        if "</application>" not in mf:
            fail("</application> 没找到")
        mf = mf.replace("</application>", provider + "    </application>", 1)
        changed = True
        print("added ApkProvider")


    if "android.intent.action.SEND" not in mf:
        send_filter = """            <intent-filter>
                <action android:name="android.intent.action.SEND" />
                <category android:name="android.intent.category.DEFAULT" />
                <data android:mimeType="text/plain" />
            </intent-filter>
"""
        idx = mf.find("</activity>")
        if idx < 0:
            fail("</activity> 没找到")
        mf = mf[:idx] + send_filter + "        " + mf[idx:]
        changed = True
        print("added ACTION_SEND filter")

    if 'android:name=".EventReminderReceiver"' not in mf:
        receiver = """        <receiver
            android:name=".EventReminderReceiver"
            android:exported="false">
            <intent-filter>
                <action android:name="android.intent.action.BOOT_COMPLETED" />
                <action android:name="android.intent.action.MY_PACKAGE_REPLACED" />
                <action android:name="android.intent.action.TIME_SET" />
                <action android:name="android.intent.action.TIMEZONE_CHANGED" />
                <action android:name="android.app.action.SCHEDULE_EXACT_ALARM_PERMISSION_STATE_CHANGED" />
            </intent-filter>
        </receiver>
"""
        idx = mf.index("</application>")
        mf = mf[:idx].rstrip() + "\n" + receiver + "    " + mf[idx:]
        changed = True

    if 'android:name=".StepTimerService"' not in mf:
        # 步骤计时期间的前台服务：防 ColorOS 应用速冻，到点自己振动 + 拉起执行页。
        timer_svc = """        <service
            android:name=".StepTimerService"
            android:exported="false"
            android:foregroundServiceType="specialUse">
            <property
                android:name="android.app.PROPERTY_SPECIAL_USE_FGS_SUBTYPE"
                android:value="step countdown timer" />
        </service>
"""
        idx = mf.index("</application>")
        mf = mf[:idx].rstrip() + "\n" + timer_svc + "    " + mf[idx:]
        changed = True
        print("added StepTimerService")

    if changed:
        write(manifest, mf)
    else:
        print("manifest already patched")

    # 编译前自查：这几行缺一个就会在 build 时才炸。
    check = read(manifest)
    for needle in (".ClipWatchService", "@xml/clip_service", ".EventReminderReceiver",
                   ".StepTimerService", "FOREGROUND_SERVICE_SPECIAL_USE"):
        if needle not in check:
            fail("manifest 缺少 " + needle)
    if not os.path.exists(res_xml):
        fail("clip_service.xml 没写成功")
    print("INJECT OK")


if __name__ == "__main__":
    main()
