package __PKG__

import android.app.NotificationManager
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.provider.Settings
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * 和 Flutter 的桥：
 *   daily_tracker/clip         -> getInitial / isEnabled / status / test
 *                                 / openSettings / openOverlaySettings / readClip
 *   daily_tracker/clip_events  -> 运行中收到分享或悬浮条带进来的链接时推给 Dart
 *
 * 进 App 的方式都收口到 consumeIntent：
 *   1. 系统分享面板选本 App（ACTION_SEND，text/plain）；
 *   2. 无障碍服务弹出的悬浮条点「整理」；
 *   3. 直接点开 http(s) 链接（ACTION_VIEW）；
 *   4. 工具箱小窗里长按「改这一条」（带 dt_tool_id），落在工具库的编辑上。
 *
 * 还有一种特殊情况：悬浮条是「盲弹」的（系统不给服务读剪贴板），
 * 这时 Intent 只带 EXTRA_READ_CLIP=true，正文要等 App 真正拿到焦点后再读——
 * 前台 App 读剪贴板一定成功，这就是绕开 ROM 限制的那一步。
 */
class MainActivity : FlutterActivity() {

    private var eventSink: EventChannel.EventSink? = null
    private var pendingText: String = ""
    private var pendingReadClip: Boolean = false
    private var lastHandled: String = ""

    /// 工具小窗「改这一条」的通道。
    private var toolChannel: MethodChannel? = null
    /// 冷启动时 Flutter 还没起来，先把「要改哪条工具」记着。
    private var pendingToolId: Int = 0
    private var reminderChannel: MethodChannel? = null
    private val pendingReminderIds = ArrayList<Long>()
    private var pendingStepRoutineId: Long = 0
    private var pendingStepIndex: Int = 0
    private var pendingStepQuick: Boolean = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        applyReminderWindow(intent)
        consumeIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        applyReminderWindow(intent)
        consumeIntent(intent)
    }

    /// 闹钟提醒从锁屏 / 息屏拉起时，要让屏幕亮起并直接显示提醒。
    /// 普通打开 App 则恢复默认，避免之后一直盖在锁屏上。
    private fun applyReminderWindow(intent: Intent?) {
        val reminder = intent?.action == EventReminders.OPEN ||
            intent?.action == EventReminders.STEP_OPEN
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            setShowWhenLocked(reminder)
            setTurnScreenOn(reminder)
        } else {
            @Suppress("DEPRECATION")
            if (reminder) {
                window.addFlags(WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or
                    WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON)
            } else {
                window.clearFlags(WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or
                    WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON)
            }
        }
    }

    override fun onPause() {
        super.onPause()
        EventReminders.appForeground = false
    }

    override fun onResume() {
        super.onResume()
        EventReminders.appForeground = true
        // 盲弹进来时读剪贴板。放在 onResume（Activity 已可见）最稳，
        // 比 onWindowFocusChanged 早一步，冷启动也能在 Flutter 起来前读到。
        if (!pendingReadClip) return
        pendingReadClip = false
        val text = readClipSafe()
        if (text.isNotEmpty()) emit(text)
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (!hasFocus || !pendingReadClip) return
        pendingReadClip = false
        val text = readClipSafe()
        if (text.isEmpty()) return
        emit(text)
    }

    private fun consumeIntent(intent: Intent?) {
        if (intent == null) return
        if (intent.action == EventReminders.OPEN) {
            val id = intent.getLongExtra(EventReminders.EVENT_ID, 0)
            intent.removeExtra(EventReminders.EVENT_ID)
            if (id > 0) {
                // Activity 闹钟也能到点直接打开页面；即使广播被 ColorOS 拦住，
                // 这里仍记录一次真实到点，避免测试页误报「闹钟没触发」。
                EventReminders.noteAlarmFired(this)
                if (!pendingReminderIds.contains(id)) pendingReminderIds.add(id)
                EventReminders.clearNotification(this, "event:$id")
                reminderChannel?.invokeMethod("opened", null)
            }
            return
        }
        if (intent.action == EventReminders.STEP_OPEN) {
            val rid = intent.getLongExtra(EventReminders.ROUTINE_ID, 0)
            val idx = intent.getIntExtra(EventReminders.STEP_INDEX, 0)
            val quick = intent.getBooleanExtra(EventReminders.STEP_QUICK, false)
            intent.removeExtra(EventReminders.ROUTINE_ID)
            intent.removeExtra(EventReminders.STEP_INDEX)
            intent.removeExtra(EventReminders.STEP_QUICK)
            if (rid > 0) {
                EventReminders.noteAlarmFired(this)
                pendingStepRoutineId = rid
                pendingStepIndex = if (idx < 0) 0 else idx
                pendingStepQuick = quick
                EventReminders.clearNotification(this, EventReminders.STEP_TAG)
                reminderChannel?.invokeMethod("openedStep", null)
            }
            return
        }
        // 工具箱小窗里长按「改这一条」：先看这条，别让它被当成分享文本。
        val toolId = intent.getIntExtra(EXTRA_TOOL_ID, 0)
        if (toolId > 0) {
            // 同一个 Intent 会被 onCreate / onNewIntent 各读一次，读走就清掉。
            intent.removeExtra(EXTRA_TOOL_ID)
            requestEditTool(toolId)
            return
        }
        var text = ""
        when (intent.action) {
            Intent.ACTION_SEND -> {
                text = intent.getStringExtra(Intent.EXTRA_TEXT) ?: ""
                if (text.isBlank()) {
                    @Suppress("DEPRECATION")
                    val u: Uri? = intent.getParcelableExtra(Intent.EXTRA_STREAM)
                    if (u != null) text = u.toString()
                }
            }
            Intent.ACTION_VIEW -> text = intent.dataString ?: ""
            else -> text = intent.getStringExtra(EXTRA_TEXT) ?: ""
        }
        if (intent.getBooleanExtra(EXTRA_READ_CLIP, false)) {
            // 盲弹进来的：先记下来，等拿到焦点再读。
            pendingReadClip = true
        }
        text = text.trim()
        if (text.isEmpty() && !pendingReadClip) return
        // 只要用户点过「整理」，就先按已消费处理：服务那边半分钟内不再弹，
        // 否则进 App 后页面一渲染又冒一次「要整理吗」。
        ClipWatchService.markConsumed()
        if (text.isEmpty()) return
        emit(text)
    }

    /// 把「改哪条工具」送给 Flutter。冷启动时先存着，起来后自己来取。
    private fun requestEditTool(id: Int) {
        val ch = toolChannel
        if (ch == null) {
            pendingToolId = id
        } else {
            ch.invokeMethod("editTool", mapOf("id" to id))
        }
    }

    private fun emit(text: String) {
        val t = text.trim()
        if (t.isEmpty() || t == lastHandled) return
        lastHandled = t
        val sink = eventSink
        if (sink != null) {
            sink.success(t)
        } else {
            pendingText = t
        }
    }

    private fun readClipSafe(): String {
        return try {
            val cm = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
            if (!cm.hasPrimaryClip()) return ""
            val clip = cm.primaryClip ?: return ""
            if (clip.itemCount == 0) return ""
            clip.getItemAt(0).coerceToText(this)?.toString()?.trim() ?: ""
        } catch (e: Exception) {
            ""
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger

        reminderChannel = MethodChannel(messenger, "daily_tracker/reminders").apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "sync" -> EventReminders.sync(applicationContext) { ok ->
                        runOnUiThread { result.success(ok) }
                    }
                    "syncInfo" -> EventReminders.syncReport(applicationContext) { info ->
                        runOnUiThread { result.success(info) }
                    }
                    "lastFire" -> result.success(EventReminders.lastFiredAt(applicationContext))
                    "testReminder" -> EventReminders.testReminder(applicationContext) { info ->
                        runOnUiThread { result.success(info) }
                    }
                    "setSchedule" -> {
                        // Dart 用 invokeMapMethod 传的是 {'items': [...]}（Map），
                        // 以前按 List 强转直接拿到 null，清单被存成空的 → 正常定时提醒永远排不上。
                        // 两种形态都兼容：直接 List，或 Map 里的 items。
                        val args = call.arguments
                        val raw: List<*>? = when (args) {
                            is List<*> -> args
                            is Map<*, *> -> args["items"] as? List<*>
                            else -> null
                        }
                        val items = ArrayList<Map<String, Any?>>()
                        if (raw != null) {
                            for (e in raw) {
                                val m = e as? Map<*, *> ?: continue
                                val out = HashMap<String, Any?>()
                                out["id"] = (m["id"] as? Number)?.toLong() ?: 0L
                                out["name"] = m["name"] as? String ?: ""
                                out["mode"] = m["mode"] as? String ?: ""
                                out["time"] = (m["time"] as? Number)?.toLong() ?: 0L
                                items.add(out)
                            }
                        }
                        EventReminders.savePlan(applicationContext, items) { info ->
                            runOnUiThread { result.success(info) }
                        }
                    }
                    "takeOpened" -> {
                        val id = if (pendingReminderIds.isEmpty()) 0L else pendingReminderIds.removeAt(0)
                        result.success(id)
                    }
                    "takeOpenedStep" -> {
                        val rid = pendingStepRoutineId
                        val idx = pendingStepIndex
                        val quick = pendingStepQuick
                        pendingStepRoutineId = 0
                        pendingStepIndex = 0
                        pendingStepQuick = false
                        if (rid > 0) {
                            result.success(mapOf(
                                "routineId" to rid,
                                "stepIndex" to idx,
                                "quick" to quick
                            ))
                        } else {
                            result.success(null)
                        }
                    }
                    "status" -> {
                        EventReminders.createChannel(this@MainActivity)
                        result.success(mapOf(
                            "notifications" to EventReminders.notificationsAllowed(this@MainActivity),
                            "exact" to EventReminders.canScheduleExact(this@MainActivity),
                            "fullscreen" to EventReminders.canUseFullScreen(this@MainActivity),
                            "overlay" to Settings.canDrawOverlays(this@MainActivity),
                            "battery" to EventReminders.batteryIgnored(this@MainActivity)
                        ))
                    }
                    "startStepTimer" -> {
                        val endAt = call.argument<Number>("endAt")?.toLong() ?: 0L
                        val step = call.argument<String>("step") ?: ""
                        val routine = call.argument<String>("routine") ?: ""
                        val routineId = call.argument<Number>("routineId")?.toLong() ?: 0L
                        val stepIndex = call.argument<Number>("stepIndex")?.toInt() ?: 0
                        val quick = call.argument<Boolean>("quick") ?: false
                        result.success(EventReminders.startStepTimer(
                            this@MainActivity, endAt, step, routine,
                            routineId, stepIndex, quick))
                    }
                    "cancelStepTimer" -> {
                        EventReminders.cancelStepTimer(this@MainActivity)
                        result.success(true)
                    }
                    "dismissStepTimer" -> {
                        EventReminders.dismissStepTimer(this@MainActivity)
                        result.success(true)
                    }
                    "stopRing" -> {
                        EventReminders.stopRing()
                        result.success(true)
                    }
                    "ringNow" -> {
                        result.success(EventReminders.ringNow(this@MainActivity))
                    }
                    "fullScreenSettings" -> {
                        if (Build.VERSION.SDK_INT >= 34) {
                            try {
                                startActivity(Intent(
                                    "android.settings.MANAGE_APP_USE_FULL_SCREEN_INTENT",
                                    Uri.parse("package:$packageName")))
                            } catch (_: Exception) {}
                        }
                        result.success(null)
                    }
                    "overlaySettings" -> {
                        openOverlaySettings()
                        result.success(null)
                    }
                    "batterySettings" -> {
                        try {
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M &&
                                !EventReminders.batteryIgnored(this@MainActivity)) {
                                startActivity(Intent(
                                    Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                                    Uri.parse("package:$packageName")))
                            } else {
                                startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
                            }
                        } catch (_: Exception) {
                        }
                        result.success(null)
                    }
                    "appDetails" -> {
                        try {
                            startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                                Uri.parse("package:$packageName")))
                        } catch (_: Exception) {
                        }
                        result.success(null)
                    }
                    "notificationSettings" -> {
                        openReminderNotificationSettings()
                        result.success(null)
                    }
                    "exactSettings" -> {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
                            !EventReminders.canScheduleExact(this@MainActivity)) {
                            startActivity(Intent(Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM,
                                Uri.parse("package:$packageName")))
                        }
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }

        toolChannel = MethodChannel(messenger, "daily_tracker/quick")
        toolChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "getInitialEditTool" -> {
                    val t = pendingToolId
                    pendingToolId = 0
                    result.success(t)
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(messenger, "daily_tracker/clip").setMethodCallHandler { call, result ->
            when (call.method) {
                "getInitial" -> {
                    val t = pendingText
                    pendingText = ""
                    result.success(t)
                }
                "isEnabled" -> result.success(ClipWatchService.isEnabled(this))
                "status" -> result.success(ClipWatchService.status(this))
                "test" -> result.success(ClipWatchService.test())
                "readClip" -> result.success(readClipSafe())
                "notifyReady" -> result.success(ClipWatchService.canNotify(this))
                "requestNotify" -> result.success(requestNotifyPermission())
                "openSettings" -> result.success(openAccessibilitySettings())
                "openOverlaySettings" -> result.success(openOverlaySettings())
                else -> result.notImplemented()
            }
        }

        // App 自身的事：版本号、装新包、开外链。
        MethodChannel(messenger, "daily_tracker/app").setMethodCallHandler { call, result ->
            when (call.method) {
                "version" -> {
                    val pi = packageManager.getPackageInfo(packageName, 0)
                    val m = HashMap<String, Any>()
                    m["name"] = pi.versionName ?: ""
                    m["code"] = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                        pi.longVersionCode
                    } else {
                        @Suppress("DEPRECATION")
                        pi.versionCode.toLong()
                    }
                    result.success(m)
                }
                "canInstall" -> result.success(canInstallApk())
                "openInstallSettings" -> result.success(openInstallSettings())
                "installApk" -> {
                    val name = call.argument<String>("name") ?: ""
                    result.success(installApk(name))
                }
                "openUrl" -> {
                    val u = call.argument<String>("url") ?: ""
                    result.success(openUrl(u))
                }
                "openApp" -> {
                    val pkg = call.argument<String>("package") ?: ""
                    result.success(openApp(pkg))
                }
                "listApps" -> result.success(listApps())
                else -> result.notImplemented()
            }
        }

        // 跳到别的 App 时把这个事件的工具挂一个球，回来就收。
        // 没开「显示在其他应用上层」时 show 返回 false，Flutter 端提示一句就好。
        MethodChannel(messenger, "daily_tracker/overlay").setMethodCallHandler { call, result ->
            when (call.method) {
                "canDraw" -> result.success(OverlayBubble.canDraw(this))
                "show" -> {
                    val title = call.argument<String>("title") ?: ""
                    val items = call.argument<List<String>>("items") ?: emptyList<String>()
                    result.success(OverlayBubble.show(this, title, items))
                }
                "hide" -> {
                    OverlayBubble.hide()
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }

        EventChannel(messenger, "daily_tracker/clip_events").setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    eventSink = events
                    if (pendingText.isNotEmpty() && events != null) {
                        events.success(pendingText)
                        pendingText = ""
                    }
                }

                override fun onCancel(arguments: Any?) {
                    eventSink = null
                }
            }
        )
    }

    /// 装新包：系统安装器只认 content://，且要「安装未知应用」权限。
    private fun installApk(name: String): Boolean {
        return try {
            if (name.isEmpty() || name.contains('/') || name.contains("..")) return false
            val f = File(cacheDir, name)
            if (!f.exists()) return false
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && !packageManager.canRequestPackageInstalls()) {
                // 没授权就先带用户去开，回来再点一次即可。
                openInstallSettings()
                return false
            }
            val i = Intent(Intent.ACTION_VIEW)
            i.setDataAndType(ApkProvider.uriFor(packageName, name),
                "application/vnd.android.package-archive")
            i.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
            startActivity(i)
            true
        } catch (e: Exception) {
            false
        }
    }

    private fun canInstallApk(): Boolean {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                packageManager.canRequestPackageInstalls()
            } else {
                true
            }
        } catch (e: Exception) {
            false
        }
    }

    private fun openInstallSettings(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return false
        return try {
            val i = Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                Uri.parse("package:" + packageName))
            i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            startActivity(i)
            true
        } catch (e: Exception) {
            false
        }
    }

    // 以前只放行 http(s)，结果「跳 B站 App 看」这条路被自己的代码堵死了。
    // 现在 http/https 和 App scheme（bilibili:// snssdk1128:// 等）都放行，
    // 只拦掉明显危险的那几个（文件、安装包）。
    private fun openUrl(url: String): Boolean {
        val u = url.trim()
        if (u.isEmpty()) return false
        val lower = u.lowercase()
        if (lower.startsWith("file://") || lower.startsWith("content://")) return false
        if (!(lower.startsWith("http://") || lower.startsWith("https://") ||
              lower.matches(Regex("^[a-z][a-z0-9+.\\-]*://.*")))) return false
        return try {
            val i = Intent(Intent.ACTION_VIEW, Uri.parse(u))
            i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            startActivity(i)
            true
        } catch (e: Exception) {
            false
        }
    }

    // 列出能从桌面点开的 App（名字 + 包名），给「选 App」那个搜索页用。
    // 只靠 manifest 里 <queries> 的 MAIN/LAUNCHER，不申请 QUERY_ALL_PACKAGES；
    // 真拿不到的，用户还能手填包名兜底。
    private fun listApps(): List<Map<String, String>> {
        val out = ArrayList<Map<String, String>>()
        try {
            val main = Intent(Intent.ACTION_MAIN)
            main.addCategory(Intent.CATEGORY_LAUNCHER)
            val list = packageManager.queryIntentActivities(main, 0)
            val seen = HashSet<String>()
            for (ri in list) {
                val pkg = ri.activityInfo?.packageName ?: continue
                // 自己不用出现在「选 App」里
                if (pkg == packageName) continue
                if (!seen.add(pkg)) continue
                val label = try {
                    ri.loadLabel(packageManager).toString().trim()
                } catch (e: Exception) {
                    ""
                }
                val m = HashMap<String, String>()
                m["name"] = if (label.isEmpty()) pkg else label
                m["package"] = pkg
                out.add(m)
            }
            val coll = java.text.Collator.getInstance(java.util.Locale.CHINA)
            out.sortWith { a, b -> coll.compare(a["name"], b["name"]) }
        } catch (e: Exception) {
            // 拿不到就返回空，Flutter 那边会提示手填
        }
        return out
    }

    // 按包名拉起 App。没装就退到应用市场，别让用户卡在「点了没反应」。
    private fun openApp(pkg: String): Boolean {
        if (pkg.isBlank()) return false
        return try {
            val i = packageManager.getLaunchIntentForPackage(pkg)
            if (i != null) {
                i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                startActivity(i)
                true
            } else {
                try {
                    val m = Intent(Intent.ACTION_VIEW,
                        Uri.parse("market://details?id=$pkg"))
                    m.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    startActivity(m)
                    false
                } catch (e2: Exception) {
                    false
                }
            }
        } catch (e: Exception) {
            false
        }
    }

    private fun openAccessibilitySettings(): Boolean {
        return try {
            val i = Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)
            i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            startActivity(i)
            true
        } catch (e: Exception) {
            false
        }
    }

    /**
     * 通知权限（Android 13+ 是运行时权限）。
     *
     * 为什么需要：ColorOS 会静默拦「后台弹出界面」，startActivity 不报错也不显示。
     * 这时唯一的兜底是发通知 —— 但没授权的话通知会被直接丢弃，用户还是什么都看不到。
     */
    private fun requestNotifyPermission(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return false
        return try {
            val granted = checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) ==
                PackageManager.PERMISSION_GRANTED
            if (granted) return false
            requestPermissions(arrayOf(android.Manifest.permission.POST_NOTIFICATIONS), 2001)
            true
        } catch (e: Exception) {
            false
        }
    }

    private fun openReminderNotificationSettings() {
        EventReminders.createChannel(this)
        val permission = android.Manifest.permission.POST_NOTIFICATIONS
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            checkSelfPermission(permission) != PackageManager.PERMISSION_GRANTED) {
            val prefs = getSharedPreferences("event_reminder_permissions", Context.MODE_PRIVATE)
            if (!prefs.getBoolean("notificationRequested", false) ||
                shouldShowRequestPermissionRationale(permission)) {
                prefs.edit().putBoolean("notificationRequested", true).apply()
                if (requestNotifyPermission()) return
            }
        }
        val settings = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            if (getSystemService(NotificationManager::class.java).areNotificationsEnabled()) {
                Intent(Settings.ACTION_CHANNEL_NOTIFICATION_SETTINGS)
                    .putExtra(Settings.EXTRA_CHANNEL_ID, EventReminders.CHANNEL)
            } else {
                Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
            }.putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
        } else {
            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName"))
        }
        startActivity(settings)
    }

    private fun openOverlaySettings(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return false
        return try {
            val i = Intent(
                Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                Uri.parse("package:" + packageName)
            )
            i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            startActivity(i)
            true
        } catch (e: Exception) {
            false
        }
    }

    companion object {
        const val EXTRA_TEXT = "dt_clip_text"
        const val EXTRA_READ_CLIP = "dt_read_clip"
        const val EXTRA_TOOL_ID = "dt_tool_id"
    }
}
