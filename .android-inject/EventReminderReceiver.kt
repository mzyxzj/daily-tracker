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
import android.media.RingtoneManager
import android.net.Uri
import android.os.Build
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

object EventReminders {
    const val OPEN = "__PKG__.OPEN_EVENT_REMINDER"
    const val EVENT_ID = "dt_reminder_event_id"
    const val CHANNEL = "event_alarms"
    private const val ALARM = "__PKG__.EVENT_REMINDER_ALARM"
    const val STEP_TIMER_ALARM = "__PKG__.STEP_TIMER_ALARM"
    const val STEP_OPEN = "__PKG__.OPEN_STEP_TIMER"
    private const val STEP_PREFS = "step_timer_state"
    private const val STEP_TAG = "step_timer"
    private const val STEP_REQ = 7001
    private val worker = Executors.newSingleThreadExecutor()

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

    private fun alarmSound(): Uri? =
        RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM)
            ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)

    private fun alarmAttrs(): AudioAttributes = AudioAttributes.Builder()
        .setUsage(AudioAttributes.USAGE_ALARM)
        .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
        .build()

    fun createChannel(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = context.getSystemService(NotificationManager::class.java)
        if (manager.getNotificationChannel(CHANNEL) != null) return
        val channel = NotificationChannel(CHANNEL, "事件闹钟提醒", NotificationManager.IMPORTANCE_HIGH)
        channel.description = "定时事件、一次性事件与步骤计时的响铃提醒"
        channel.enableVibration(true)
        channel.vibrationPattern = longArrayOf(0, 600, 350, 600, 350, 900)
        channel.lockscreenVisibility = Notification.VISIBILITY_PRIVATE
        val sound = alarmSound()
        if (sound != null) channel.setSound(sound, alarmAttrs())
        manager.createNotificationChannel(channel)
    }

    @Suppress("DEPRECATION")
    private fun builder(context: Context): Notification.Builder {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            return Notification.Builder(context, CHANNEL)
        }
        val b = Notification.Builder(context)
            .setPriority(Notification.PRIORITY_MAX)
            .setDefaults(Notification.DEFAULT_ALL)
        val sound = alarmSound()
        if (sound != null) b.setSound(sound, alarmAttrs())
        return b
    }

    private fun scheduleAt(context: Context, alarm: AlarmManager, at: Long, operation: PendingIntent) {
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
        val edits = prefs.edit()
        if (scheduled <= now) {
            for (reminder in reminders) {
                val due = reminder.latest(now)
                val tag = "event:${reminder.id}"
                val key = "$tag:${reminder.mode}:${reminder.time}"
                // Reopening the app or receiving BOOT_COMPLETED must not deliver the same slot twice.
                if (due in scheduled..now && prefs.getLong(key, 0) < due) {
                    if (notificationsAllowed(context)) show(context, manager, reminder, tag)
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

    private fun show(context: Context, manager: NotificationManager, reminder: Reminder, tag: String) {
        createChannel(context)
        val open = Intent(context, MainActivity::class.java)
            .setAction(OPEN)
            .setData(Uri.parse("dailytracker://event-reminder/${reminder.id}"))
            .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            .putExtra(EVENT_ID, reminder.id)
        val content = PendingIntent.getActivity(
            context, 0, open, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        val full = PendingIntent.getActivity(
            context, 1, Intent(open), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        manager.notify(tag, 0, builder(context)
            .setSmallIcon(android.R.drawable.ic_popup_reminder)
            .setContentTitle(reminder.name)
            .setContentText("到时间了，点此开始执行")
            .setCategory(Notification.CATEGORY_ALARM)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setAutoCancel(true)
            .setContentIntent(content)
            .setFullScreenIntent(full, true)
            .build())
    }

    private fun stepPending(context: Context): PendingIntent = PendingIntent.getBroadcast(
        context, STEP_REQ,
        Intent(context, EventReminderReceiver::class.java).setAction(STEP_TIMER_ALARM),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
    )

    /// 步骤计时到点：把倒计时交给系统闹钟，App 退到后台、锁屏、进程被杀也照响。
    fun startStepTimer(context: Context, endAt: Long, step: String, routine: String): Boolean {
        if (endAt <= 0) return false
        return try {
            createChannel(context)
            context.getSystemService(NotificationManager::class.java).cancel(STEP_TAG, 0)
            context.getSharedPreferences(STEP_PREFS, Context.MODE_PRIVATE).edit()
                .putLong("end_at", endAt)
                .putString("step", step)
                .putString("routine", routine)
                .commit()
            val alarm = context.getSystemService(AlarmManager::class.java)
            scheduleAt(context, alarm, endAt, stepPending(context))
            true
        } catch (e: Exception) {
            Log.w("EventReminders", "Could not schedule step timer", e)
            false
        }
    }

    fun cancelStepTimer(context: Context) {
        try {
            val alarm = context.getSystemService(AlarmManager::class.java)
            alarm.cancel(stepPending(context))
            context.getSharedPreferences(STEP_PREFS, Context.MODE_PRIVATE).edit().clear().apply()
            context.getSystemService(NotificationManager::class.java).cancel(STEP_TAG, 0)
        } catch (e: Exception) {
            Log.w("EventReminders", "Could not cancel step timer", e)
        }
    }

    fun stepTimerFired(context: Context, done: () -> Unit) {
        worker.execute {
            try {
                val prefs = context.getSharedPreferences(STEP_PREFS, Context.MODE_PRIVATE)
                val endAt = prefs.getLong("end_at", 0)
                val step = prefs.getString("step", "") ?: ""
                val routine = prefs.getString("routine", "") ?: ""
                prefs.edit().clear().apply()
                if (endAt > 0 && notificationsAllowed(context)) {
                    showStepTimer(context, context.getSystemService(NotificationManager::class.java), step, routine)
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

    private fun showStepTimer(context: Context, manager: NotificationManager, step: String, routine: String) {
        createChannel(context)
        val open = Intent(context, MainActivity::class.java)
            .setAction(STEP_OPEN)
            .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        val content = PendingIntent.getActivity(
            context, 3, open, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        val full = PendingIntent.getActivity(
            context, 4, Intent(open), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        val title = if (step.trim().isEmpty()) "时间到" else "时间到：${step.trim()}"
        val text = if (routine.trim().isEmpty()) "步骤计时结束，点此回到 App"
        else "${routine.trim()} · 步骤计时结束"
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
}
