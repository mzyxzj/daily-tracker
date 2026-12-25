package __PKG__

import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.database.sqlite.SQLiteDatabase
import android.media.AudioAttributes
import android.media.MediaPlayer
import android.media.RingtoneManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.util.Log
import io.flutter.util.PathUtils
import java.io.File
import java.util.Calendar
import java.util.concurrent.Executors

class EventReminderReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val pending = goAsync()
        val app = context.applicationContext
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
 * 响铃 + 震动。
 *
 * 不用通知通道的提示音：通道声音在 Android 8+ 创建后改不了，系统也可能被用户调成静音；
 * 这里直接按「闹钟」用途播放内置铃声（USAGE_ALARM，受闹钟音量控制、不受媒体静音影响），
 * 循环到用户处理提醒或 60 秒后自动停，同时按闹钟节奏震动。
 */
object AlarmRinger {
    private val main = Handler(Looper.getMainLooper())
    private var player: MediaPlayer? = null
    private var vibrator: Vibrator? = null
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
        var sound = false
        try {
            val res = app.resources
            val id = res.getIdentifier("dt_alarm", "raw", app.packageName)
            val afd = if (id != 0) res.openRawResourceFd(id) else null
            if (afd != null) {
                val p = MediaPlayer()
                p.setAudioAttributes(AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_ALARM)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                    .build())
                p.setWakeMode(app, PowerManager.PARTIAL_WAKE_LOCK)
                p.setDataSource(afd.fileDescriptor, afd.startOffset, afd.length)
                p.isLooping = true
                p.prepare()
                afd.close()
                p.start()
                player = p
                sound = true
            }
        } catch (e: Exception) {
            Log.w("EventReminders", "Could not play bundled alarm tone", e)
        }
        if (!sound) {
            try {
                val uri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM)
                    ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)
                if (uri != null) {
                    val p = MediaPlayer()
                    p.setAudioAttributes(AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_ALARM)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                        .build())
                    p.setWakeMode(app, PowerManager.PARTIAL_WAKE_LOCK)
                    p.setDataSource(app, uri)
                    p.isLooping = true
                    p.prepare()
                    p.start()
                    player = p
                    sound = true
                }
            } catch (e: Exception) {
                Log.w("EventReminders", "Could not play system alarm tone", e)
            }
        }

        var vibe = false
        try {
            val v = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                app.getSystemService(VibratorManager::class.java).defaultVibrator
            } else {
                @Suppress("DEPRECATION")
                app.getSystemService(Context.VIBRATOR_SERVICE) as Vibrator
            }
            val pattern = longArrayOf(0, 650, 320, 650, 320, 1000)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                v.vibrate(VibrationEffect.createWaveform(pattern, 0))
            } else {
                @Suppress("DEPRECATION")
                v.vibrate(pattern, 0)
            }
            vibrator = v
            vibe = true
        } catch (e: Exception) {
            Log.w("EventReminders", "Could not vibrate alarm", e)
        }

        if (!sound && !vibe) {
            ringing = false
            return false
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
            player?.stop()
        } catch (_: Exception) {
        }
        try {
            player?.release()
        } catch (_: Exception) {
        }
        player = null
        try {
            vibrator?.cancel()
        } catch (_: Exception) {
        }
        vibrator = null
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
    private const val ALARM = "__PKG__.EVENT_REMINDER_ALARM"
    const val STEP_TIMER_ALARM = "__PKG__.STEP_TIMER_ALARM"
    const val STEP_OPEN = "__PKG__.OPEN_STEP_TIMER"
    const val STEP_TAG = "step_timer"
    private const val STEP_PREFS = "step_timer_state"
    private const val STEP_REQ = 7001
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
        channel.description = "定时事件、一次性事件与步骤计时的响铃提醒"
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
    private fun scheduleAt(context: Context, alarm: AlarmManager, at: Long, operation: PendingIntent) {
        try {
            val show = PendingIntent.getActivity(
                context, 9001,
                Intent(context, MainActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or
                        Intent.FLAG_ACTIVITY_SINGLE_TOP),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
            )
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

    fun sync(context: Context, done: (Boolean) -> Unit = {}) {
        worker.execute {
            try {
                reconcile(context)
                done(true)
            } catch (e: Exception) {
                Log.w("EventReminders", "Could not update alarms", e)
                done(false)
            }
        }
    }

    private fun load(context: Context): List<Reminder> {
        val file = File(PathUtils.getDataDirectory(context), "daily_tracker.db")
        if (!file.isFile) return emptyList()
        return SQLiteDatabase.openDatabase(file.path, null, SQLiteDatabase.OPEN_READONLY).use { db ->
            // An upgrade broadcast can run before Flutter migrates an older database.
            db.rawQuery("PRAGMA table_info(routines)", null).use { columns ->
                val names = mutableSetOf<String>()
                while (columns.moveToNext()) names.add(columns.getString(1))
                if (!names.containsAll(listOf("reminder_mode", "reminder_time"))) return emptyList()
            }
            db.rawQuery(
                "SELECT id, name, reminder_mode, reminder_time FROM routines WHERE enabled = 1 " +
                    "AND ((reminder_mode = 'daily' AND reminder_time BETWEEN 0 AND 1439) " +
                    "OR (reminder_mode = 'once' AND reminder_time > 0))", null
            ).use { cursor ->
                val reminders = mutableListOf<Reminder>()
                while (cursor.moveToNext()) {
                    reminders.add(Reminder(cursor.getLong(0), cursor.getString(1),
                        cursor.getString(2), cursor.getLong(3)))
                }
                reminders
            }
        }
    }

    private fun reconcile(context: Context) {
        val reminders = load(context)
        val alarm = context.getSystemService(AlarmManager::class.java)
        val manager = context.getSystemService(NotificationManager::class.java)
        val prefs = context.getSharedPreferences("event_reminder_delivery", Context.MODE_PRIVATE)
        val enabledTags = reminders.mapTo(mutableSetOf()) { "event:${it.id}" }
        for (notification in manager.activeNotifications) {
            val tag = notification.tag ?: continue
            if (tag.startsWith("event:") && tag !in enabledTags) manager.cancel(tag, 0)
        }

        val now = System.currentTimeMillis()
        val scheduled = prefs.getLong("scheduled", Long.MAX_VALUE)
        // 系统闹钟偶尔会提前几百毫秒唤起来；留 1.5 秒的提前量，别因为「还没到点」就空跑一趟。
        val slack = 1500L
        val from = scheduled - slack
        val until = now + slack
        val edits = prefs.edit()
        if (from <= now) {
            for (reminder in reminders) {
                val due = reminder.latest(until)
                val tag = "event:${reminder.id}"
                val key = "$tag:${reminder.mode}:${reminder.time}"
                // Reopening the app or receiving BOOT_COMPLETED must not deliver the same slot twice.
                if (due in from..until && prefs.getLong(key, 0) < due) {
                    deliver(context, manager, reminder)
                    edits.putLong(key, due)
                }
            }
        }
        val next = reminders.mapNotNull { it.next(now) }.minOrNull()
        val operation = PendingIntent.getBroadcast(
            context, 0, Intent(context, EventReminderReceiver::class.java).setAction(ALARM),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        if (next == null) {
            alarm.cancel(operation)
            edits.remove("scheduled")
        } else {
            scheduleAt(context, alarm, next, operation)
            edits.putLong("scheduled", next)
        }
        edits.commit()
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
            context, req, open, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        val full = PendingIntent.getActivity(
            context, req + 1, Intent(open), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        if (notificationsAllowed(context)) {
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
        launchReminder(context, open)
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
            scheduleAt(context, alarm, endAt, stepPending(context))
            true
        } catch (e: Exception) {
            Log.w("EventReminders", "Could not schedule step timer", e)
            false
        }
    }

    /// 撤掉系统闹钟和通知，同时停掉正在响的铃声（用户明确了结 / 离开页面时用）。
    fun cancelStepTimer(context: Context) {
        dismissStepTimer(context)
        AlarmRinger.stop()
    }

    /// 只撤掉系统闹钟和通知，不打断正在响的铃（App 被闹醒回到前台时，铃声继续响到用户点「知道了」）。
    fun dismissStepTimer(context: Context) {
        try {
            val alarm = context.getSystemService(AlarmManager::class.java)
            alarm.cancel(stepPending(context))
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
                        // 人就在 App 里：只负责把铃响起来，提示条由页面自己弹，不重复通知 / 拉页。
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
            scheduleAt(context, alarm, endAt, stepPending(context))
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
            context, 3, open, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        val full = PendingIntent.getActivity(
            context, 4, Intent(open), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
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
