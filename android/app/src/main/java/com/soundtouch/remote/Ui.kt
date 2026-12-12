package com.soundtouch.remote

import android.app.Activity
import android.content.res.ColorStateList
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.text.InputType
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.Button
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.ScrollView
import android.widget.TextView

/** Shared look for all screens (dark theme, rounded cards, no libraries). */
class Ui(private val a: Activity) {
    companion object {
        val BG = Color.parseColor("#111418")
        val CARD = Color.parseColor("#1B2027")
        val FG = Color.parseColor("#E8EAED")
        val MUTED = Color.parseColor("#8A939E")
        val ACCENT = Color.parseColor("#4FC3F7")
        val GREEN = Color.parseColor("#43A047")
        val BUTTON = Color.parseColor("#2A313A")
        val ERROR = Color.parseColor("#EF9A9A")
        val OK = Color.parseColor("#81C784")
        val WARN = Color.parseColor("#FFB74D")
        val FIELD = Color.parseColor("#0D1014")
    }

    fun dp(v: Int): Int = (v * a.resources.displayMetrics.density).toInt()

    fun rounded(color: Int, radiusDp: Int, strokeColor: Int? = null) = GradientDrawable().apply {
        setColor(color)
        cornerRadius = dp(radiusDp).toFloat()
        if (strokeColor != null) setStroke(dp(1), strokeColor)
    }

    fun text(s: CharSequence, size: Float = 15f, color: Int = FG, bold: Boolean = false) =
        TextView(a).apply {
            text = s
            textSize = size
            setTextColor(color)
            setLineSpacing(0f, 1.15f)
            if (bold) typeface = Typeface.DEFAULT_BOLD
        }

    fun title(s: String) = text(s, 24f, bold = true).apply { setPadding(0, 0, 0, dp(8)) }

    fun button(label: String, onClick: () -> Unit) = Button(a).apply {
        text = label
        isAllCaps = false
        textSize = 15f
        setTextColor(FG)
        background = rounded(BUTTON, 10)
        stateListAnimator = null
        setPadding(dp(12), dp(10), dp(12), dp(10))
        minHeight = dp(46)
        minimumHeight = dp(46)
        setOnClickListener { onClick() }
    }

    fun primary(label: String, onClick: () -> Unit) = button(label, onClick).apply {
        setTextColor(Color.BLACK)
        typeface = Typeface.DEFAULT_BOLD
        background = rounded(ACCENT, 12)
        minHeight = dp(52)
        minimumHeight = dp(52)
    }

    fun danger(label: String, onClick: () -> Unit) = button(label, onClick).apply {
        setTextColor(ERROR)
    }

    fun field(hint: String, password: Boolean = false, number: Boolean = false) = EditText(a).apply {
        this.hint = hint
        setHintTextColor(MUTED)
        setTextColor(FG)
        textSize = 16f
        isSingleLine = true
        background = rounded(FIELD, 10, Color.parseColor("#333A44"))
        setPadding(dp(12), dp(12), dp(12), dp(12))
        inputType = when {
            number -> InputType.TYPE_CLASS_NUMBER
            password -> InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD
            else -> InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
        }
    }

    fun spinner() = ProgressBar(a).apply {
        isIndeterminate = true
        indeterminateTintList = ColorStateList.valueOf(ACCENT)
    }

    fun card(vararg children: View) = LinearLayout(a).apply {
        orientation = LinearLayout.VERTICAL
        background = rounded(CARD, 16)
        setPadding(dp(14), dp(14), dp(14), dp(14))
        children.forEach { add(it) }
        layoutParams = matchWidth(bottom = 12)
    }

    fun column(padTop: Int = 20) = LinearLayout(a).apply {
        orientation = LinearLayout.VERTICAL
        setPadding(dp(16), dp(padTop), dp(16), dp(24))
    }

    fun row() = LinearLayout(a).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
    }

    fun scroll(content: View) = ScrollView(a).apply {
        setBackgroundColor(BG)
        isFillViewport = true
        addView(content)
    }

    fun matchWidth(top: Int = 0, bottom: Int = 0) = LinearLayout.LayoutParams(
        ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT
    ).apply {
        topMargin = dp(top)
        bottomMargin = dp(bottom)
    }

    fun weight(w: Float = 1f) =
        LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, w)

    /** addView with full width and a small top gap. */
    fun LinearLayout.add(v: View, top: Int = 0): LinearLayout {
        if (v.layoutParams == null || top > 0) v.layoutParams = matchWidth(top = top)
        addView(v)
        return this
    }

    fun signalBars(rssi: Int) = when {
        rssi > -55 -> "▂▄▆█"
        rssi > -67 -> "▂▄▆"
        rssi > -78 -> "▂▄"
        else -> "▂"
    }
}
