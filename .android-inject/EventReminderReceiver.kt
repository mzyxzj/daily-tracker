package __PKG__

import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.VibrationAttributes
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.util.Log

/**
 * 原生提醒只服务一件事：**步骤计时**。
 *
 * 事件级的「到点提醒」已在 V6.24.11 移除（到点打开确认页在国产 ROM 上不可靠，
 * 而且用户不需要定时事件）。这里保留的是执行页里某一步设了秒数后的「开始计时」：
 *   - 到点持续振动（AlarmRinger）；
 *   - App 在后台 / 锁屏 / 进程被收掉时，把 App 拉回来并落到那一步。
 *
 * 链路（V6.24.4 验证过在同款手机上可用，V6.24.12 回到它并加强）：
 *   1. 前台服务 StepTimerService：计时期间把进程钉在「正在运行」，防 ColorOS 应用速冻；
 *      它自己每秒判一次到点，到点走 stepTimerFired（振动 + 通知 + 拉起执行页）。
 *   2. 系统闹钟（AlarmManager.setAlarmClock）只留一个**广播**闹钟做保险：
 *      万一前台服务被系统杀掉，到点仍由系统唤起 EventReminderReceiver → 同样走 stepTimerFired。
 *
 * 注意：不要再给 setAlarmClock 加第二个 Activity 类型的 operation（V6.24.9 干过）。
 * 同一时间被设两次 alarm clock 后，广播那路就收不到了，表现就是「到点没振动、
 * 打开 App 后才补响」——V6.24.11 的故障就出在这里。
 */
class EventReminderReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val pending = goAsync()
        val app = context.applicationContext
        if (intent.action == EventReminders.STEP_TIMER_ALARM) {
            EventReminders.stepTimerFired(app) { pending.finish() }
            return
        }
        // 重启 / 改时间 / 重装后把还没到点的步骤计时补排回去。
        val restore = intent.action == Intent.ACTION_BOOT_COMPLETED ||
            intent.action == Intent.ACTION_MY_PACKAGE_REPLACED ||
            intent.action == Intent.ACTION_TIME_CHANGED ||
            intent.action == Intent.ACTION_TIMEZONE_CHANGED ||
            intent.action == "android.app.action.SCHEDULE_EXACT_ALARM_PERMISSION_STATE_CHANGED"
        if (restore) EventReminders.restoreStepTimer(app)
        pending.finish()
    }
}

/**
 * 只震动，不出声。
 *
 * 铃声在办公室里太吵，所以到点提醒统一改成持续震动：按接近闹钟的长节奏波形循环，
 * 直到用户处理提醒或 60 秒后自动停。用 USAGE_ALARM 的震动属性，跟随系统「闹钟」震动设置。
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
    const val ROUTINE_ID = "dt_reminder_routine_id"
    const val RUN_ID = "dt_reminder_run_id"
    const val STEP_INDEX = "dt_reminder_step_index"
    const val STEP_QUICK = "dt_reminder_step_quick"
    const val CHANNEL = "event_alarms_v3"
    const val STEP_TIMER_ALARM = "__PKG__.STEP_TIMER_ALARM"
    const val STEP_OPEN = "__PKG__.OPEN_STEP_TIMER"
    const val STEP_TAG = "step_timer"
    private const val STEP_PREFS = "step_timer_state"
    private const val STEP_REQ = 7001
    private val main = Handler(Looper.getMainLooper())

    /// App 是否在前台。计时到点时若人在 App 里，让页内自己提示，不再弹通知 / 重复拉起。
    @Volatile
    var appForeground = false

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
        val channel = NotificationChannel(CHANNEL, "到点提醒", NotificationManager.IMPORTANCE_HIGH)
        channel.description = "步骤计时的到点振动提醒"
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
    /// - Doze 下也会准时唤醒设备，状态栏显示闹钟图标；
    /// - 万一系统拒绝，再退回原有的精确 / 非精确闹钟。
    ///
    /// show 只是「点状态栏闹钟图标查看这条闹钟」的入口，不会在到点启动页面；
    /// 用最普通的 MainActivity，不带 STEP_OPEN——避免用户点状态栏图标时误跳页面。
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

    fun batteryIgnored(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return true
        return try {
            context.getSystemService(PowerManager::class.java)
                .isIgnoringBatteryOptimizations(context.packageName)
        } catch (_: Exception) {
            false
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

    /// 记录上一次排步骤闹钟失败的原因（成功时清空）。
    private fun noteStepTimerError(context: Context, reason: String) {
        try {
            context.getSharedPreferences(STEP_PREFS, Context.MODE_PRIVATE)
                .edit().putString("last_error", reason).apply()
        } catch (_: Exception) {
        }
    }

    fun lastStepTimerError(context: Context): String =
        try {
            context.getSharedPreferences(STEP_PREFS, Context.MODE_PRIVATE)
                .getString("last_error", "") ?: ""
        } catch (_: Exception) {
            ""
        }

    /// 步骤计时到点：前台服务 + 系统闹钟双保险，App 退到后台、锁屏、进程被杀也照响。
    fun startStepTimer(context: Context, endAt: Long, step: String, routine: String,
                       routineId: Long, stepIndex: Int, quick: Boolean,
                       runId: Long = 0L): Boolean {
        if (endAt <= 0) {
            noteStepTimerError(context, "无效的结束时间")
            return false
        }
        return try {
            createChannel(context)
            context.getSystemService(NotificationManager::class.java).cancel(STEP_TAG, 0)
            context.getSharedPreferences(STEP_PREFS, Context.MODE_PRIVATE).edit()
                .putLong("end_at", endAt)
                .putString("step", step)
                .putString("routine", routine)
                .putLong("routine_id", routineId)
                .putLong("run_id", runId)
                .putInt("step_index", stepIndex)
                .putBoolean("quick", quick)
                .commit()
            val alarm = context.getSystemService(AlarmManager::class.java)
            // 只排一个广播闹钟（V6.24.4 验证过的形态），不要叠加 Activity 闹钟。
            scheduleAt(context, alarm, endAt, stepPending(context))
            // 前台服务让进程在计时期间不被 ColorOS 速冻，并且自己到点触发。
            StepTimerService.start(context)
            noteStepTimerError(context, "")
            true
        } catch (e: Exception) {
            Log.w("EventReminders", "Could not schedule step timer", e)
            noteStepTimerError(context, e.javaClass.simpleName + ": " + (e.message ?: ""))
            false
        }
    }

    /// 撤掉系统闹钟和通知，同时停掉正在震动的提醒（用户明确了结 / 离开页面时用）。
    fun cancelStepTimer(context: Context) {
        dismissStepTimer(context)
        AlarmRinger.stop()
    }

    /// 只撤掉系统闹钟和通知，不打断正在震动的提醒（App 到点回到前台后，震动继续到用户点「了解了」）。
    fun dismissStepTimer(context: Context) {
        try {
            val alarm = context.getSystemService(AlarmManager::class.java)
            alarm.cancel(stepPending(context))
            context.getSharedPreferences(STEP_PREFS, Context.MODE_PRIVATE).edit().clear().apply()
            context.getSystemService(NotificationManager::class.java).cancel(STEP_TAG, 0)
            StepTimerService.stop(context)
        } catch (e: Exception) {
            Log.w("EventReminders", "Could not cancel step timer", e)
        }
    }

    fun stopRing() {
        AlarmRinger.stop()
    }

    fun ringNow(context: Context): Boolean = AlarmRinger.start(context)

    fun stepTimerFired(context: Context, done: () -> Unit) {
        try {
            val prefs = context.getSharedPreferences(STEP_PREFS, Context.MODE_PRIVATE)
            val endAt = prefs.getLong("end_at", 0)
            val step = prefs.getString("step", "") ?: ""
            val routine = prefs.getString("routine", "") ?: ""
            val routineId = prefs.getLong("routine_id", 0)
            val runId = prefs.getLong("run_id", 0)
            val stepIndex = prefs.getInt("step_index", 0)
            val quick = prefs.getBoolean("quick", false)
            prefs.edit().clear().apply()
            // 到点后前台服务就没用了（通知也换成「时间到」那条），直接收掉。
            StepTimerService.stop(context)
            if (endAt > 0) {
                if (appForeground) {
                    // 人就在 App 里：只负责开始震动，提示条由页面自己弹，不重复通知 / 拉页。
                    AlarmRinger.start(context)
                } else {
                    showStepTimer(context, context.getSystemService(NotificationManager::class.java),
                        step, routine, routineId, runId, stepIndex, quick)
                }
            }
        } catch (e: Exception) {
            Log.w("EventReminders", "Could not show step timer", e)
        } finally {
            done()
        }
    }

    /// 重启手机 / 改时间 / 重装后，如果步骤计时还没到点，把系统闹钟和前台服务补回去。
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
            StepTimerService.start(context)
        } catch (e: Exception) {
            Log.w("EventReminders", "Could not restore step timer", e)
        }
    }

    private fun showStepTimer(context: Context, manager: NotificationManager, step: String,
                              routine: String, routineId: Long, runId: Long,
                              stepIndex: Int, quick: Boolean) {
        createChannel(context)
        val open = Intent(context, MainActivity::class.java)
            .setAction(STEP_OPEN)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or
                Intent.FLAG_ACTIVITY_CLEAR_TOP or
                Intent.FLAG_ACTIVITY_SINGLE_TOP)
            .putExtra(ROUTINE_ID, routineId)
            .putExtra(RUN_ID, runId)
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

    private fun launchReminder(context: Context, open: Intent) {
        main.post {
            try {
                context.startActivity(Intent(open).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            } catch (e: Exception) {
                Log.w("EventReminders", "Could not open app directly", e)
            }
        }
    }
}
