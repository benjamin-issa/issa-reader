package com.benjaminissa.issareader.ui

import androidx.compose.ui.graphics.Color
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Grades and shelf colours. Ported from `PersonalTonesTests.swift`. */
class PersonalTonesTest {
    @Test
    fun `every grade Storyteller gives has its colours`() {
        assertEquals(setOf("S", "A", "B", "C", "D", "F"), GradeTone.all.keys)
        assertNull(GradeTone.of("E", isDark = false, isEInk = false))
        assertEquals(hex(0x31983D), GradeTone.of("A", isDark = false, isEInk = false)?.ink)
        assertEquals(hex(0x68C36D), GradeTone.of("A", isDark = true, isEInk = false)?.ink)
    }

    @Test
    fun `in the dark a grade's letter can be read on its circle`() {
        for ((letter, tones) in GradeTone.all) {
            assertTrue(letter, ShelfTint.contrast(tones.second.ink, tones.second.fill) >= 4.5f)
        }
    }

    @Test
    fun `on a panel every grade is black on white`() {
        for (letter in GradeTone.all.keys) {
            val tone = GradeTone.of(letter, isDark = false, isEInk = true)!!
            assertEquals(Color.Black, tone.ink)
            assertEquals(Color.White, tone.fill)
            assertEquals(Color.Black, tone.line)
        }
    }

    @Test
    fun `a shelf's mark can be told from any colour there is`() {
        for (red in 0..255 step 15) for (green in 0..255 step 15) for (blue in 0..255 step 15) {
            val text = "#%02X%02X%02X".format(red, green, blue)
            val tint = ShelfTint.of(text)!!
            assertTrue(text, ShelfTint.contrast(tint.fill, tint.ink) >= 4.5f)
        }
    }

    @Test
    fun `a colour as the server writes it, and what is not one`() {
        assertEquals(hex(0x31983D), ShelfTint.of("#31983D")?.fill)
        assertEquals(hex(0x31983D), ShelfTint.of("31983d")?.fill)
        assertEquals(hex(0xFFAA00), ShelfTint.of("#fa0")?.fill)
        assertNotEquals(Color.White, ShelfTint.of("#FFFFFF")?.ink)
        for (text in listOf(null, "", "red", "#12345", "rgb(1,2,3)", "+12345")) assertNull(text, ShelfTint.of(text))
    }
}
