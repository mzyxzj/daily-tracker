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
//
// V6.8：这里从「一个球 + 一张标题单」改成「一个球 + 一扇小窗」。
//   - 单击球：开一扇小窗，在窗里翻工具的内容（一句话、图片都能看），
//     不把用户拽回我们 App——他在别人家里办事，来回切一次就是断一次。
//   - 双击球：收成贴着屏幕边的一条窄边，不挡东西。
//   - 单击那条边：球和小窗一起出来。
//   - 窗里点一条：先看详情，详情底下才是「用浏览器打开 / 打开 App」，
//     所以任何一次误触都不会把人弹走。

import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import android.text.TextUtils
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import java.io.File
import kotlin.math.abs
import kotlin.math.min

object OverlayBubble {

    private var wm: WindowManager? = null
    private var app: Context? = null
    private var ball: View? = null
    private var tab: View? = null
    private var panel: View? = null
    private var lpBall: WindowManager.LayoutParams? = null
    private var lpPanel: WindowManager.LayoutParams? = null
    private var panelBody: ScrollView? = null
    private var panelContent: LinearLayout? = null
    private var panelTitle: TextView? = null
    private var panelWidth = 0
    private var panelMaxH = 0
    private var items: List<Array<String>> = emptyList()
    private var title: String = ""
    private var ballAttached = false

    private val handler = Handler(Looper.getMainLooper())
    private var pendingTap: Runnable? = null
    private var lastTapAt = 0L

    // 单击要等这么久才执行：得留出「第二下」的时间，否则双击永远判不出来。
    private val tapDelay = 240L
    private val doubleWindow = 300L

    fun canDraw(context: Context): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            Settings.canDrawOverlays(context)
        } else {
            true
        }
    }

    private fun dp(c: Context, v: Int): Int =
        (v * c.resources.displayMetrics.density).toInt()

    private fun screenW(a: Context): Int = a.resources.displayMetrics.widthPixels
    private fun screenH(a: Context): Int = a.resources.displayMetrics.heightPixels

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
        this.title = title.trim()
        items = raw.mapNotNull {
            val p = it.split("\u0001")
            if (p.size >= 3) p.toTypedArray() else null
        }
        val manager = a.getSystemService(Context.WINDOW_SERVICE) as WindowManager
        wm = manager

        val size = dp(a, 50)
        val b = TextView(a).apply {
            text = "🧰"
            textSize = 20f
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
        attachTouch(a, b, lpb)

        try {
            manager.addView(b, lpb)
        } catch (e: Exception) {
            hide()
            return false
        }
        ball = b
        lpBall = lpb
        ballAttached = true
        return true
    }

    /// 球的三种手势：拖 / 单击 / 双击。
    ///
    /// 单击要延后到双击窗口之外才执行，所以打开小窗会慢 240ms。
    /// 这点延迟换来的是「双击收起」——手比按钮快的时候，需要它。
    private fun attachTouch(
        a: Context,
        v: View,
        lp: WindowManager.LayoutParams
    ) {
        var downX = 0f
        var downY = 0f
        var startX = 0
        var startY = 0
        var moved = false

        v.setOnTouchListener { _, e ->
            when (e.action) {
                MotionEvent.ACTION_DOWN -> {
                    downX = e.rawX
                    downY = e.rawY
                    startX = lp.x
                    startY = lp.y
                    moved = false
                    true
                }
                MotionEvent.ACTION_MOVE -> {
                    val dx = (e.rawX - downX).toInt()
                    val dy = (e.rawY - downY).toInt()
                    if (abs(dx) > dp(a, 6) || abs(dy) > dp(a, 6)) moved = true
                    lp.x = startX + dx
                    lp.y = startY + dy
                    try {
                        wm?.updateViewLayout(v, lp)
                    } catch (_: Exception) {
                    }
                    true
                }
                MotionEvent.ACTION_UP -> {
                    // 拖过就不算点击，否则想挪位置会一直弹小窗。
                    if (!moved) {
                        val now = SystemClock.uptimeMillis()
                        if (now - lastTapAt <= doubleWindow) {
                            lastTapAt = 0
                            cancelPending()
                            collapse()
                        } else {
                            lastTapAt = now
                            scheduleSingle()
                        }
                    }
                    true
                }
                MotionEvent.ACTION_CANCEL -> {
                    cancelPending()
                    true
                }
                else -> false
            }
        }
    }

    private fun scheduleSingle() {
        cancelPending()
        val r = Runnable {
            pendingTap = null
            lastTapAt = 0
            togglePanel()
        }
        pendingTap = r
        handler.postDelayed(r, tapDelay)
    }

    private fun cancelPending() {
        pendingTap?.let { handler.removeCallbacks(it) }
        pendingTap = null
    }

    // ---------- 收进边角 ----------

    /// 双击：球换成贴着屏幕边的一条窄边。
    ///
    /// 为什么不整颗藏掉：藏掉了就再也叫不出来。留一条 22dp 的边，
    /// 不挡内容，又永远摸得到。
    private fun collapse() {
        val a = app ?: return
        val manager = wm ?: return
        val lp = lpBall ?: return
        hidePanel()

        val w = dp(a, 50)
        val bv = ball
        if (ballAttached && bv != null) {
            try {
                manager.removeView(bv)
            } catch (_: Exception) {
            }
            ballAttached = false
        }

        val tw = dp(a, 22)
        val th = dp(a, 56)
        val onLeft = lp.x + w / 2 < screenW(a) / 2
        val t = TextView(a).apply {
            text = "🧰"
            textSize = 11f
            gravity = Gravity.CENTER
            background = GradientDrawable().apply {
                cornerRadius = dp(a, 11).toFloat()
                setColor(0xCC111827.toInt())
                setStroke(dp(a, 1), 0x33FFFFFF)
            }
        }
        val lpt = WindowManager.LayoutParams(
            tw, th, windowType(),
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS,
            PixelFormat.TRANSLUCENT
        ).apply {
            gravity = Gravity.TOP or Gravity.START
            x = if (onLeft) 0 else screenW(a) - tw
            y = lp.y.coerceIn(
                dp(a, 40),
                maxOf(dp(a, 40), screenH(a) - th - dp(a, 40))
            )
        }
        t.setOnClickListener { expand() }
        try {
            manager.addView(t, lpt)
            tab = t
            // 展开时回到贴边那一侧，别横跨半个屏幕跳回来。
            lp.x = if (onLeft) dp(a, 6) else screenW(a) - w - dp(a, 6)
            lp.y = lpt.y
        } catch (_: Exception) {
            tab = null
            // 边都没挂上就把球放回去，不能让人把工具弄丢。
            val b2 = ball ?: return
            try {
                manager.addView(b2, lp)
                ballAttached = true
            } catch (_: Exception) {
            }
        }
    }

    /// 点边：球回来，顺手把小窗也打开——叫它出来就是要用。
    private fun expand() {
        val a = app ?: return
        val manager = wm ?: return
        val t = tab
        if (t != null) {
            try {
                manager.removeView(t)
            } catch (_: Exception) {
            }
            tab = null
        }
        val lp = lpBall ?: return
        lp.x = lp.x.coerceIn(0, maxOf(0, screenW(a) - dp(a, 50)))
        lp.y = lp.y.coerceIn(
            dp(a, 40),
            maxOf(dp(a, 40), screenH(a) - dp(a, 50) - dp(a, 40))
        )
        val b = ball ?: return
        try {
            manager.addView(b, lp)
            ballAttached = true
        } catch (_: Exception) {
            return
        }
        showPanel()
    }

    // ---------- 小窗 ----------

    private fun togglePanel() {
        if (panel != null) hidePanel() else showPanel()
    }

    private fun cardBg(a: Context) = GradientDrawable().apply {
        cornerRadius = dp(a, 14).toFloat()
        setColor(0xF71F2937.toInt())
        setStroke(dp(a, 1), 0x33FFFFFF)
    }

    private fun showPanel() {
        val a = app ?: return
        val manager = wm ?: return
        hidePanel()

        val root = LinearLayout(a).apply {
            orientation = LinearLayout.VERTICAL
            background = cardBg(a)
        }

        val header = LinearLayout(a).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(a, 14), dp(a, 10), dp(a, 6), dp(a, 4))
        }
        val tv = TextView(a).apply {
            text = if (title.isEmpty()) "工具箱" else "工具箱 · $title"
            textSize = 12f
            typeface = Typeface.DEFAULT_BOLD
            setTextColor(0xFFF3F4F6.toInt())
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        header.addView(tv, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        val close = TextView(a).apply {
            text = "×"
            textSize = 18f
            setTextColor(0xFF9CA3AF.toInt())
            gravity = Gravity.CENTER
            setPadding(dp(a, 10), 0, dp(a, 10), dp(a, 4))
        }
        close.setOnClickListener { hidePanel() }
        header.addView(close)
        root.addView(header)

        val body = ScrollView(a).apply { isVerticalScrollBarEnabled = false }
        val content = LinearLayout(a).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(a, 8), 0, dp(a, 8), dp(a, 8))
        }
        body.addView(content)
        root.addView(body)

        val pw = min(dp(a, 236), screenW(a) - dp(a, 24))
        val maxH = (screenH(a) * 0.52).toInt()
        panelWidth = pw
        panelMaxH = maxH
        val listH = dp(a, 40) + items.size * dp(a, 46) + dp(a, 10)
        val h = min(maxH, listH)
        body.layoutParams = LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            (h - dp(a, 40)).coerceAtLeast(dp(a, 60))
        )

        val lpp = WindowManager.LayoutParams(
            pw, h, windowType(),
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE,
            PixelFormat.TRANSLUCENT
        ).apply {
            gravity = Gravity.TOP or Gravity.START
            val b = lpBall
            val bx = b?.x ?: dp(a, 10)
            val by = b?.y ?: dp(a, 260)
            var x = bx + dp(a, 56)
            if (x + pw > screenW(a) - dp(a, 8)) x = bx - pw - dp(a, 8)
            this.x = x.coerceIn(dp(a, 8), maxOf(dp(a, 8), screenW(a) - pw - dp(a, 8)))
            this.y = by.coerceIn(
                dp(a, 24),
                maxOf(dp(a, 24), screenH(a) - h - dp(a, 24))
            )
        }

        try {
            manager.addView(root, lpp)
            panel = root
            lpPanel = lpp
            panelBody = body
            panelContent = content
            panelTitle = tv
            fillList()
        } catch (_: Exception) {
            panel = null
        }
    }

    private fun fillList() {
        val a = app ?: return
        val content = panelContent ?: return
        content.removeAllViews()
        panelTitle?.text = if (title.isEmpty()) "工具箱" else "工具箱 · $title"

        if (items.isEmpty()) {
            content.addView(noteText(a, "这件事还没有挂工具。回去在工具库里加一个。"))
            return
        }
        for (i in items.indices) {
            content.addView(rowView(a, i))
            if (i < items.size - 1) {
                content.addView(View(a).apply {
                    setBackgroundColor(0x14FFFFFF)
                }, LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT, dp(a, 1)
                ).apply { setMargins(dp(a, 8), 0, dp(a, 8), 0) })
            }
        }
        fitPanel()
    }

    private fun rowView(a: Context, i: Int): View {
        val it = items[i]
        val kind = it.getOrNull(0) ?: ""
        val label = it.getOrNull(1) ?: ""
        val target = it.getOrNull(2) ?: ""

        val row = LinearLayout(a).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(a, 8), dp(a, 7), dp(a, 8), dp(a, 7))
            isClickable = true
        }
        val mark = TextView(a).apply {
            text = markOf(kind)
            textSize = 15f
            gravity = Gravity.CENTER
        }
        row.addView(mark, LinearLayout.LayoutParams(dp(a, 26), dp(a, 30)))

        val col = LinearLayout(a).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(a, 4), 0, 0, 0)
        }
        col.addView(TextView(a).apply {
            text = label
            textSize = 12.5f
            setTextColor(0xFFF9FAFB.toInt())
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        })
        col.addView(TextView(a).apply {
            text = subtitleOf(kind, target)
            textSize = 9.5f
            setTextColor(0xFF9CA3AF.toInt())
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        })
        row.addView(col, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        row.setOnClickListener { showDetail(i) }
        return row
    }

    private fun markOf(kind: String) = when (kind) {
        "url" -> "🔗"
        "note" -> "📝"
        "app" -> "📱"
        "image" -> "🖼"
        "go" -> "↪"
        else -> "•"
    }

    private fun subtitleOf(kind: String, target: String): String {
        return when (kind) {
            "url" -> hostOf(target)
            "note" -> {
                val line = target.lineSequence().firstOrNull { it.isNotBlank() } ?: ""
                if (line.length > 24) line.take(24) + "…" else line
            }
            "image" -> "图片"
            "app" -> "打开 App"
            "go" -> "回 App 里做"
            else -> ""
        }
    }

    private fun hostOf(url: String): String {
        return try {
            val h = Uri.parse(url).host ?: ""
            if (h.startsWith("www.")) h.substring(4) else h
        } catch (_: Exception) {
            ""
        }
    }

    /// 详情。任何一条工具都先进这里——看清是什么，再决定要不要出去。
    private fun showDetail(i: Int) {
        val a = app ?: return
        val it = items.getOrNull(i) ?: return
        val content = panelContent ?: return
        val kind = it.getOrNull(0) ?: ""
        val label = it.getOrNull(1) ?: ""
        val target = it.getOrNull(2) ?: ""

        content.removeAllViews()
        panelTitle?.text = label.ifBlank { "工具" }

        val back = TextView(a).apply {
            text = "‹  返回"
            textSize = 11.5f
            setTextColor(0xFF93C5FD.toInt())
            setPadding(dp(a, 8), dp(a, 4), dp(a, 8), dp(a, 6))
        }
        back.setOnClickListener { fillList() }
        content.addView(back)

        when (kind) {
            "note" -> content.addView(noteText(a, target.ifBlank { "这条备注是空的。" }))
            "image" -> {
                val bm = loadBitmap(a, target, panelWidth - dp(a, 16))
                if (bm == null) {
                    content.addView(noteText(a, "这张图找不到了。可能是相册里的原图被删了。"))
                } else {
                    val iv = ImageView(a).apply {
                        setImageBitmap(bm)
                        adjustViewBounds = true
                        setPadding(0, dp(a, 4), 0, dp(a, 8))
                    }
                    content.addView(iv)
                }
            }
            else -> {
                val body = when (kind) {
                    "url" -> target
                    "app" -> "用 ${if (label.isBlank()) "它" else label} 打开这一件。"
                    "go" -> "这一步要回 App 里做。\n这里只把要做的事摆给你看，不替你跳。"
                    else -> target
                }
                content.addView(noteText(a, body))
                val action = when (kind) {
                    "url" -> "用浏览器打开"
                    "app" -> "打开 App"
                    "go" -> "回 App 里做"
                    else -> ""
                }
                if (action.isNotEmpty()) {
                    content.addView(actionButton(a, action) {
                        openItem(i)
                        if (kind == "go") hide() else hidePanel()
                    })
                }
            }
        }
        fitPanel()
    }

    /// 换了一屏内容，窗子得跟着重算高度——不然图片会被切成一半。
    private fun fitPanel() {
        val a = app ?: return
        val manager = wm ?: return
        val root = panel ?: return
        val lpp = lpPanel ?: return
        val content = panelContent ?: return
        val body = panelBody ?: return

        val widthSpec = View.MeasureSpec.makeMeasureSpec(
            panelWidth - dp(a, 16), View.MeasureSpec.AT_MOST
        )
        val heightSpec = View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED)
        content.measure(widthSpec, heightSpec)
        val want = content.measuredHeight + dp(a, 8)
        val bodyH = min(want, panelMaxH - dp(a, 40)).coerceAtLeast(dp(a, 60))

        body.layoutParams = LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT, bodyH
        )
        lpp.height = bodyH + dp(a, 40)
        lpp.y = lpp.y.coerceIn(
            dp(a, 24),
            maxOf(dp(a, 24), screenH(a) - lpp.height - dp(a, 24))
        )
        try {
            manager.updateViewLayout(root, lpp)
        } catch (_: Exception) {
        }
    }

    private fun noteText(a: Context, text: String): TextView {
        return TextView(a).apply {
            this.text = text
            textSize = 12.5f
            setTextColor(0xFFE5E7EB.toInt())
            setLineSpacing(dp(a, 3).toFloat(), 1f)
            setPadding(dp(a, 8), dp(a, 6), dp(a, 8), dp(a, 8))
        }
    }

    private fun actionButton(a: Context, label: String, onClick: () -> Unit): View {
        val v = TextView(a).apply {
            text = label
            textSize = 12f
            gravity = Gravity.CENTER
            setTextColor(Color.WHITE)
            setPadding(dp(a, 12), dp(a, 9), dp(a, 12), dp(a, 9))
            background = GradientDrawable().apply {
                cornerRadius = dp(a, 9).toFloat()
                setColor(0xFF3B82F6.toInt())
            }
        }
        v.setOnClickListener { onClick() }
        val lp = LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.WRAP_CONTENT
        )
        lp.setMargins(dp(a, 8), dp(a, 2), dp(a, 8), dp(a, 8))
        v.layoutParams = lp
        return v
    }

    private fun loadBitmap(a: Context, path: String, maxW: Int): Bitmap? {
        if (path.isBlank()) return null
        return try {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            if (path.startsWith("content://")) {
                a.contentResolver.openInputStream(Uri.parse(path))?.use {
                    BitmapFactory.decodeStream(it, null, bounds)
                }
            } else {
                if (!File(path).exists()) return null
                BitmapFactory.decodeFile(path, bounds)
            }
            var sample = 1
            while (bounds.outWidth > 0 && bounds.outWidth / sample > maxW * 2) sample *= 2
            val opts = BitmapFactory.Options().apply { inSampleSize = sample }
            val bm = if (path.startsWith("content://")) {
                a.contentResolver.openInputStream(Uri.parse(path))?.use {
                    BitmapFactory.decodeStream(it, null, opts)
                }
            } else {
                BitmapFactory.decodeFile(path, opts)
            } ?: return null
            val ratio = maxW.toFloat() / bm.width
            if (ratio < 1f) {
                Bitmap.createScaledBitmap(
                    bm, maxW,
                    (bm.height * ratio).toInt().coerceAtLeast(1), true
                )
            } else bm
        } catch (_: Exception) {
            null
        }
    }

    private fun hidePanel() {
        val p = panel ?: return
        try {
            wm?.removeView(p)
        } catch (_: Exception) {
        }
        panel = null
        lpPanel = null
        panelBody = null
        panelContent = null
        panelTitle = null
    }

    fun hide() {
        cancelPending()
        hidePanel()
        val a = app
        val manager = wm
        val t = tab
        tab = null
        if (a != null && manager != null && t != null) {
            try {
                manager.removeView(t)
            } catch (_: Exception) {
            }
        }
        val b = ball
        if (b != null && ballAttached) {
            try {
                manager?.removeView(b)
            } catch (_: Exception) {
            }
        }
        ballAttached = false
        ball = null
        lpBall = null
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
            // 文本 / 图片在窗里看；只有「去某个模块」必须回 App。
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

    fun isShowing(): Boolean = ball != null || tab != null
}
