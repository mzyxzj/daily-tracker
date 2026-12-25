package __PKG__

import android.app.ActivityOptions
import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.database.sqlite.SQLiteDatabase
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.VibrationAttributes
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.provider.Settings
import android.util.Log
import io.flutter.util.PathUtils
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.Calendar
import java.util.concurrent.Executors

class EventReminderReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val pending = goAsync()
        val app = context.applicationContext
        if (intent.action == EventReminders.ALARM) EventReminders.noteAlarmFired(app)
        if (intent.action == EventReminders.STEP_TIMER_ALARM) {
            EventReminders.stepTimerFired(app) { pending.finish() }
            return
        }
        val restore = intent.action == Intent.ACTION_BOOT_COMPLETED ||
            intent.action == Intent.ACTION_MY_PACKAGE_REPLACED ||
            intent.action == Intent.ACTION_TIME_CHANGED ||
            intent.action == Intent.ACTION_TIMEZONE_CHANGED ||
            intent.action == "android.app.action.SCHEDULE_EXACT_ALARM_PERMISSION_STATE_CHANGED"
        EventReminders.sync(app) {
            if (restore) EventReminders.restoreStepTimer(app)
            pending.finish()
        }
    }
}

/**
 * 只震动，不出声。
 *
 * 铃声在办公室里太吵，所以所有到点提醒（事件定时 / 一次性、步骤计时）统一改成持续震动：
 * 按接近闹钟的长节奏波形循环，直到用户处理提醒或 60 秒后自动停。
 * 用 USAGE_ALARM 的震动属性，跟随系统「闹钟」震动设置。
 */
object AlarmRinger {
    private val main = Handler(Looper.getMainLooper())
    private var vibrator: Vibrator? = null
    private var wake: PowerManager.WakeLock? = null
    private var stopTask: Runnable? = null
    private var ringing = false

    fun start(context: Context): Boolean {
        val app = context.applicationContext
        if (Looper.myLooper() == Looper.getMainLooper()) return startNow(app)
        main.post { startNow(app) }
        return true
    }

    @Synchronized
    private fun startNow(app: Context): Boolean {
        if (ringing) return true
        ringing = true
        var vibe = false
        try {
            val v = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                app.getSystemService(VibratorManager::class.java).defaultVibrator
            } else {
                @Suppress("DEPRECATION")
                app.getSystemService(Context.VIBRATOR_SERVICE) as Vibrator
            }
            // 长震 + 短歇，满振幅，隔着衣服也能感觉到。
            val pattern = longArrayOf(0, 550, 220, 550, 220, 800, 200, 800, 200, 1200, 350)
            val amps = intArrayOf(0, 255, 0, 255, 0, 255, 0, 255, 0, 255, 0)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val effect = VibrationEffect.createWaveform(pattern, amps, 0)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    val attrs = VibrationAttributes.Builder()
                        .setUsage(VibrationAttributes.USAGE_ALARM)
                        .build()
                    v.vibrate(effect, attrs)
                } else {
                    v.vibrate(effect)
                }
            } else {
                @Suppress("DEPRECATION")
                v.vibrate(pattern, 0)
            }
            vibrator = v
            vibe = true
        } catch (e: Exception) {
            Log.w("EventReminders", "Could not start vibration", e)
        }

        if (!vibe) {
            ringing = false
            return false
        }
        // 震动期间保住 CPU，锁屏 / 后台也能完整震到用户处理。
        try {
            val pm = app.getSystemService(Context.POWER_SERVICE) as PowerManager
            wake = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "dt:alarm-vibrate").apply {
                setReferenceCounted(false)
                acquire(70_000L)
            }
        } catch (e: Exception) {
            Log.w("EventReminders", "Could not hold wake lock", e)
        }
        val task = Runnable { stopNow() }
        stopTask = task
        main.postDelayed(task, 60_000L)
        return true
    }

    fun stop() {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            stopNow()
        } else {
            main.post { stopNow() }
        }
    }

    @Synchronized
    private fun stopNow() {
        stopTask?.let { main.removeCallbacks(it) }
        stopTask = null
        try {
            vibrator?.cancel()
        } catch (_: Exception) {
        }
        vibrator = null
        try {
            if (wake?.isHeld == true) wake?.release()
        } catch (_: Exception) {
        }
        wake = null
        ringing = false
    }
}

object EventReminders {
    const val OPEN = "__PKG__.OPEN_EVENT_REMINDER"
    const val EVENT_ID = "dt_reminder_event_id"
    const val ROUTINE_ID = "dt_reminder_routine_id"
    const val STEP_INDEX = "dt_reminder_step_index"
    const val STEP_QUICK = "dt_reminder_step_quick"
    const val CHANNEL = "event_alarms_v3"
    const val ALARM = "__PKG__.EVENT_REMINDER_ALARM"
    const val STEP_TIMER_ALARM = "__PKG__.STEP_TIMER_ALARM"
    const val STEP_OPEN = "__PKG__.OPEN_STEP_TIMER"
    const val STEP_TAG = "step_timer"
    private const val STEP_PREFS = "step_timer_state"
    private const val STEP_REQ = 7001
    private const val EVENT_OPEN_REQ = 9101
    private const val STEP_OPEN_REQ = 9102
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    /// App 是否在前台。计时到点时若人在 App 里，让页内自己提示，不再弹通知 / 重复拉起。
    @Volatile
    var appForeground = false

    private data class Reminder(val id: Long, val name: String, val mode: String, val time: Long) {
        fun next(after: Long): Long? {
            if (mode == "once") return time.takeIf { it > after }
            val day = dailyAt(after)
            if (day.timeInMillis <= after) {
                day.add(Calendar.DATE, 1)
                // A DST gap can normalize the hour. Reapply the wall-clock time tomorrow.
                setClock(day)
            }
            return day.timeInMillis
        }

        fun latest(now: Long): Long {
            if (mode == "once") return time
            val day = dailyAt(now)
            if (day.timeInMillis > now) {
                day.add(Calendar.DATE, -1)
                setClock(day)
            }
            return day.timeInMillis
        }

        private fun dailyAt(epoch: Long) = Calendar.getInstance().apply {
            timeInMillis = epoch
            setClock(this)
        }

        private fun setClock(day: Calendar) {
            day.set(Calendar.HOUR_OF_DAY, (time / 60).toInt())
            day.set(Calendar.MINUTE, (time % 60).toInt())
            day.set(Calendar.SECOND, 0)
            day.set(Calendar.MILLISECOND, 0)
        }
    }

    fun canScheduleExact(context: Context): Boolean =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.S ||
            context.getSystemService(AlarmManager::class.java).canScheduleExactAlarms()

    fun canUseFullScreen(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < 34) return true
        return context.getSystemService(NotificationManager::class.java).canUseFullScreenIntent()
    }

    fun notificationsAllowed(context: Context): Boolean {
        val manager = context.getSystemService(NotificationManager::class.java)
        return manager.areNotificationsEnabled() &&
            (Build.VERSION.SDK_INT < Build.VERSION_CODES.O ||
                manager.getNotificationChannel(CHANNEL)?.importance != NotificationManager.IMPORTANCE_NONE)
    }

    fun createChannel(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = context.getSystemService(NotificationManager::class.java)
        // 以前版本建过的旧通道（没声音 / 参数不同）直接清掉，免得残留。
        for (old in listOf("event_reminders", "event_alarms")) {
            if (manager.getNotificationChannel(old) != null) manager.deleteNotificationChannel(old)
        }
        if (manager.getNotificationChannel(CHANNEL) != null) return
        val channel = NotificationChannel(CHANNEL, "事件闹钟提醒", NotificationManager.IMPORTANCE_HIGH)
        channel.description = "定时事件、一次性事件与步骤计时的到点振动提醒"
        channel.setSound(null, null)
        channel.enableVibration(false)
        channel.lockscreenVisibility = Notification.VISIBILITY_PRIVATE
        manager.createNotificationChannel(channel)
    }

    @Suppress("DEPRECATION")
    private fun builder(context: Context): Notification.Builder {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            return Notification.Builder(context, CHANNEL)
        }
        return Notification.Builder(context).setPriority(Notification.PRIORITY_MAX)
    }

    /// 用系统「闹钟」级别的 setAlarmClock 排程：
    /// - 不需要 SCHEDULE_EXACT_ALARM 权限（Android 14+ 默认不给，走精确闹钟会被降级成
    ///   setAndAllowWhileIdle，熄屏进入 Doze 后被推迟到下次打开 App 才触发）；
    /// - Doze 下也会准时唤醒设备，状态栏显示闹钟图标。
    /// 万一系统拒绝，再退回原有的精确 / 非精确闹钟。
    ///
    /// show 是「查看 / 编辑这条闹钟」的入口（点状态栏闹钟图标时使用），并不会在到点时
    /// 自动启动 Activity。真正负责打开页面的，是另外登记的 Activity PendingIntent 闹钟。
    private fun scheduleAt(context: Context, alarm: AlarmManager, at: Long,
                           operation: PendingIntent, show: PendingIntent) {
        try {
            alarm.setAlarmClock(AlarmManager.AlarmClockInfo(at, show), operation)
            return
        } catch (e: Exception) {
            Log.w("EventReminders", "setAlarmClock failed, falling back", e)
        }
        try {
            if (canScheduleExact(context)) {
                alarm.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, operation)
            } else {
                alarm.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, operation)
            }
        } catch (_: SecurityException) {
            alarm.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, operation)
        }
    }

    /// 事件闹钟详情入口：点状态栏 / 锁屏上的闹钟信息时落到该事件。
    /// 请求码 9001，和步骤计时（9002）分开，避免互相覆盖。
    private fun eventShow(context: Context, reminder: Reminder): PendingIntent {
        val open = Intent(context, MainActivity::class.java)
            .setAction(OPEN)
            .setData(Uri.parse("dailytracker://event-reminder/${reminder.id}"))
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or
                Intent.FLAG_ACTIVITY_CLEAR_TOP or
                Intent.FLAG_ACTIVITY_SINGLE_TOP)
            .putExtra(EVENT_ID, reminder.id)
        return PendingIntent.getActivity(
            context, 9001, open,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            balOptions()
        )
    }

    /// 步骤计时的闹钟详情入口：点状态栏 / 锁屏上的闹钟信息时回到那一步。
    /// 请求码 9002，和事件提醒（9001）分开。
    private fun stepShow(context: Context, routineId: Long, stepIndex: Int, quick: Boolean): PendingIntent {
        val open = Intent(context, MainActivity::class.java)
            .setAction(STEP_OPEN)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or
                Intent.FLAG_ACTIVITY_CLEAR_TOP or
                Intent.FLAG_ACTIVITY_SINGLE_TOP)
            .putExtra(ROUTINE_ID, routineId)
            .putExtra(STEP_INDEX, stepIndex)
            .putExtra(STEP_QUICK, quick)
        return PendingIntent.getActivity(
            context, 9002, open,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            balOptions()
        )
    }

    /// Android 14/15+ 对 PendingIntent 的后台启动默认不再放行。这个 App 的闹钟是用户
    /// 主动创建的、且已有悬浮窗 / 全屏通知权限，明确声明允许系统发送方拉起 Activity。
    private fun balOptions(): android.os.Bundle? {
        if (Build.VERSION.SDK_INT < 34) return null
        val options = ActivityOptions.makeBasic()
        options.setPendingIntentBackgroundActivityStartMode(
            ActivityOptions.MODE_BACKGROUND_ACTIVITY_START_ALLOWED)
        if (Build.VERSION.SDK_INT >= 35) {
            options.setPendingIntentCreatorBackgroundActivityStartMode(
                ActivityOptions.MODE_BACKGROUND_ACTIVITY_START_ALLOWED)
        }
        return options.toBundle()
    }

    /// 直接把「打开事件确认页」注册为系统闹钟 operation。AlarmManager 到点发送的是
    /// Activity PendingIntent（系统发送方），不等广播接收器先运行，也不靠 startActivity
    /// 硬闯后台限制。请求码固定、目标 id 只放 extra（extra 不参与 PendingIntent 身份），
    /// 因此重排会替换旧闹钟，取消也能找到同一个 PendingIntent。
    private fun eventOpen(context: Context, eventId: Long): PendingIntent {
        val open = Intent(context, MainActivity::class.java)
            .setAction(OPEN)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or
                Intent.FLAG_ACTIVITY_CLEAR_TOP or
                Intent.FLAG_ACTIVITY_SINGLE_TOP)
            .putExtra(EVENT_ID, eventId)
        return PendingIntent.getActivity(
            context, EVENT_OPEN_REQ, open,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            balOptions()
        )
    }

    /// 步骤计时同样直接注册 Activity 闹钟；与广播通道并存，谁先到都能回到对应步骤。
    private fun stepOpen(context: Context, routineId: Long, stepIndex: Int, quick: Boolean): PendingIntent {
        val open = Intent(context, MainActivity::class.java)
            .setAction(STEP_OPEN)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or
                Intent.FLAG_ACTIVITY_CLEAR_TOP or
                Intent.FLAG_ACTIVITY_SINGLE_TOP)
            .putExtra(ROUTINE_ID, routineId)
            .putExtra(STEP_INDEX, stepIndex)
            .putExtra(STEP_QUICK, quick)
        return PendingIntent.getActivity(
            context, STEP_OPEN_REQ, open,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            balOptions()
        )
    }

    fun sync(context: Context, done: (Boolean) -> Unit = {}) {
        worker.execute {
            try {
                val outcome = reconcile(context)
                done(outcome.error.isEmpty())
            } catch (e: Exception) {
                Log.w("EventReminders", "Could not update alarms", e)
                done(false)
            }
        }
    }

    /// Dart 侧把「当前所有提醒」直接交过来（省掉原生读 SQLite 的所有不确定因素）。
    fun savePlan(context: Context, items: List<Map<String, Any?>>, done: (Map<String, Any?>) -> Unit) {
        try {
            val arr = JSONArray()
            for (item in items) {
                val o = JSONObject()
                o.put("id", (item["id"] as? Number)?.toLong() ?: 0L)
                o.put("name", item["name"] as? String ?: "")
                o.put("mode", item["mode"] as? String ?: "")
                o.put("time", (item["time"] as? Number)?.toLong() ?: 0L)
                arr.put(o)
            }
            context.getSharedPreferences("event_reminder_plan", Context.MODE_PRIVATE)
                .edit().putString("items", arr.toString()).commit()
        } catch (e: Exception) {
            Log.w("EventReminders", "Could not save reminder plan", e)
        }
        worker.execute {
            try {
                val outcome = reconcile(context)
                done(report(context, outcome))
            } catch (e: Exception) {
                Log.w("EventReminders", "Could not update alarms", e)
                val out = HashMap<String, Any?>()
                out["ok"] = false
                out["error"] = e.javaClass.simpleName + ":" + (e.message ?: "")
                out["count"] = items.size
                out["scheduled"] = 0L
                out["now"] = System.currentTimeMillis()
                done(out)
            }
        }
    }

    /// 3 秒后触发一条测试提醒，验证「震动 + 通知 + 打开 App」整条链路。
    fun testReminder(context: Context, done: (Map<String, Any?>) -> Unit) {
        worker.execute {
            try {
                val at = System.currentTimeMillis() + 3000L
                val planPrefs = context.getSharedPreferences("event_reminder_plan", Context.MODE_PRIVATE)
                val raw = planPrefs.getString("items", "[]") ?: "[]"
                val old = try {
                    JSONArray(raw)
                } catch (_: Exception) {
                    JSONArray()
                }
                val arr = JSONArray()
                for (i in 0 until old.length()) {
                    val item = old.optJSONObject(i) ?: continue
                    if (item.optLong("id") == 880000001L) continue
                    arr.put(item)
                }
                val o = JSONObject()
                o.put("id", 880000001L)
                o.put("name", "测试提醒：到点振动并打开")
                o.put("mode", "once")
                o.put("time", at)
                arr.put(o)
                planPrefs.edit().putString("items", arr.toString()).commit()
                val outcome = reconcile(context)
                done(report(context, outcome))
            } catch (e: Exception) {
                val out = HashMap<String, Any?>()
                out["ok"] = false
                out["error"] = e.javaClass.simpleName
                done(out)
            }
        }
    }

    /// 优先用 Dart 交过来的清单；没有时（老数据 / 直接调用 sync）再回退读数据库。
    private fun loadPlan(context: Context): LoadOutcome {
        val raw = context.getSharedPreferences("event_reminder_plan", Context.MODE_PRIVATE)
            .getString("items", null)
        if (raw != null) {
            try {
                val arr = JSONArray(raw)
                val reminders = mutableListOf<Reminder>()
                var total = 0
                for (i in 0 until arr.length()) {
                    val o = arr.optJSONObject(i) ?: continue
                    total++
                    val mode = o.optString("mode")
                    val time = o.optLong("time")
                    if ((mode == "daily" && time in 0L..1439L) || (mode == "once" && time > 0L)) {
                        reminders.add(Reminder(o.optLong("id"), o.optString("name"), mode, time))
                    }
                }
                return LoadOutcome(reminders, "plan", true, total, "")
            } catch (e: Exception) {
                Log.w("EventReminders", "Bad reminder plan", e)
            }
        }
        return load(context)
    }

    /// 同步并回传诊断：读到几条提醒、下次闹钟排在何时、数据库是否读得到。
    fun syncReport(context: Context, done: (Map<String, Any?>) -> Unit) {
        worker.execute {
            try {
                val outcome = reconcile(context)
                done(report(context, outcome))
            } catch (e: Exception) {
                Log.w("EventReminders", "Could not update alarms", e)
                val out = HashMap<String, Any?>()
                out["ok"] = false
                out["error"] = e.javaClass.simpleName + ":" + (e.message ?: "")
                out["count"] = 0
                out["routines"] = 0
                out["scheduled"] = 0L
                out["now"] = System.currentTimeMillis()
                done(out)
            }
        }
    }

    private fun report(context: Context, outcome: LoadOutcome): Map<String, Any?> {
        val prefs = context.getSharedPreferences("event_reminder_delivery", Context.MODE_PRIVATE)
        val out = HashMap<String, Any?>()
        out["ok"] = outcome.error.isEmpty()
        out["error"] = outcome.error
        out["dbPath"] = outcome.dbPath
        out["dbExists"] = outcome.dbExists
        out["routines"] = outcome.routines
        out["count"] = outcome.reminders.size
        out["scheduled"] = prefs.getLong("scheduled", 0L)
        out["now"] = System.currentTimeMillis()
        out["exact"] = canScheduleExact(context)
        out["battery"] = batteryIgnored(context)
        out["notifications"] = notificationsAllowed(context)
        out["fullscreen"] = canUseFullScreen(context)
        out["overlay"] = Settings.canDrawOverlays(context)
        out["lastFiredAt"] = prefs.getLong("last_fire", 0L)
        return out
    }

    /// 真实闹钟广播进来时记一笔时间，用来判断「到点到底有没有在后台触发」。
    fun noteAlarmFired(context: Context) {
        try {
            context.applicationContext
                .getSharedPreferences("event_reminder_delivery", Context.MODE_PRIVATE)
                .edit().putLong("last_fire", System.currentTimeMillis()).commit()
        } catch (_: Exception) {
        }
    }

    fun lastFiredAt(context: Context): Long =
        context.getSharedPreferences("event_reminder_delivery", Context.MODE_PRIVATE)
            .getLong("last_fire", 0L)

    fun batteryIgnored(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return true
        return try {
            context.getSystemService(PowerManager::class.java)
                .isIgnoringBatteryOptimizations(context.packageName)
        } catch (_: Exception) {
            false
        }
    }

    private data class LoadOutcome(
        val reminders: List<Reminder>,
        val dbPath: String,
        val dbExists: Boolean,
        val routines: Int,
        val error: String
    )

    private fun load(context: Context): LoadOutcome {
        val candidates = listOf(
            File(PathUtils.getDataDirectory(context), "daily_tracker.db"),
            File(context.getDatabasePath("daily_tracker.db").path),
            File(File(PathUtils.getDataDirectory(context)).parentFile, "databases/daily_tracker.db"),
            File(context.filesDir, "daily_tracker.db")
        )
        for (f in candidates) {
            if (f.isFile) return readDb(f.path)
        }
        return LoadOutcome(emptyList(), candidates.first().path, false, 0, "db-missing")
    }

    private fun readDb(path: String): LoadOutcome {
        var db: SQLiteDatabase? = null
        var lastError = ""
        // 先用只读打开；个别 ROM 对 WAL 库的只读连接会失败，退回读写方式。
        for (flags in intArrayOf(SQLiteDatabase.OPEN_READONLY, SQLiteDatabase.OPEN_READWRITE)) {
            try {
                db = SQLiteDatabase.openDatabase(path, null, flags)
                break
            } catch (e: Exception) {
                lastError = e.javaClass.simpleName
            }
        }
        val opened = db
        if (opened == null) {
            return LoadOutcome(emptyList(), path, true, 0, "open-failed:" + lastError)
        }
        try {
            // An upgrade broadcast can run before Flutter migrates an older database.
            val names = mutableSetOf<String>()
            opened.rawQuery("PRAGMA table_info(routines)", null).use { columns ->
                while (columns.moveToNext()) names.add(columns.getString(1))
            }
            if (!names.containsAll(listOf("reminder_mode", "reminder_time"))) {
                return LoadOutcome(emptyList(), path, true, 0, "columns-missing")
            }
            var total = 0
            opened.rawQuery("SELECT COUNT(*) FROM routines", null).use { c ->
                if (c.moveToFirst()) total = c.getInt(0)
            }
            val reminders = mutableListOf<Reminder>()
            opened.rawQuery(
                "SELECT id, name, reminder_mode, reminder_time FROM routines WHERE enabled = 1", null
            ).use { cursor ->
                while (cursor.moveToNext()) {
                    val mode = cursor.getString(2) ?: ""
                    val time = cursor.getLong(3)
                    if ((mode == "daily" && time in 0L..1439L) || (mode == "once" && time > 0L)) {
                        reminders.add(Reminder(cursor.getLong(0), cursor.getString(1) ?: "", mode, time))
                    }
                }
            }
            return LoadOutcome(reminders, path, true, total, "")
        } catch (e: Exception) {
            return LoadOutcome(emptyList(), path, true, 0, "query-failed:" + e.javaClass.simpleName)
        } finally {
            try {
                opened.close()
            } catch (_: Exception) {
            }
        }
    }

    private fun reconcile(context: Context): LoadOutcome {
        val outcome = loadPlan(context)
        val reminders = outcome.reminders
        val alarm = context.getSystemService(AlarmManager::class.java)
        val manager = context.getSystemService(NotificationManager::class.java)
        val prefs = context.getSharedPreferences("event_reminder_delivery", Context.MODE_PRIVATE)
        val enabledTags = reminders.mapTo(mutableSetOf()) { "event:${it.id}" }
        for (notification in manager.activeNotifications) {
            val tag = notification.tag ?: continue
            if (tag.startsWith("event:") && tag !in enabledTags) manager.cancel(tag, 0)
        }

        val now = System.currentTimeMillis()
        // 到点窗口：允许系统提前 1.5 秒唤醒；错过的话（被系统冻结 / 刚开机）10 分钟内补发一次。
        val slack = 1500L
        val late = 10 * 60_000L
        val until = now + slack
        val floor = now - late
        val edits = prefs.edit()
        for (reminder in reminders) {
            val tag = "event:${reminder.id}"
            val key = "$tag:${reminder.mode}:${reminder.time}"
            val due = reminder.latest(until)
            // Reopening the app or receiving BOOT_COMPLETED must not deliver the same slot twice.
            if (due in floor..until && prefs.getLong(key, 0) < due) {
                deliver(context, manager, reminder)
                edits.putLong(key, due)
            }
        }
        val next = reminders.mapNotNull { r -> r.next(now)?.let { r to it } }.minByOrNull { it.second }
        val operation = PendingIntent.getBroadcast(
            context, 0, Intent(context, EventReminderReceiver::class.java).setAction(ALARM),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        if (next == null) {
            alarm.cancel(operation)
            alarm.cancel(eventOpen(context, 0L))
            edits.remove("scheduled")
        } else {
            val show = eventShow(context, next.first)
            // 双通道：广播负责振动 / 通知 / 重排，Activity 闹钟直接打开对应页面。
            scheduleAt(context, alarm, next.second, operation, show)
            scheduleAt(context, alarm, next.second, eventOpen(context, next.first.id), show)
            edits.putLong("scheduled", next.second)
        }
        edits.commit()
        return outcome
    }

    private fun deliver(context: Context, manager: NotificationManager, reminder: Reminder) {
        createChannel(context)
        val tag = "event:${reminder.id}"
        val open = Intent(context, MainActivity::class.java)
            .setAction(OPEN)
            .setData(Uri.parse("dailytracker://event-reminder/${reminder.id}"))
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or
                Intent.FLAG_ACTIVITY_CLEAR_TOP or
                Intent.FLAG_ACTIVITY_SINGLE_TOP)
            .putExtra(EVENT_ID, reminder.id)
        val req = 1000 + (reminder.id % 40000).toInt() * 2
        val content = PendingIntent.getActivity(
            context, req, open, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            balOptions()
        )
        val full = PendingIntent.getActivity(
            context, req + 1, Intent(open), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            balOptions()
        )
        // Activity 闹钟可能已先把 App 打开，这时不再重复弹通知 / 拉起页面。
        if (notificationsAllowed(context) && !appForeground) {
            manager.notify(tag, 0, builder(context)
                .setSmallIcon(android.R.drawable.ic_popup_reminder)
                .setContentTitle(reminder.name)
                .setContentText("到时间了，正在为你打开")
                .setCategory(Notification.CATEGORY_ALARM)
                .setVisibility(Notification.VISIBILITY_PRIVATE)
                .setAutoCancel(true)
                .setContentIntent(content)
                .setFullScreenIntent(full, true)
                .build())
        }
        AlarmRinger.start(context)
        if (!appForeground) launchReminder(context, open)
    }

    private fun launchReminder(context: Context, open: Intent) {
        main.post {
            try {
                context.startActivity(Intent(open).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            } catch (e: Exception) {
                Log.w("EventReminders", "Could not open app directly", e)
            }
        }
    }

    fun clearNotification(context: Context, tag: String) {
        try {
            context.getSystemService(NotificationManager::class.java).cancel(tag, 0)
        } catch (_: Exception) {
        }
    }

    private fun stepPending(context: Context): PendingIntent = PendingIntent.getBroadcast(
        context, STEP_REQ,
        Intent(context, EventReminderReceiver::class.java).setAction(STEP_TIMER_ALARM),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
    )

    /// 步骤计时到点：把倒计时交给系统闹钟，App 退到后台、锁屏、进程被杀也照响。
    fun startStepTimer(context: Context, endAt: Long, step: String, routine: String,
                       routineId: Long, stepIndex: Int, quick: Boolean): Boolean {
        if (endAt <= 0) return false
        return try {
            createChannel(context)
            context.getSystemService(NotificationManager::class.java).cancel(STEP_TAG, 0)
            context.getSharedPreferences(STEP_PREFS, Context.MODE_PRIVATE).edit()
                .putLong("end_at", endAt)
                .putString("step", step)
                .putString("routine", routine)
                .putLong("routine_id", routineId)
                .putInt("step_index", stepIndex)
                .putBoolean("quick", quick)
                .commit()
            val alarm = context.getSystemService(AlarmManager::class.java)
            val show = stepShow(context, routineId, stepIndex, quick)
            scheduleAt(context, alarm, endAt, stepPending(context), show)
            scheduleAt(context, alarm, endAt, stepOpen(context, routineId, stepIndex, quick), show)
            true
        } catch (e: Exception) {
            Log.w("EventReminders", "Could not schedule step timer", e)
            false
        }
    }

    /// 撤掉系统闹钟和通知，同时停掉正在震动的提醒（用户明确了结 / 离开页面时用）。
    fun cancelStepTimer(context: Context) {
        dismissStepTimer(context)
        AlarmRinger.stop()
    }

    /// 只撤掉系统闹钟和通知，不打断正在震动的提醒（App 到点回到前台后，震动继续到用户点「知道了」）。
    fun dismissStepTimer(context: Context) {
        try {
            val alarm = context.getSystemService(AlarmManager::class.java)
            alarm.cancel(stepPending(context))
            alarm.cancel(stepOpen(context, 0L, 0, false))
            context.getSharedPreferences(STEP_PREFS, Context.MODE_PRIVATE).edit().clear().apply()
            context.getSystemService(NotificationManager::class.java).cancel(STEP_TAG, 0)
        } catch (e: Exception) {
            Log.w("EventReminders", "Could not cancel step timer", e)
        }
    }

    fun stopRing() {
        AlarmRinger.stop()
    }

    fun ringNow(context: Context): Boolean = AlarmRinger.start(context)

    fun stepTimerFired(context: Context, done: () -> Unit) {
        worker.execute {
            try {
                val prefs = context.getSharedPreferences(STEP_PREFS, Context.MODE_PRIVATE)
                val endAt = prefs.getLong("end_at", 0)
                val step = prefs.getString("step", "") ?: ""
                val routine = prefs.getString("routine", "") ?: ""
                val routineId = prefs.getLong("routine_id", 0)
                val stepIndex = prefs.getInt("step_index", 0)
                val quick = prefs.getBoolean("quick", false)
                prefs.edit().clear().apply()
                if (endAt > 0) {
                    if (appForeground) {
                        // 人就在 App 里：只负责开始震动，提示条由页面自己弹，不重复通知 / 拉页。
                        AlarmRinger.start(context)
                    } else {
                        showStepTimer(context, context.getSystemService(NotificationManager::class.java),
                            step, routine, routineId, stepIndex, quick)
                    }
                }
            } catch (e: Exception) {
                Log.w("EventReminders", "Could not show step timer", e)
            } finally {
                done()
            }
        }
    }

    /// 重启手机 / 改时间 / 重装后，如果步骤计时还没到点，把系统闹钟补回去。
    fun restoreStepTimer(context: Context) {
        try {
            val prefs = context.getSharedPreferences(STEP_PREFS, Context.MODE_PRIVATE)
            val endAt = prefs.getLong("end_at", 0)
            if (endAt <= 0) return
            if (endAt <= System.currentTimeMillis()) {
                prefs.edit().clear().apply()
                return
            }
            val alarm = context.getSystemService(AlarmManager::class.java)
            val routineId = prefs.getLong("routine_id", 0)
            val stepIndex = prefs.getInt("step_index", 0)
            val quick = prefs.getBoolean("quick", false)
            val show = stepShow(context, routineId, stepIndex, quick)
            scheduleAt(context, alarm, endAt, stepPending(context), show)
            scheduleAt(context, alarm, endAt, stepOpen(context, routineId, stepIndex, quick), show)
        } catch (e: Exception) {
            Log.w("EventReminders", "Could not restore step timer", e)
        }
    }

    private fun showStepTimer(context: Context, manager: NotificationManager, step: String,
                              routine: String, routineId: Long, stepIndex: Int, quick: Boolean) {
        createChannel(context)
        val open = Intent(context, MainActivity::class.java)
            .setAction(STEP_OPEN)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or
                Intent.FLAG_ACTIVITY_CLEAR_TOP or
                Intent.FLAG_ACTIVITY_SINGLE_TOP)
            .putExtra(ROUTINE_ID, routineId)
            .putExtra(STEP_INDEX, stepIndex)
            .putExtra(STEP_QUICK, quick)
        val content = PendingIntent.getActivity(
            context, 3, open, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            balOptions()
        )
        val full = PendingIntent.getActivity(
            context, 4, Intent(open), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            balOptions()
        )
        val title = if (step.trim().isEmpty()) "时间到" else "时间到：${step.trim()}"
        val text = if (routine.trim().isEmpty()) "步骤计时结束，正在为你打开"
        else "${routine.trim()} · 步骤计时结束"
        if (notificationsAllowed(context)) {
            manager.notify(STEP_TAG, 0, builder(context)
                .setSmallIcon(android.R.drawable.ic_popup_reminder)
                .setContentTitle(title)
                .setContentText(text)
                .setCategory(Notification.CATEGORY_ALARM)
                .setVisibility(Notification.VISIBILITY_PRIVATE)
                .setAutoCancel(true)
                .setContentIntent(content)
                .setFullScreenIntent(full, true)
                .build())
        }
        AlarmRinger.start(context)
        launchReminder(context, open)
    }
}
