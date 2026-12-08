package __PKG__

// 跳到别的 App 时，把这件事的工具挂一个球在屏幕上。
//
// 为什么不做成一条常驻的：
//   - 常驻要前台服务 + 通知，耗电，还会被 ROM 在后台清掉；
//   - 只在「跳出去这段」出现，回到我们 App 就收，权限和存活问题都小一个量级。
//
// 为什么点工具不回 Flutter 处理：
//   用户点球的时候我们 App 在后台，这会儿把球收起、再拉起 Flutter，
//   为了开一个链接绕一圈，中间还会有一次黑屏。所以 url / app 两类
//   直接在这里用 Intent 打开，只有「跳到内部模块」才需要把 App 拉回前台。

import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.drawable.GradientDrawable
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.WindowManager
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import kotlin.math.abs

object OverlayBubble {

    private var wm: WindowManager? = null
    private var app: Context? = null
    private var ball: View? = null
    private var panel: View? = null
    private var lpBall: WindowManager.LayoutParams? = null
    private var items: List<Array<String>> = emptyList()

    fun canDraw(context: Context): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            Settings.canDrawOverlays(context)
        } else {
            true
        }
    }

    private fun dp(c: Context, v: Int): Int =
        (v * c.resources.displayMetrics.density).toInt()

    private fun windowType(): Int {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
        } else {
            @Suppress("DEPRECATION")
            WindowManager.LayoutParams.TYPE_SYSTEM_ALERT
        }
    }

    /// items 每项是 "kind\u0001title\u0001target"。
    fun show(context: Context, title: String, raw: List<String>): Boolean {
        val a = context.applicationContext
        if (!canDraw(a)) return false
        hide()
        app = a
        items = raw.map { it.split("\u0001").toTypedArray() }
        val manager = a.getSystemService(Context.WINDOW_SERVICE) as WindowManager
        wm = manager

        val size = dp(a, 46)
        val b = TextView(a).apply {
            text = "🧰"
            textSize = 19f
            gravity = Gravity.CENTER
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(0xEE111827.toInt())
                setStroke(dp(a, 1), 0x44FFFFFF)
            }
        }
        val lpb = WindowManager.LayoutParams(
            size, size, windowType(),
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS,
            PixelFormat.TRANSLUCENT
        ).apply {
            gravity = Gravity.TOP or Gravity.START
            x = dp(a, 10)
            y = dp(a, 260)
        }

        var downX = 0f
        var downY = 0f
        var startX = 0
        var startY = 0
        var moved = false
        b.setOnTouchListener { v, e ->
            when (e.action) {
                MotionEvent.ACTION_DOWN -> {
                    downX = e.rawX
                    downY = e.rawY
                    startX = lpb.x
                    startY = lpb.y
                    moved = false
                    true
                }
                MotionEvent.ACTION_MOVE -> {
                    val dx = (e.rawX - downX).toInt()
                    val dy = (e.rawY - downY).toInt()
                    if (abs(dx) > dp(a, 6) || abs(dy) > dp(a, 6)) moved = true
                    lpb.x = startX + dx
                    lpb.y = startY + dy
                    manager.updateViewLayout(v, lpb)
                    true
                }
                MotionEvent.ACTION_UP -> {
                    // 拖过就不算点击，否则想挪位置会一直弹面板。
                    if (!moved) togglePanel()
                    true
                }
                else -> false
            }
        }

        try {
            manager.addView(b, lpb)
        } catch (e: Exception) {
            hide()
            return false
        }
        ball = b
        lpBall = lpb
        return true
    }

    private fun togglePanel() {
        if (panel != null) {
            hidePanel()
            return
        }
        val a = app ?: return
        val manager = wm ?: return
        if (items.isEmpty()) return

        val card = LinearLayout(a).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(a, 6), dp(a, 6), dp(a, 6), dp(a, 6))
            background = GradientDrawable().apply {
                cornerRadius = dp(a, 12).toFloat()
                setColor(0xF21F2937.toInt())
                setStroke(dp(a, 1), 0x33FFFFFF)
            }
        }
        val sc = ScrollView(a)
        sc.addView(card)
        sc.isVerticalScrollBarEnabled = false

        for ((i, it) in items.withIndex()) {
            val label = it.getOrNull(1) ?: ""
            val kind = it.getOrNull(0) ?: ""
            val mark = when (kind) {
                "url" -> "🔗"
                "note" -> "📝"
                "app" -> "📱"
                "image" -> "🖼"
                "go" -> "↪"
                else -> "•"
            }
            val tv = TextView(a).apply {
                text = "$mark  $label"
                textSize = 13f
                setTextColor(Color.parseColor("#E5E7EB"))
                setPadding(dp(a, 10), dp(a, 9), dp(a, 14), dp(a, 9))
                isSingleLine = true
            }
            tv.setOnClickListener {
                openItem(i)
                hidePanel()
            }
            card.addView(tv)
        }

        val w = dp(a, 186)
        val lpp = WindowManager.LayoutParams(
            w, WindowManager.LayoutParams.WRAP_CONTENT, windowType(),
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE,
            PixelFormat.TRANSLUCENT
        ).apply {
            gravity = Gravity.TOP or Gravity.START
            val b = lpBall
            x = ((b?.x ?: dp(a, 10)) + dp(a, 54)).coerceAtLeast(0)
            y = (b?.y ?: dp(a, 260))
        }
        try {
            manager.addView(sc, lpp)
            panel = sc
        } catch (e: Exception) {
            panel = null
        }
    }

    private fun hidePanel() {
        val p = panel ?: return
        try {
            wm?.removeView(p)
        } catch (e: Exception) {
        }
        panel = null
    }

    fun hide() {
        hidePanel()
        val b = ball
        ball = null
        if (b == null) return
        try {
            wm?.removeView(b)
        } catch (e: Exception) {
        }
    }

    private fun openItem(i: Int) {
        val it = items.getOrNull(i) ?: return
        val kind = it.getOrNull(0) ?: ""
        val target = it.getOrNull(2) ?: ""
        val a = app ?: return
        when (kind) {
            "url" -> try {
                a.startActivity(
                    Intent(Intent.ACTION_VIEW, Uri.parse(target))
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                )
            } catch (e: Exception) {
            }
            "app" -> launch(a, target)
            // 文本 / 图片 / 跳到内部模块：都得到 App 里看，把人拉回来。
            else -> launch(a, a.packageName)
        }
    }

    private fun launch(a: Context, pkg: String) {
        try {
            val i = a.packageManager.getLaunchIntentForPackage(pkg) ?: return
            i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or
                Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED)
            a.startActivity(i)
        } catch (e: Exception) {
        }
    }

    fun isShowing(): Boolean = ball != null
}
