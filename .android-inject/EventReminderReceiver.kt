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
        EventReminders.sync(context.applicationContext) { pending.finish() }
    }
}

object EventReminders {
    const val OPEN = "__PKG__.OPEN_EVENT_REMINDER"
    const val EVENT_ID = "dt_reminder_event_id"
    const val CHANNEL = "event_reminders"
    private const val ALARM = "__PKG__.EVENT_REMINDER_ALARM"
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

    fun notificationsAllowed(context: Context): Boolean {
        val manager = context.getSystemService(NotificationManager::class.java)
        return manager.areNotificationsEnabled() &&
            (Build.VERSION.SDK_INT < Build.VERSION_CODES.O ||
                manager.getNotificationChannel(CHANNEL)?.importance != NotificationManager.IMPORTANCE_NONE)
    }

    fun createChannel(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val channel = NotificationChannel(CHANNEL, "事件提醒", NotificationManager.IMPORTANCE_HIGH)
        channel.description = "定时事件与一次性事件的执行提醒"
        channel.enableVibration(true)
        context.getSystemService(NotificationManager::class.java).createNotificationChannel(channel)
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
            try {
                if (canScheduleExact(context)) {
                    alarm.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, next, operation)
                } else {
                    alarm.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, next, operation)
                }
            } catch (_: SecurityException) {
                alarm.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, next, operation)
            }
            edits.putLong("scheduled", next)
        }
        edits.commit()
    }

    @Suppress("DEPRECATION")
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
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(context, CHANNEL)
        } else {
            Notification.Builder(context)
                .setPriority(Notification.PRIORITY_HIGH)
                .setDefaults(Notification.DEFAULT_ALL)
        }
        manager.notify(tag, 0, builder
            .setSmallIcon(android.R.drawable.ic_popup_reminder)
            .setContentTitle(reminder.name)
            .setContentText("到时间了，点此打开事件")
            .setCategory(Notification.CATEGORY_REMINDER)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setAutoCancel(true)
            .setContentIntent(content)
            .build())
    }
}
