package com.benjaminissa.issareader.app.ui.history

import android.content.Context
import android.text.format.DateFormat
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Date
import java.util.Locale

/**
 * The history's days and times, by the reader's own clock.
 *
 * @param time a moment as the device writes one: "10:57 PM", or "22:57".
 */
internal class HistoryTime(
    private val now: Double,
    private val zone: ZoneId = ZoneId.systemDefault(),
    private val locale: Locale = Locale.getDefault(),
    private val time: (Double) -> String,
) {
    constructor(context: Context, now: Double) : this(
        now,
        time = { DateFormat.getTimeFormat(context).format(Date(it.toLong())) },
    )

    fun date(at: Double): LocalDate = Instant.ofEpochMilli(at.toLong()).atZone(zone).toLocalDate()

    fun clock(at: Double): String = time(at)

    /** "Today", "Yesterday", "Sunday 27 December". */
    fun day(at: Double): String {
        val date = date(at)
        val today = date(now)
        return when (date) {
            today -> "Today"
            today.minusDays(1) -> "Yesterday"
            else -> DateTimeFormatter.ofPattern(DateFormat.getBestDateTimePattern(locale, "EEEEdMMMM"), locale).format(date)
        }
    }

    /** "10:41 – 11:27 PM": the half of the day once, where both are in it. */
    fun range(from: Double, to: Double): String {
        val first = clock(from)
        val last = clock(to)
        if (first == last) return first
        val half = last.takeLastWhile { !it.isDigit() }
        val short = if (half.isNotBlank() && first.endsWith(half)) first.dropLast(half.length) else first
        return "$short – $last"
    }

    /** When a place was last saved, to follow "Last saved there": "just now", "yesterday, 11:27 PM". */
    fun lastSaved(at: Double): String {
        if (now - at < 60_000) return "just now"
        val day = day(at)
        val inSentence = if (day == "Today" || day == "Yesterday") day.lowercase(Locale.ROOT) else day
        return "$inSentence, ${clock(at)}"
    }
}
