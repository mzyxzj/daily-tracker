package __PKG__

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.util.Log

/**
 * 步骤计时期间的前台服务——**这才是到点能响、能跳回来的关键**。
 *
 * 之前几版的思路是「让系统闹钟到点叫醒 App」：
 *   广播 PendingIntent / Activity PendingIntent / setAlarmClock 全用上了，
 *   但一加 ColorOS 在 App 退到后台后会「速冻」进程（应用速冻），
 *   被冻结的进程收不到闹钟广播，Dart 的 250ms 倒计时也一起停摆。
 *   结果就是到点毫无反应，只有人手动点开 App 时才补响——也就是用户看到的
 *   「振动只有在打开页面后才出现」。
 *
 * 换思路：**计时期间根本不让它被冻**。
 *   - 前台服务 + 常驻通知，系统把本 App 当「正在运行」，不进速冻名单；
 *   - 服务自己每秒判定一次到点（持 Partial WakeLock，熄屏也照走），
 *     到点沿用 EventReminders.stepTimerFired：振动 + 通知 + 拉起执行页；
 *   - 系统闹钟（AlarmManager）照旧保留，作为服务被杀的第三重保险。
 *
 * 通知是低优先级、静音、不振动，只显示「还剩几分几秒」，和计时 App 一样。
 */
class StepTimerService : Service() {
    private val main = Handler(Looper.getMainLooper())
    private var wake: PowerManager.WakeLock? = null
    private var prefs: SharedPreferences? = null
    private var shownText = ""

    private val ticker = object : Runnable {
        override fun run() {
            val p = prefs ?: return
            val endAt = p.getLong("end_at", 0L)
            if (endAt <= 0L) {
                // 计时已被撤销（用户停了计时 / 已处理过）。
                stopSelf()
                return
            }
            val left = endAt - System.currentTimeMillis()
            if (left <= 0L) {
                // 到点：与系统闹钟走同一条逻辑（stepTimerFired 里会先清状态，谁先到算谁的）。
                EventReminders.stepTimerFired(applicationContext) { }
                stopSelf()
                return
            }
            updateNotification(left)
            main.postDelayed(this, 500L)
        }
    }

    override fun onCreate() {
        super.onCreate()
        prefs = applicationContext
            .getSharedPreferences("step_timer_state", Context.MODE_PRIVATE)
        createChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val p = prefs ?: return START_NOT_STICKY
        val endAt = p.getLong("end_at", 0L)
        if (endAt <= System.currentTimeMillis()) {
            stopSelf()
            return START_NOT_STICKY
        }
        try {
            startForeground(ONGOING_ID, build(endAt - System.currentTimeMillis()))
        } catch (e: Exception) {
            // 前台服务起不来不该拖垮计时：系统闹钟那条路还在。
            Log.w("EventReminders", "startForeground failed", e)
            stopSelf()
            return START_NOT_STICKY
        }
        holdWake(endAt)
        main.removeCallbacks(ticker)
        main.post(ticker)
        // 被系统杀掉后尽量重建；prefs 已清空时 onStartCommand 会自己 stopSelf。
        return START_STICKY
    }

    override fun onDestroy() {
        main.removeCallbacks(ticker)
        try {
            if (wake?.isHeld == true) wake?.release()
        } catch (_: Exception) {
        }
        wake = null
        try {
            stopForeground(true)
        } catch (_: Exception) {
        }
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    /// 倒计时期间保住 CPU：熄屏后 Doze 会让 Handler 停走，不持锁的话服务自己判不到点。
    /// 超时取「剩余时间 + 1 分钟」，最长 2 小时，避免异常情况下一直占着。
    private fun holdWake(endAt: Long) {
        if (wake?.isHeld == true) return
        try {
            val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
            val ms = (endAt - System.currentTimeMillis()).coerceIn(1_000L, 2 * 3600_000L) + 60_000L
            wake = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "dt:step-timer").apply {
                setReferenceCounted(false)
                acquire(ms)
            }
        } catch (e: Exception) {
            Log.w("EventReminders", "Could not hold timer wake lock", e)
        }
    }

    private fun clock(leftMs: Long): String {
        val s = ((leftMs + 999) / 1000).coerceAtLeast(0)
        val m = s / 60
        val r = s % 60
        return if (m > 0) "$m:${r.toString().padStart(2, '0')}" else "$r 秒"
    }

    private fun updateNotification(left: Long) {
        val p = prefs ?: return
        val step = (p.getString("step", "") ?: "").trim()
        val text = if (step.isEmpty()) "还剩 ${clock(left)}" else "还剩 ${clock(left)} · $step"
        if (text == shownText) return
        shownText = text
        try {
            getSystemService(NotificationManager::class.java)
                .notify(ONGOING_ID, build(left))
        } catch (_: Exception) {
        }
    }

    private fun createChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(NotificationManager::class.java)
        if (manager.getNotificationChannel(CHANNEL_ONGOING) != null) return
        val channel = NotificationChannel(CHANNEL_ONGOING, "步骤计时中",
            NotificationManager.IMPORTANCE_LOW)
        channel.description = "计时期间显示剩余时间；到点会振动并回到那一步"
        channel.setSound(null, null)
        channel.enableVibration(false)
        channel.setShowBadge(false)
        manager.createNotificationChannel(channel)
    }

    @Suppress("DEPRECATION")
    private fun build(left: Long): Notification {
        val p = prefs
        val routineId = p?.getLong("routine_id", 0L) ?: 0L
        val runId = p?.getLong("run_id", 0L) ?: 0L
        val stepIndex = p?.getInt("step_index", 0) ?: 0
        val quick = p?.getBoolean("quick", false) ?: false
        val step = (p?.getString("step", "") ?: "").trim()
        val open = Intent(applicationContext, MainActivity::class.java)
            .setAction(EventReminders.STEP_OPEN)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or
                Intent.FLAG_ACTIVITY_CLEAR_TOP or
                Intent.FLAG_ACTIVITY_SINGLE_TOP)
            .putExtra(EventReminders.ROUTINE_ID, routineId)
            .putExtra(EventReminders.RUN_ID, runId)
            .putExtra(EventReminders.STEP_INDEX, stepIndex)
            .putExtra(EventReminders.STEP_QUICK, quick)
        val content = PendingIntent.getActivity(
            applicationContext, 9201, open,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)

        val text = if (step.isEmpty()) "还剩 ${clock(left)}" else "还剩 ${clock(left)} · $step"
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(applicationContext, CHANNEL_ONGOING)
        } else {
            Notification.Builder(applicationContext).setPriority(Notification.PRIORITY_LOW)
        }
        return builder
            .setSmallIcon(android.R.drawable.ic_popup_reminder)
            .setContentTitle("步骤计时中")
            .setContentText(text)
            .setContentIntent(content)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .setCategory(Notification.CATEGORY_STOPWATCH)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .build()
    }

    companion object {
        const val CHANNEL_ONGOING = "step_timer_ongoing"
        const val ONGOING_ID = 7002
        private const val TAG = "StepTimerService"

        /// 计时开始 / 恢复时把服务拉起来（必须在前台调用；后台启动会被 Android 12+ 拒绝）。
        fun start(context: Context) {
            val app = context.applicationContext
            try {
                val i = Intent(app, StepTimerService::class.java)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    app.startForegroundService(i)
                } else {
                    app.startService(i)
                }
            } catch (e: Exception) {
                // 起不来还有系统闹钟兜底，不打断计时。
                Log.w(TAG, "Could not start step timer service", e)
            }
        }

        fun stop(context: Context) {
            val app = context.applicationContext
            try {
                app.stopService(Intent(app, StepTimerService::class.java))
            } catch (_: Exception) {
            }
        }
    }
}
