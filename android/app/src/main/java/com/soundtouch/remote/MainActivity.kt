package com.soundtouch.remote

import android.app.Activity
import android.graphics.Color
import android.graphics.Typeface
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.Button
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.GridLayout
import android.widget.ImageButton
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.SeekBar
import android.widget.TextView
import android.widget.Toast
import org.json.JSONObject
import java.util.concurrent.Executors

class MainActivity : Activity() {

    private lateinit var ui: Ui
    private lateinit var store: Store
    private lateinit var api: Api
    private val main = Handler(Looper.getMainLooper())
    private val io = Executors.newFixedThreadPool(3)

    private var speaker: Speaker? = null
    private var slots: List<Slot> = emptyList()
    private var tab = 0
    private var polling = false
    private var pollInFlight = false
    private var lastTouchMs = 0L
    private var artUrl = ""

    private lateinit var pages: List<ScrollView>
    private val tabButtons = mutableListOf<Button>()

    // Playing tab
    private lateinit var headerText: TextView
    private lateinit var offlineCard: LinearLayout
    private lateinit var offlineText: TextView
    private lateinit var playingBody: LinearLayout
    private lateinit var artView: ImageView
    private lateinit var stationText: TextView
    private lateinit var trackText: TextView
    private lateinit var statusText: TextView
    private lateinit var playButton: ImageButton
    private lateinit var powerButton: Button
    private lateinit var volumeLabel: TextView
    private lateinit var volumeBar: SeekBar
    private lateinit var muteButton: Button
    private val presetButtons = mutableListOf<Button>()
    private lateinit var sourceRow: LinearLayout
    private lateinit var bassCard: LinearLayout
    private lateinit var bassLabel: TextView
    private lateinit var bassBar: SeekBar

    // Presets tab
    private lateinit var searchField: EditText
    private lateinit var searchResults: LinearLayout
    private val labelFields = mutableListOf<EditText>()
    private val urlFields = mutableListOf<EditText>()
    private val slotMsgs = mutableListOf<TextView>()
    private val slotCards = mutableListOf<LinearLayout>()
    private lateinit var presetsBanner: TextView
    private lateinit var saveButton: Button

    // Speaker tab
    private lateinit var infoRows: LinearLayout
    private lateinit var nameField: EditText
    private lateinit var hostField: EditText
    private lateinit var foundList: LinearLayout
    private lateinit var serverField: EditText
    private lateinit var speakerMsg: TextView

    private val pollRunnable = object : Runnable {
        override fun run() {
            if (!polling) return
            refreshSpeaker()
            main.postDelayed(this, 2000)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        ui = Ui(this)
        store = Store(this)
        api = Api(store)
        window.statusBarColor = Ui.BG
        window.navigationBarColor = Ui.BG
        setContentView(buildRoot())
        showTab(0)
        loadPresets()
    }

    override fun onResume() {
        super.onResume()
        polling = true
        main.removeCallbacks(pollRunnable)
        main.post(pollRunnable)
    }

    override fun onPause() {
        super.onPause()
        polling = false
        main.removeCallbacks(pollRunnable)
    }

    override fun onDestroy() {
        super.onDestroy()
        io.shutdownNow()
    }

    // ------------------------------------------------------------------ helpers
    private fun <T> bg(work: () -> T, onOk: (T) -> Unit, onErr: (String) -> Unit = { toast(it) }) {
        if (isFinishing || io.isShutdown) return
        io.execute {
            try {
                val r = work()
                main.post { if (!isFinishing) onOk(r) }
            } catch (e: Exception) {
                val m = e.message ?: e.javaClass.simpleName
                main.post { if (!isFinishing) onErr(m) }
            }
        }
    }

    private fun toast(s: String) = Toast.makeText(this, s, Toast.LENGTH_LONG).show()

    /** Flat icon button in the same style as ui.button (vector icon tinted with the text colour). */
    private fun iconButton(icon: Int, description: String, onClick: () -> Unit) = ImageButton(this).apply {
        setImageResource(icon)
        imageTintList = android.content.res.ColorStateList.valueOf(Ui.FG)
        background = ui.rounded(Ui.BUTTON, 10)
        contentDescription = description
        scaleType = ImageView.ScaleType.CENTER
        minimumHeight = ui.dp(52)
        setPadding(ui.dp(12), ui.dp(12), ui.dp(12), ui.dp(12))
        setOnClickListener { onClick() }
    }

    private fun hideKeyboard() {
        val imm = getSystemService(INPUT_METHOD_SERVICE) as InputMethodManager
        currentFocus?.let { imm.hideSoftInputFromWindow(it.windowToken, 0) }
    }

    private fun msg(t: TextView, s: String, color: Int = Ui.MUTED) {
        t.text = s
        t.setTextColor(color)
        t.visibility = if (s.isEmpty()) View.GONE else View.VISIBLE
    }

    private fun sendKey(key: String, after: (() -> Unit)? = null) =
        bg({ api.key(key) }, {
            after?.invoke()
            main.postDelayed({ refreshSpeaker() }, 600)
        })

    // ------------------------------------------------------------------ layout
    private fun buildRoot(): View {
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(Ui.BG)
        }
        val frame = FrameLayout(this)
        pages = listOf(ui.scroll(buildPlaying()), ui.scroll(buildPresets()), ui.scroll(buildSpeaker()))
        pages.forEach { frame.addView(it) }
        root.addView(frame, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))

        val bar = ui.row().apply {
            setBackgroundColor(Ui.CARD)
            setPadding(ui.dp(8), ui.dp(6), ui.dp(8), ui.dp(6))
        }
        listOf("♫  Playing", "★  Presets", "⚙  Speaker").forEachIndexed { i, label ->
            val b = ui.button(label) { showTab(i) }.apply { background = null }
            tabButtons.add(b)
            bar.addView(b, ui.weight())
        }
        root.addView(bar, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        return root
    }

    private fun showTab(i: Int) {
        tab = i
        hideKeyboard()
        pages.forEachIndexed { idx, p -> p.visibility = if (idx == i) View.VISIBLE else View.GONE }
        tabButtons.forEachIndexed { idx, b ->
            b.setTextColor(if (idx == i) Ui.ACCENT else Ui.MUTED)
            b.typeface = if (idx == i) Typeface.DEFAULT_BOLD else Typeface.DEFAULT
        }
        if (i == 2) renderSpeakerTab()
    }

    // ------------------------------------------------------------------ Playing tab
    private fun buildPlaying(): View = with(ui) {
        val col = column()
        headerText = text("SoundTouch", 24f, bold = true)
        col.add(headerText)
        statusText = text("Connecting…", 14f, Ui.MUTED)
        col.add(statusText, top = 2)

        offlineText = text("", 15f)
        offlineCard = card(
            text("Speaker not reachable", 17f, Ui.ERROR, bold = true),
            offlineText,
            button("Find the speaker") { showTab(2); findSpeakers() }.apply { layoutParams = matchWidth(top = 10) },
        )
        offlineCard.visibility = View.GONE
        col.add(offlineCard, top = 12)

        playingBody = LinearLayout(this@MainActivity).apply { orientation = LinearLayout.VERTICAL }
        col.add(playingBody, top = 12)

        // Now playing
        artView = ImageView(this@MainActivity).apply {
            background = rounded(Ui.BUTTON, 12)
            clipToOutline = true
        }
        showArt(null)
        stationText = text("—", 20f, bold = true)
        trackText = text("", 15f, Ui.MUTED)
        val npText = LinearLayout(this@MainActivity).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(14), 0, 0, 0)
            addView(stationText)
            addView(trackText)
        }
        val npRow = row().apply {
            addView(artView, LinearLayout.LayoutParams(dp(96), dp(96)))
            addView(npText, weight())
        }
        playButton = iconButton(R.drawable.ic_play, "Play / pause") { sendKey("PLAY_PAUSE") }
        val transport = row().apply {
            addView(iconButton(R.drawable.ic_prev, "Previous") { sendKey("PREV_TRACK") }, weight())
            addView(View(this@MainActivity), LinearLayout.LayoutParams(dp(8), 1))
            addView(playButton, weight())
            addView(View(this@MainActivity), LinearLayout.LayoutParams(dp(8), 1))
            addView(iconButton(R.drawable.ic_next, "Next") { sendKey("NEXT_TRACK") }, weight())
        }
        powerButton = button("Power") { sendKey("POWER") }
        playingBody.add(card(npRow, transport.apply { layoutParams = matchWidth(top = 14) },
            powerButton.apply { layoutParams = matchWidth(top = 8) }))

        // Volume
        volumeLabel = text("Volume", 15f)
        volumeBar = SeekBar(this@MainActivity).apply {
            max = 100
            progressTintList = android.content.res.ColorStateList.valueOf(Ui.ACCENT)
            thumbTintList = android.content.res.ColorStateList.valueOf(Ui.ACCENT)
            setOnSeekBarChangeListener(object : SeekBar.OnSeekBarChangeListener {
                override fun onProgressChanged(sb: SeekBar, p: Int, fromUser: Boolean) {
                    if (fromUser) {
                        lastTouchMs = System.currentTimeMillis()
                        volumeLabel.text = "Volume  $p"
                    }
                }
                override fun onStartTrackingTouch(sb: SeekBar) { lastTouchMs = System.currentTimeMillis() }
                override fun onStopTrackingTouch(sb: SeekBar) {
                    lastTouchMs = System.currentTimeMillis()
                    val v = sb.progress
                    bg({ api.volume(v) }, { })
                }
            })
        }
        muteButton = button("Mute") { sendKey("MUTE") }
        val volRow = row().apply {
            addView(button("−") { stepVolume(-3) }, LinearLayout.LayoutParams(dp(52), ViewGroup.LayoutParams.WRAP_CONTENT))
            addView(volumeBar, weight())
            addView(button("+") { stepVolume(3) }, LinearLayout.LayoutParams(dp(52), ViewGroup.LayoutParams.WRAP_CONTENT))
        }
        playingBody.add(card(volumeLabel, volRow.apply { layoutParams = matchWidth(top = 6) },
            muteButton.apply { layoutParams = matchWidth(top = 6) }))

        // Presets
        val grid = GridLayout(this@MainActivity).apply { columnCount = 3 }
        for (n in 1..6) {
            val b = button("$n") { sendKey("PRESET_$n") }.apply {
                maxLines = 2
                textSize = 14f
            }
            presetButtons.add(b)
            grid.addView(b, GridLayout.LayoutParams().apply {
                width = 0
                columnSpec = GridLayout.spec(GridLayout.UNDEFINED, 1f)
                setMargins(dp(3), dp(3), dp(3), dp(3))
            })
        }
        playingBody.add(card(text("Presets", 15f, bold = true), grid.apply { layoutParams = matchWidth(top = 6) }))

        // Sources + bass
        sourceRow = row()
        playingBody.add(card(text("Source", 15f, bold = true), sourceRow.apply { layoutParams = matchWidth(top = 6) }))
        bassLabel = text("Bass", 15f)
        bassBar = SeekBar(this@MainActivity).apply {
            progressTintList = android.content.res.ColorStateList.valueOf(Ui.ACCENT)
            thumbTintList = android.content.res.ColorStateList.valueOf(Ui.ACCENT)
            setOnSeekBarChangeListener(object : SeekBar.OnSeekBarChangeListener {
                override fun onProgressChanged(sb: SeekBar, p: Int, fromUser: Boolean) {
                    if (fromUser) {
                        lastTouchMs = System.currentTimeMillis()
                        bassLabel.text = "Bass  $p"
                    }
                }
                override fun onStartTrackingTouch(sb: SeekBar) { lastTouchMs = System.currentTimeMillis() }
                override fun onStopTrackingTouch(sb: SeekBar) {
                    lastTouchMs = System.currentTimeMillis()
                    val v = sb.progress
                    bg({ api.bass(v) }, { })
                }
            })
        }
        bassCard = card(bassLabel, bassBar.apply { layoutParams = matchWidth(top = 6) })
        bassCard.visibility = View.GONE
        playingBody.add(bassCard)
        col
    }

    /** Station logo, or a radio icon when there is none (or it can't be loaded). */
    private fun showArt(bmp: android.graphics.Bitmap?) {
        if (bmp != null) {
            artView.imageTintList = null
            artView.scaleType = ImageView.ScaleType.FIT_CENTER
            artView.setPadding(ui.dp(6), ui.dp(6), ui.dp(6), ui.dp(6))
            artView.setImageBitmap(bmp)
        } else {
            artView.setImageResource(R.drawable.ic_radio)
            artView.imageTintList = android.content.res.ColorStateList.valueOf(Ui.MUTED)
            artView.scaleType = ImageView.ScaleType.CENTER_INSIDE
            artView.setPadding(ui.dp(22), ui.dp(22), ui.dp(22), ui.dp(22))
        }
    }

    private fun stepVolume(d: Int) {
        val v = (volumeBar.progress + d).coerceIn(0, 100)
        volumeBar.progress = v
        volumeLabel.text = "Volume  $v"
        lastTouchMs = System.currentTimeMillis()
        bg({ api.volume(v) }, { })
    }

    private fun refreshSpeaker() {
        if (pollInFlight) return
        pollInFlight = true
        bg({ api.speaker() }, {
            pollInFlight = false
            speaker = it
            renderPlaying()
            if (tab == 2) renderSpeakerTab()
        }, {
            pollInFlight = false
            speaker = null
            statusText.text = it
            statusText.setTextColor(Ui.ERROR)
            offlineCard.visibility = View.GONE
            playingBody.visibility = View.GONE
        })
    }

    private fun renderPlaying() {
        val s = speaker ?: return
        headerText.text = s.name.ifEmpty { "SoundTouch" }
        if (!s.reachable) {
            statusText.text = "Speaker at ${s.host.ifEmpty { "?" }}"
            statusText.setTextColor(Ui.MUTED)
            offlineText.text = "${s.error}\n\nIt may be off, or its IP address may have changed."
            offlineCard.visibility = View.VISIBLE
            playingBody.visibility = View.GONE
            return
        }
        offlineCard.visibility = View.GONE
        playingBody.visibility = View.VISIBLE
        statusText.setTextColor(Ui.MUTED)
        statusText.text = if (s.standby) "Standby" else listOf(sourceName(s.source), s.playStatus.replaceFirstChar { it.uppercase() })
            .filter { it.isNotEmpty() }.joinToString("  ·  ")

        if (s.standby) {
            stationText.text = "Off"
            trackText.text = "Tap Power or a preset to start"
        } else {
            stationText.text = s.station.ifEmpty { sourceName(s.source) }
            trackText.text = listOf(s.track, s.artist).filter { it.isNotEmpty() }.joinToString(" — ")
        }
        powerButton.text = if (s.standby) "Power on" else "Power off"
        powerButton.setTextColor(if (s.standby) Ui.OK else Ui.ERROR)
        playButton.setImageResource(if (s.playStatus == "play") R.drawable.ic_pause else R.drawable.ic_play)

        if (s.art != artUrl) {
            artUrl = s.art
            showArt(null)
            if (s.art.isNotEmpty()) {
                val want = s.art
                bg({ api.image(want) }, { bmp -> if (artUrl == want) showArt(bmp) }, { })
            }
        }

        if (System.currentTimeMillis() - lastTouchMs > 2500) {
            volumeBar.progress = s.volume
            volumeLabel.text = "Volume  ${s.volume}"
            if (s.hasBass) {
                bassBar.min = s.bassMin
                bassBar.max = s.bassMax
                bassBar.progress = s.bass
                bassLabel.text = "Bass  ${s.bass}"
            }
        }
        val playing = if (s.standby) 0 else s.preset
        presetButtons.forEachIndexed { i, b ->
            val on = i + 1 == playing
            b.background = ui.rounded(if (on) Ui.ACCENT else Ui.BUTTON, 10)
            b.setTextColor(if (on) Color.BLACK else Ui.FG)
            b.typeface = if (on) Typeface.DEFAULT_BOLD else Typeface.DEFAULT
        }
        muteButton.text = if (s.mute) "Unmute" else "Mute"
        muteButton.setTextColor(if (s.mute) Ui.ERROR else Ui.FG)
        bassCard.visibility = if (s.hasBass) View.VISIBLE else View.GONE

        sourceRow.removeAllViews()
        val srcs = s.sources.ifEmpty { listOf(Source("AUX", "READY", "AUX"), Source("BLUETOOTH", "", "Bluetooth")) }
        srcs.forEachIndexed { i, src ->
            val active = s.source == src.source
            val b = ui.button(if (src.source == "AUX") "AUX" else "Bluetooth") {
                bg({ api.source(src.source) }, { main.postDelayed({ refreshSpeaker() }, 600) })
            }
            if (active) {
                b.setTextColor(Color.BLACK)
                b.background = ui.rounded(Ui.ACCENT, 10)
            }
            if (i > 0) sourceRow.addView(View(this), LinearLayout.LayoutParams(ui.dp(8), 1))
            sourceRow.addView(b, ui.weight())
        }
    }

    private fun sourceName(src: String) = when (src) {
        "LOCAL_INTERNET_RADIO", "INTERNET_RADIO", "TUNEIN", "UPNP", "STORED_MUSIC" -> "Radio"
        "AUX" -> "AUX"
        "BLUETOOTH" -> "Bluetooth"
        "STANDBY" -> "Standby"
        "INVALID_SOURCE" -> "Idle"
        else -> src.lowercase().replace('_', ' ').replaceFirstChar { it.uppercase() }
    }

    // ------------------------------------------------------------------ Presets tab
    private fun buildPresets(): View = with(ui) {
        val col = column()
        col.add(title("Presets"))
        col.add(text("Each button plays a stream link. Paste a link or search a station, then Save & apply.", 14f, Ui.MUTED))

        searchField = field("Search a station by name").apply {
            imeOptions = EditorInfo.IME_ACTION_SEARCH
            setOnEditorActionListener { _, action, _ ->
                if (action == EditorInfo.IME_ACTION_SEARCH) { doSearch(); true } else false
            }
        }
        val searchRow = row().apply {
            addView(searchField, weight())
            addView(View(this@MainActivity), LinearLayout.LayoutParams(dp(8), 1))
            addView(button("Search") { doSearch() })
        }
        searchResults = LinearLayout(this@MainActivity).apply { orientation = LinearLayout.VERTICAL }
        col.add(card(searchRow, searchResults), top = 12)

        presetsBanner = text("", 14f)
        presetsBanner.visibility = View.GONE
        col.add(presetsBanner, top = 4)

        for (n in 1..6) {
            val number = text("$n", 16f, Color.BLACK, bold = true).apply {
                gravity = Gravity.CENTER
                background = rounded(Ui.ACCENT, 18)
            }
            val label = field("Name (optional)")
            val url = field("Stream link (http://…)").apply {
                textSize = 13f
                typeface = Typeface.MONOSPACE
            }
            val m = text("", 13f, Ui.MUTED).apply { visibility = View.GONE }
            val top = row().apply {
                addView(number, LinearLayout.LayoutParams(dp(36), dp(36)))
                addView(View(this@MainActivity), LinearLayout.LayoutParams(dp(10), 1))
                addView(label, weight())
            }
            val btns = row().apply {
                addView(button("Check") { checkSlot(n) }, weight())
                addView(View(this@MainActivity), LinearLayout.LayoutParams(dp(8), 1))
                addView(button("Clear") {
                    url.setText("")
                    label.setText("")
                    msg(m, "Will be emptied when you tap Save & apply.", Ui.WARN)
                }, weight())
                addView(View(this@MainActivity), LinearLayout.LayoutParams(dp(8), 1))
                addView(button("Play") { playSlot(n) }, weight())
            }
            val c = card(top, url.apply { layoutParams = matchWidth(top = 8) }, btns.apply { layoutParams = matchWidth(top = 8) }, m)
            labelFields.add(label)
            urlFields.add(url)
            slotMsgs.add(m)
            slotCards.add(c)
            col.add(c)
        }
        saveButton = primary("Save & apply") { savePresets() }
        col.add(saveButton, top = 4)
        col.add(button("Reload from the mini PC") { loadPresets() }, top = 8)
        col
    }

    private fun loadPresets() {
        bg({ api.presets() }, { list ->
            slots = list
            list.forEach { s ->
                val i = s.n - 1
                if (i in 0..5) {
                    labelFields[i].setText(s.label)
                    urlFields[i].setText(s.url)
                    labelFields[i].isEnabled = s.editable
                    urlFields[i].isEnabled = s.editable
                    msg(slotMsgs[i], if (!s.present) "This preset isn't in the bridge config." else if (!s.editable) "Set through a variable elsewhere; not editable here." else "")
                    presetButtons[i].text = if (s.label.isNotEmpty()) "${s.n}\n${s.label}" else if (s.url.isNotEmpty()) "${s.n}\n${shortUrl(s.url)}" else "${s.n}\n(empty)"
                }
            }
        }, { msg(presetsBanner, it, Ui.ERROR) })
    }

    private fun shortUrl(u: String) = u.substringAfter("://").substringBefore("/").take(18)

    private fun checkSlot(n: Int) {
        val i = n - 1
        val url = urlFields[i].text.toString().trim()
        msg(slotMsgs[i], "Checking…")
        bg({ api.check(url) }, { r -> showResult(i, r) }, { msg(slotMsgs[i], it, Ui.ERROR) })
    }

    private fun showResult(i: Int, r: JSONObject) {
        if (r.optBoolean("ok")) {
            val u = r.optString("url")
            if (u.isNotEmpty() || urlFields[i].text.isNotEmpty()) urlFields[i].setText(u)
            msg(slotMsgs[i], r.optString("note", "Looks good."), if (r.optBoolean("warn")) Ui.WARN else Ui.OK)
        } else {
            msg(slotMsgs[i], r.optString("error", "Not usable"), Ui.ERROR)
        }
    }

    private fun playSlot(n: Int) {
        val i = n - 1
        val saved = slots.firstOrNull { it.n == n }?.url ?: ""
        if (urlFields[i].text.toString().trim() != saved) {
            msg(slotMsgs[i], "Tap Save & apply first. Play uses the saved link.", Ui.WARN)
            return
        }
        msg(slotMsgs[i], "Sent to the speaker (same as pressing button $n).", Ui.OK)
        sendKey("PRESET_$n")
    }

    private fun savePresets() {
        hideKeyboard()
        val edited = slots.map { s ->
            val i = s.n - 1
            s.copy(url = urlFields[i].text.toString().trim(), label = labelFields[i].text.toString().trim())
        }
        if (edited.isEmpty()) { loadPresets(); return }
        saveButton.isEnabled = false
        saveButton.text = "Checking links & saving…"
        msg(presetsBanner, "")
        bg({ api.save(edited) }, { j ->
            saveButton.isEnabled = true
            saveButton.text = "Save & apply"
            val results = j.optJSONObject("results") ?: JSONObject()
            var bad = 0
            results.keys().forEach { k ->
                val i = (k.toIntOrNull() ?: 0) - 1
                val r = results.getJSONObject(k)
                if (i in 0..5) {
                    if (r.optBoolean("ok")) {
                        if (!r.optBoolean("unchanged")) showResult(i, r) else msg(slotMsgs[i], "")
                    } else {
                        bad++
                        msg(slotMsgs[i], r.optString("error", "Not usable"), Ui.ERROR)
                    }
                }
            }
            val applied = j.optBoolean("applied")
            when {
                applied && !j.optBoolean("bridge_ok", true) ->
                    msg(presetsBanner, "Saved, but restarting the bridge failed: " + j.optString("bridge_out"), Ui.ERROR)
                applied -> msg(presetsBanner,
                    if (bad > 0) "Saved the good links and restarted the bridge. Fix the red ones and save again."
                    else "Saved. The bridge restarted, so the buttons play the new stations now.",
                    if (bad > 0) Ui.WARN else Ui.OK)
                else -> msg(presetsBanner, if (bad > 0) "Nothing saved. Fix the red ones and try again." else "No changes to save.",
                    if (bad > 0) Ui.ERROR else Ui.MUTED)
            }
            val st = j.optJSONObject("state")
            if (st != null) {
                slots = Slot.list(st)
                slots.forEach { s ->
                    val i = s.n - 1
                    if (i in 0..5) presetButtons[i].text =
                        if (s.label.isNotEmpty()) "${s.n}\n${s.label}" else if (s.url.isNotEmpty()) "${s.n}\n${shortUrl(s.url)}" else "${s.n}\n(empty)"
                }
            }
        }, {
            saveButton.isEnabled = true
            saveButton.text = "Save & apply"
            msg(presetsBanner, it, Ui.ERROR)
        })
    }

    private fun doSearch() {
        val q = searchField.text.toString().trim()
        if (q.isEmpty()) return
        hideKeyboard()
        searchResults.removeAllViews()
        searchResults.addView(ui.text("Searching…", 14f, Ui.MUTED))
        bg({ api.search(q) }, { list ->
            searchResults.removeAllViews()
            if (list.isEmpty()) {
                searchResults.addView(ui.text("No MP3/AAC stations found.", 14f, Ui.MUTED))
                return@bg
            }
            list.forEach { st -> searchResults.addView(stationRow(st)) }
        }, {
            searchResults.removeAllViews()
            searchResults.addView(ui.text(it, 14f, Ui.ERROR))
        })
    }

    private fun stationRow(st: Station): View = with(ui) {
        val meta = listOf(st.codec, if (st.bitrate > 0) "${st.bitrate} kbps" else "", st.country,
            if (st.https) "https only?" else "").filter { it.isNotEmpty() }.joinToString(" · ")
        val pick = row().apply {
            addView(text("Put in", 13f, Ui.MUTED).apply { setPadding(0, 0, dp(6), 0) })
            for (n in 1..6) {
                addView(button("$n") {
                    val i = n - 1
                    if (!urlFields[i].isEnabled) return@button
                    urlFields[i].setText(st.url)
                    labelFields[i].setText(st.name)
                    msg(slotMsgs[i], "Filled from search. Tap Save & apply.", Ui.OK)
                    pages[1].post { pages[1].smoothScrollTo(0, slotCards[i].top) }
                }.apply {
                    minWidth = 0
                    minimumWidth = 0
                    setPadding(dp(4), dp(6), dp(4), dp(6))
                }, weight())
            }
        }
        LinearLayout(this@MainActivity).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(0, dp(10), 0, dp(4))
            add(text(st.name, 15f, bold = true))
            add(text(meta, 13f, if (st.https) Ui.WARN else Ui.MUTED))
            add(pick, top = 6)
        }
    }

    // ------------------------------------------------------------------ Speaker tab
    private fun buildSpeaker(): View = with(ui) {
        val col = column()
        col.add(title("Speaker"))
        speakerMsg = text("", 14f).apply { visibility = View.GONE }
        col.add(speakerMsg)

        infoRows = LinearLayout(this@MainActivity).apply { orientation = LinearLayout.VERTICAL }
        col.add(card(text("Details", 15f, bold = true), infoRows), top = 8)

        nameField = field("Speaker name")
        col.add(card(text("Name", 15f, bold = true), nameField.apply { layoutParams = matchWidth(top = 6) },
            button("Rename speaker") {
                val n = nameField.text.toString().trim()
                hideKeyboard()
                bg({ api.rename(n) }, { msg(speakerMsg, "Renamed to \"$n\".", Ui.OK); refreshSpeaker() },
                    { msg(speakerMsg, it, Ui.ERROR) })
            }.apply { layoutParams = matchWidth(top = 8) }))

        hostField = field("192.168.1.28").apply {
            inputType = android.text.InputType.TYPE_CLASS_PHONE
        }
        foundList = LinearLayout(this@MainActivity).apply { orientation = LinearLayout.VERTICAL }
        col.add(card(
            text("Speaker IP address", 15f, bold = true),
            text("The bridge plays your presets on this address. If the speaker got a new IP from the router, find it here.", 13f, Ui.MUTED),
            hostField.apply { layoutParams = matchWidth(top = 8) },
            button("Use this IP") { useHost(hostField.text.toString().trim()) }.apply { layoutParams = matchWidth(top = 8) },
            button("Find the speaker on the network") { findSpeakers() }.apply { layoutParams = matchWidth(top = 8) },
            foundList,
        ))

        serverField = field(Store.DEFAULT_SERVER).apply { setText(store.server) }
        col.add(card(
            text("Mini PC", 15f, bold = true),
            text("Address of the SoundTouch Remote service (IP:port).", 13f, Ui.MUTED),
            serverField.apply { layoutParams = matchWidth(top = 8) },
            button("Save and test") {
                store.server = serverField.text.toString().ifBlank { Store.DEFAULT_SERVER }
                hideKeyboard()
                bg({ api.info() }, { j ->
                    msg(speakerMsg, "Connected to the mini PC (service ${j.optString("version")}, bridge ${j.optString("bridge")}).", Ui.OK)
                    loadPresets()
                    refreshSpeaker()
                }, { msg(speakerMsg, it, Ui.ERROR) })
            }.apply { layoutParams = matchWidth(top = 8) },
        ))
        col
    }

    private fun renderSpeakerTab() {
        val s = speaker
        infoRows.removeAllViews()
        fun line(k: String, v: String) {
            if (v.isEmpty()) return
            val r = ui.row().apply { setPadding(0, ui.dp(6), 0, 0) }
            r.addView(ui.text(k, 14f, Ui.MUTED), LinearLayout.LayoutParams(ui.dp(110), ViewGroup.LayoutParams.WRAP_CONTENT))
            r.addView(ui.text(v, 14f).apply { setTextIsSelectable(true) }, ui.weight())
            infoRows.addView(r)
        }
        if (s == null) {
            line("Status", "Can't reach the mini PC")
        } else {
            line("Status", if (!s.reachable) "Not reachable" else if (s.standby) "Standby" else "On · ${sourceName(s.source)}")
            line("Name", s.name)
            line("Model", s.type)
            line("IP address", s.host)
            line("MAC / ID", formatMac(s.mac.ifEmpty { s.deviceId }))
            line("Firmware", s.firmware)
            line("Wi-Fi", listOf(s.ssid, s.signal, if (s.frequencyMHz > 0) (if (s.frequencyMHz > 4000) "5 GHz" else "2.4 GHz") else "")
                .filter { it.isNotEmpty() }.joinToString(" · "))
            if (!s.reachable && s.error.isNotEmpty()) line("Error", s.error)
            if (!nameField.hasFocus() && nameField.text.isEmpty()) nameField.setText(s.name)
            if (!hostField.hasFocus() && hostField.text.isEmpty()) hostField.setText(s.host)
        }
        line("Mini PC", store.server)
    }

    private fun formatMac(m: String) =
        if (m.length == 12 && m.all { it.isLetterOrDigit() }) m.uppercase().chunked(2).joinToString(":") else m

    private fun findSpeakers() {
        foundList.removeAllViews()
        foundList.addView(ui.text("Scanning the network (about 10 s)…", 14f, Ui.MUTED).apply { setPadding(0, ui.dp(10), 0, 0) })
        bg({ api.discover() }, { list ->
            foundList.removeAllViews()
            if (list.isEmpty()) {
                foundList.addView(ui.text("No SoundTouch found. Is it switched on and on Wi-Fi?", 14f, Ui.ERROR).apply { setPadding(0, ui.dp(10), 0, 0) })
                return@bg
            }
            list.forEach { f ->
                val r = ui.row().apply { setPadding(0, ui.dp(10), 0, 0) }
                r.addView(ui.text("${f.name.ifEmpty { f.type }}\n${f.ip}" + if (f.current) "  (in use)" else "", 14f), ui.weight())
                if (!f.current) r.addView(ui.button("Use") { useHost(f.ip) })
                foundList.addView(r)
            }
        }, {
            foundList.removeAllViews()
            foundList.addView(ui.text(it, 14f, Ui.ERROR))
        })
    }

    private fun useHost(host: String) {
        hideKeyboard()
        if (host.isEmpty()) return
        msg(speakerMsg, "Checking $host and restarting the bridge…")
        bg({ api.setHost(host) }, { j ->
            msg(speakerMsg, if (j.optBoolean("changed")) "The bridge now uses $host." else "The bridge already uses $host.", Ui.OK)
            hostField.setText(host)
            foundList.removeAllViews()
            refreshSpeaker()
        }, { msg(speakerMsg, it, Ui.ERROR) })
    }
}
