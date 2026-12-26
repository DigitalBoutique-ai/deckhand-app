package ai.digitalboutique.deckhand

import android.annotation.SuppressLint
import android.app.Activity
import android.app.AlertDialog
import android.content.ActivityNotFoundException
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ApplicationInfo
import android.graphics.Color
import android.net.Uri
import android.os.BatteryManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.text.InputType
import android.util.TypedValue
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.view.WindowManager
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.Button
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import android.window.OnBackInvokedDispatcher
import kotlin.math.abs

/**
 * Full-screen Deckhand deck. One WebView pointed at the Mac's Deckhand server: by default
 * http://localhost:7799/, which the Mac app forwards over USB with `adb reverse`.
 *
 * While the page can't load (cable just plugged in, reverse not up yet, Mac asleep) a plain
 * "Waiting for Deckhand…" screen retries every few seconds. Once the page is up, the deck's own
 * client handles WebSocket reconnects. Long-press the top-left corner to change the address.
 *
 * Optional Wi-Fi fallback (`--es fallback http://192.168.1.20:7799/?home=usage`): every few
 * seconds the app checks which address answers, prefers the main one (the cable), and switches
 * to the fallback when the main one is down. Each address is its own origin, so it pairs once on
 * each.
 */
class MainActivity : Activity() {

    private lateinit var root: FrameLayout
    private lateinit var web: WebView
    private lateinit var waiting: LinearLayout
    private lateinit var waitingUrl: TextView

    private val handler = Handler(Looper.getMainLooper())
    private var mainFrameFailed = false
    private var retryScheduled = false

    private val retry = Runnable {
        retryScheduled = false
        loadDeck()
    }

    /** True while the WebView is on the fallback address rather than the main one. */
    private var onFallback = false
    private var probing = false
    private val watchdog = object : Runnable {
        override fun run() {
            probeAndSwitch()
            handler.postDelayed(this, WATCH_MS)
        }
    }

    // Corner long-press (top-left square, held still) opens the address dialog. It's detected in
    // dispatchTouchEvent so the deck still gets every touch.
    private var cornerDownAt: Pair<Float, Float>? = null
    private val cornerLongPress = Runnable {
        cornerDownAt = null
        showAddressDialog()
    }

    /**
     * assets/phone.css (greyscale glass theme, top bar hidden, connection dot bottom-right),
     * wrapped in a snippet that adds it once per page. It lives in the app, not the web client,
     * so tablets keep their own look.
     */
    private val phoneCssJs by lazy {
        val css = assets.open("phone.css").bufferedReader().use { it.readText() }
        "(function(){if(document.getElementById('dh-phone'))return;" +
            "var s=document.createElement('style');s.id='dh-phone';s.textContent=" +
            org.json.JSONObject.quote(css) + ";document.head.appendChild(s);})();"
    }

    private val prefs by lazy { getSharedPreferences("deckhand", MODE_PRIVATE) }

    private var deckUrl: String
        get() = prefs.getString(KEY_URL, DEFAULT_URL) ?: DEFAULT_URL
        set(v) { prefs.edit().putString(KEY_URL, v).apply() }

    /** Wi-Fi address to use while the main one (usually the cable) is down; null if unset. */
    private var fallbackUrl: String?
        get() = prefs.getString(KEY_FALLBACK, null)
        set(v) { prefs.edit().apply { if (v == null) remove(KEY_FALLBACK) else putString(KEY_FALLBACK, v) }.apply() }

    /**
     * System screen rotation (0-3, Surface.ROTATION_*) to use on the wireless (magnetic) dock and
     * everywhere else; -1 leaves the rotation alone. Set with `--es dock_rotation 0` and
     * `--es other_rotation 3`. Large screens (the Fold's inner display) ignore an app's own
     * orientation request, so this writes the system setting; it needs "Modify system settings"
     * (`adb shell appops set ai.digitalboutique.deckhand WRITE_SETTINGS allow`).
     */
    private var dockRotation: Int
        get() = prefs.getInt(KEY_DOCK_ROTATION, -1)
        set(v) { prefs.edit().putInt(KEY_DOCK_ROTATION, v).apply() }
    private var otherRotation: Int
        get() = prefs.getInt(KEY_OTHER_ROTATION, -1)
        set(v) { prefs.edit().putInt(KEY_OTHER_ROTATION, v).apply() }

    private val powerReceiver = object : BroadcastReceiver() {
        override fun onReceive(c: Context, i: Intent) = applyPower(i)
    }

    /** Wireless charging = on the dock. Sets the matching system rotation if one is configured. */
    private fun applyPower(i: Intent?) {
        if (i == null) return
        val onDock = i.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0) == BatteryManager.BATTERY_PLUGGED_WIRELESS
        val want = if (onDock) dockRotation else otherRotation
        if (want !in 0..3 || !android.provider.Settings.System.canWrite(this)) return
        val cr = contentResolver
        try {
            if (android.provider.Settings.System.getInt(cr, android.provider.Settings.System.ACCELEROMETER_ROTATION, 0) != 0)
                android.provider.Settings.System.putInt(cr, android.provider.Settings.System.ACCELEROMETER_ROTATION, 0)
            if (android.provider.Settings.System.getInt(cr, android.provider.Settings.System.USER_ROTATION, 0) != want)
                android.provider.Settings.System.putInt(cr, android.provider.Settings.System.USER_ROTATION, want)
        } catch (_: SecurityException) { }
    }

    /** The address the WebView should be on right now. */
    private val activeUrl: String
        get() = if (onFallback) fallbackUrl ?: deckUrl else deckUrl

    @SuppressLint("SetJavaScriptEnabled")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)

        if (applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0) {
            WebView.setWebContentsDebuggingEnabled(true)   // chrome://inspect, debug builds only
        }

        root = FrameLayout(this).apply { setBackgroundColor(getColor(R.color.deck_bg)) }
        web = WebView(this).apply {
            setBackgroundColor(getColor(R.color.deck_bg))
            settings.javaScriptEnabled = true
            settings.domStorageEnabled = true          // the deck keeps its pairing token in localStorage
            settings.mediaPlaybackRequiresUserGesture = false
            settings.setSupportZoom(false)
            settings.builtInZoomControls = false
            isVerticalScrollBarEnabled = false
            isHorizontalScrollBarEnabled = false
            webViewClient = DeckClient()
        }
        web.addJavascriptInterface(Host(), "DeckhandHost")
        waiting = buildWaitingScreen()
        root.addView(web, FrameLayout.LayoutParams(MATCH, MATCH))
        root.addView(waiting, FrameLayout.LayoutParams(MATCH, MATCH))
        setContentView(root)

        padForCutout()
        registerBack()
        showWaiting()
        takeUrlExtra(intent)
        loadDeck()
    }

    /**
     * `adb shell am start -n ai.digitalboutique.deckhand/.MainActivity --es url <address>` sets
     * the deck address, so each phone can open its own page (e.g. ?home=focus).
     */
    private fun takeUrlExtra(i: Intent?): Boolean {
        i?.getStringExtra(EXTRA_FALLBACK)?.let { raw ->
            // "none" clears it; otherwise the same local-only rule as the main address.
            if (raw == "none") { fallbackUrl = null; onFallback = false }
            else normalize(raw)?.takeIf { isLocalHost(Uri.parse(it).host ?: "") }?.let { fallbackUrl = it }
        }
        var rotationChanged = false
        i?.getStringExtra(EXTRA_DOCK_ROTATION)?.toIntOrNull()?.takeIf { it in -1..3 }?.let { dockRotation = it; rotationChanged = true }
        i?.getStringExtra(EXTRA_OTHER_ROTATION)?.toIntOrNull()?.takeIf { it in -1..3 }?.let { otherRotation = it; rotationChanged = true }
        if (rotationChanged) applyPower(currentBattery())
        val raw = i?.getStringExtra(EXTRA_URL) ?: return false
        val v = normalize(raw) ?: return false
        // The activity is exported, so any app could send this extra: only accept loopback and
        // private LAN hosts, never a public site that could pose as the deck.
        if (!isLocalHost(Uri.parse(v).host ?: "")) return false
        deckUrl = v
        return true
    }

    private fun isLocalHost(h: String): Boolean {
        if (h == "localhost" || h == "127.0.0.1") return true
        val p = h.split(".").mapNotNull { it.toIntOrNull() }
        if (p.size != 4 || p.any { it !in 0..255 }) return false
        return p[0] == 10 || (p[0] == 192 && p[1] == 168) || (p[0] == 172 && p[1] in 16..31)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        if (takeUrlExtra(intent)) setAddress(deckUrl)
    }

    override fun onResume() {
        super.onResume()
        hideSystemBars()
        web.onResume()
        if (waiting.visibility == View.VISIBLE) loadDeck()
        handler.removeCallbacks(watchdog)
        handler.post(watchdog)   // probe now: off the cable, switch to Wi-Fi without waiting
        val f = IntentFilter(Intent.ACTION_BATTERY_CHANGED)
        val sticky = if (Build.VERSION.SDK_INT >= 33) registerReceiver(powerReceiver, f, Context.RECEIVER_NOT_EXPORTED)
            else registerReceiver(powerReceiver, f)
        applyPower(sticky)
    }

    private fun currentBattery(): Intent? = registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))

    override fun onPause() {
        handler.removeCallbacks(watchdog)
        try { unregisterReceiver(powerReceiver) } catch (_: IllegalArgumentException) { }
        web.onPause()
        handler.removeCallbacks(cornerLongPress)
        super.onPause()
    }

    override fun onDestroy() {
        handler.removeCallbacksAndMessages(null)
        web.destroy()
        super.onDestroy()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) hideSystemBars()
    }

    // MARK: Loading

    private fun loadDeck() {
        handler.removeCallbacks(retry)
        retryScheduled = false
        mainFrameFailed = false
        waitingUrl.text = activeUrl
        web.loadUrl(activeUrl)
    }

    /**
     * Checks off the main thread whether the main and fallback addresses answer, then moves the
     * WebView: back to the main address as soon as it answers, to the fallback when the main one
     * doesn't and the fallback does. Any HTTP reply counts as up (the deck answers 401 without a
     * token).
     */
    private fun probeAndSwitch() {
        val fb = fallbackUrl ?: return
        if (probing) return
        probing = true
        val main = deckUrl
        Thread {
            val mainUp = reachable(main)
            val fbUp = !mainUp && reachable(fb)
            handler.post {
                probing = false
                val want = when {
                    mainUp -> false
                    fbUp -> true
                    else -> onFallback   // neither answers: stay put, the retry loop keeps trying
                }
                if (want != onFallback) {
                    onFallback = want
                    web.clearHistory()
                    showWaiting()
                    loadDeck()
                }
            }
        }.start()
    }

    private fun reachable(address: String): Boolean = try {
        val u = Uri.parse(address)
        val c = java.net.URL("${u.scheme}://${u.host}:${portOf(u)}/api/ping").openConnection() as java.net.HttpURLConnection
        c.connectTimeout = PROBE_TIMEOUT_MS
        c.readTimeout = PROBE_TIMEOUT_MS
        c.useCaches = false
        val code = c.responseCode
        c.disconnect()
        code in 200..499 && code != 403   // 403 = "Unknown host": not the deck we want
    } catch (_: Exception) { false }

    private fun scheduleRetry() {
        if (retryScheduled) return
        retryScheduled = true
        handler.postDelayed(retry, RETRY_MS)
    }

    private fun showWaiting() {
        waitingUrl.text = activeUrl
        waiting.visibility = View.VISIBLE
    }

    private fun showDeck() {
        waiting.visibility = View.GONE
    }

    /** Same scheme, host and port as the main or the fallback deck address. */
    private fun isDeckUrl(uri: Uri): Boolean = sameOrigin(uri, deckUrl) || fallbackUrl?.let { sameOrigin(uri, it) } == true

    private fun sameOrigin(uri: Uri, address: String): Boolean {
        val deck = Uri.parse(address)
        return uri.scheme == deck.scheme && uri.host == deck.host && portOf(uri) == portOf(deck)
    }

    private fun portOf(u: Uri): Int = if (u.port != -1) u.port else if (u.scheme == "https") 443 else 80

    private inner class DeckClient : WebViewClient() {
        override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
            if (isDeckUrl(request.url)) return false
            openExternally(request.url)
            return true
        }

        override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
            if (!request.isForMainFrame) return
            mainFrameFailed = true
            showWaiting()
            scheduleRetry()
        }

        override fun onReceivedHttpError(view: WebView, request: WebResourceRequest, response: WebResourceResponse) {
            if (!request.isForMainFrame) return
            // 403 "Unknown host" or a server mid-restart: keep showing the waiting screen.
            mainFrameFailed = true
            showWaiting()
            scheduleRetry()
        }

        override fun onPageFinished(view: WebView, url: String) {
            if (mainFrameFailed) return
            if (isDeckUrl(Uri.parse(url))) view.evaluateJavascript(phoneCssJs, null)
            showDeck()
        }

        override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
            recreate()
            return true
        }
    }

    private fun openExternally(uri: Uri) {
        try {
            startActivity(Intent(Intent.ACTION_VIEW, uri).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        } catch (_: ActivityNotFoundException) {
        }
    }

    // MARK: Address

    override fun dispatchTouchEvent(ev: MotionEvent): Boolean {
        val corner = dp(64f)
        when (ev.actionMasked) {
            MotionEvent.ACTION_DOWN ->
                if (ev.x < corner && ev.y < corner) {
                    cornerDownAt = ev.x to ev.y
                    handler.postDelayed(cornerLongPress, LONG_PRESS_MS)
                }
            MotionEvent.ACTION_MOVE -> cornerDownAt?.let { (x, y) ->
                if (abs(ev.x - x) > dp(16f) || abs(ev.y - y) > dp(16f)) cancelCorner()
            }
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL, MotionEvent.ACTION_POINTER_DOWN -> cancelCorner()
        }
        return super.dispatchTouchEvent(ev)
    }

    private fun cancelCorner() {
        cornerDownAt = null
        handler.removeCallbacks(cornerLongPress)
    }

    private fun showAddressDialog() {
        val input = EditText(this).apply {
            setText(deckUrl)
            setSelection(text.length)
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI
            isSingleLine = true
        }
        val box = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            val pad = dp(20f).toInt()
            setPadding(pad, dp(8f).toInt(), pad, 0)
            addView(input)
            addView(TextView(context).apply {
                text = getString(R.string.address_help)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
                setPadding(0, dp(8f).toInt(), 0, 0)
            })
        }
        val dialog = AlertDialog.Builder(this)
            .setTitle(R.string.address_title)
            .setView(box)
            .setPositiveButton(R.string.save, null)
            .setNeutralButton(R.string.use_usb) { _, _ -> setAddress(DEFAULT_URL) }
            .setNegativeButton(R.string.cancel, null)
            .create()
        dialog.setOnShowListener {
            dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener {
                val v = normalize(input.text.toString())
                if (v == null) input.error = getString(R.string.bad_address)
                else { setAddress(v); dialog.dismiss() }
            }
        }
        dialog.setOnDismissListener { hideSystemBars() }
        dialog.show()
    }

    private fun setAddress(url: String) {
        deckUrl = url
        onFallback = false
        web.clearHistory()
        showWaiting()
        loadDeck()
    }

    /**
     * Accepts "192.168.1.20:7799" or a full URL; returns null unless it's http(s) with a plain
     * host. Parsed once with java.net.URI and rebuilt from the checked parts, so what's stored is
     * exactly what was validated (no userinfo, backslashes or other parser tricks).
     */
    private fun normalize(raw: String): String? {
        var s = raw.trim()
        if (s.isEmpty() || s.any { it == '@' || it == '\\' || it.isWhitespace() || it.code < 0x20 }) return null
        if (!s.contains("://")) s = "http://$s"
        val u = try { java.net.URI(s) } catch (_: Exception) { return null }
        val scheme = u.scheme?.lowercase() ?: return null
        if (scheme != "http" && scheme != "https") return null
        val host = u.host ?: return null
        if (host.isEmpty() || u.rawUserInfo != null || u.rawFragment != null) return null
        val port = if (u.port != -1) ":${u.port}" else ""
        val path = if (u.rawPath.isNullOrEmpty()) "/" else u.rawPath
        val query = u.rawQuery?.let { "?$it" } ?: ""
        return "$scheme://$host$port$path$query"
    }

    // MARK: Window

    private fun hideSystemBars() {
        if (Build.VERSION.SDK_INT >= 30) {
            window.insetsController?.let {
                it.hide(WindowInsets.Type.systemBars())
                it.systemBarsBehavior = WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            }
        } else {
            @Suppress("DEPRECATION")
            window.decorView.systemUiVisibility = (View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY
                or View.SYSTEM_UI_FLAG_FULLSCREEN or View.SYSTEM_UI_FLAG_HIDE_NAVIGATION
                or View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN or View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION
                or View.SYSTEM_UI_FLAG_LAYOUT_STABLE)
        }
    }

    /** Keep the deck clear of the camera cutout; system bars stay hidden, so only the cutout counts. */
    private fun padForCutout() {
        if (Build.VERSION.SDK_INT < 30) return
        root.setOnApplyWindowInsetsListener { v, insets ->
            val c = insets.getInsets(WindowInsets.Type.displayCutout())
            v.setPadding(c.left, c.top, c.right, c.bottom)
            insets
        }
    }

    /** The deck's light/dark switch, so the strip beside the camera cutout matches the page. */
    private inner class Host {
        @android.webkit.JavascriptInterface
        fun setMode(mode: String) {
            val color = android.graphics.Color.parseColor(if (mode == "light") "#E4EBF3" else "#060B14")
            runOnUiThread {
                root.setBackgroundColor(color)
                web.setBackgroundColor(color)
            }
        }
    }

    private fun registerBack() {
        if (Build.VERSION.SDK_INT >= 33) {
            onBackInvokedDispatcher.registerOnBackInvokedCallback(OnBackInvokedDispatcher.PRIORITY_DEFAULT) {
                if (web.canGoBack()) web.goBack()   // otherwise stay on the deck
            }
        }
    }

    @Deprecated("Used below API 33 only")
    override fun onBackPressed() {
        if (web.canGoBack()) web.goBack()
    }

    // MARK: Waiting screen

    private fun buildWaitingScreen(): LinearLayout = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL
        gravity = Gravity.CENTER
        setBackgroundColor(getColor(R.color.deck_bg))
        val pad = dp(32f).toInt()
        setPadding(pad, pad, pad, pad)
        isClickable = true

        addView(TextView(context).apply {
            text = getString(R.string.waiting)
            setTextColor(getColor(R.color.deck_text))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 26f)
            gravity = Gravity.CENTER
        })
        waitingUrl = TextView(context).apply {
            setTextColor(getColor(R.color.deck_amber))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
            typeface = android.graphics.Typeface.MONOSPACE
            gravity = Gravity.CENTER
            setPadding(0, dp(10f).toInt(), 0, dp(10f).toInt())
        }
        addView(waitingUrl)
        addView(TextView(context).apply {
            text = getString(R.string.waiting_hint)
            setTextColor(getColor(R.color.deck_muted))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
            gravity = Gravity.CENTER
            maxWidth = dp(420f).toInt()
        })
        addView(Button(context).apply {
            text = getString(R.string.change_address)
            setTextColor(Color.BLACK)
            background.setTint(getColor(R.color.deck_amber))
            setOnClickListener { showAddressDialog() }
        }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
            topMargin = dp(24f).toInt()
        })
    }

    private fun dp(v: Float): Float = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v, resources.displayMetrics)

    companion object {
        const val DEFAULT_URL = "http://localhost:7799/?home=phone"
        private const val KEY_URL = "server_url"
        const val EXTRA_URL = "url"
        const val EXTRA_FALLBACK = "fallback"
        private const val KEY_FALLBACK = "fallback_url"
        const val EXTRA_DOCK_ROTATION = "dock_rotation"
        const val EXTRA_OTHER_ROTATION = "other_rotation"
        private const val KEY_DOCK_ROTATION = "dock_rotation"
        private const val KEY_OTHER_ROTATION = "other_rotation"
        private const val WATCH_MS = 10_000L
        private const val PROBE_TIMEOUT_MS = 2000
        private const val RETRY_MS = 3000L
        private const val LONG_PRESS_MS = 1500L
        private const val MATCH = ViewGroup.LayoutParams.MATCH_PARENT
    }
}
