package com.benjaminissa.issareader.app.ui.personal

import com.benjaminissa.issareader.app.model.Allowed
import com.benjaminissa.issareader.core.model.Permissions
import com.benjaminissa.issareader.core.model.ReadAlongState
import com.benjaminissa.issareader.core.model.Shelf
import com.benjaminissa.issareader.core.model.ShelfIcon
import com.benjaminissa.issareader.core.model.ShelfRule
import com.benjaminissa.issareader.core.model.User
import com.benjaminissa.issareader.core.sync.ShelfModel
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PersonalPartsTest {
    /** Every picture Storyteller offers a shelf has a drawing here, and so do the two for a shelf with none. */
    @Test
    fun `every shelf picture has a drawing`() {
        val needed = ShelfIcon.symbols.values + ShelfIcon.symbol(Shelf("1", "Chosen")) + ShelfIcon.symbol(Shelf("2", "Smart", filter = ShelfRule.Group()))
        assertEquals(emptyList<String>(), needed.filter { it !in shelfDrawings })
    }

    private fun state(isMade: Boolean = false, work: ReadAlongState.Work? = null, canBeMade: Boolean = false, isUnfinished: Boolean = false) =
        ReadAlongState(isMade, work, isUnfinished, canBeMade, summary = null)

    /** The card is there when it says something the reader can use, and never as an empty frame. */
    @Test
    fun `the card shows only when it has something to say`() {
        assertFalse("no halves to match", showsReadAlong(state(), canMake = true, isWorking = false))
        assertTrue("both halves", showsReadAlong(state(canBeMade = true), canMake = true, isWorking = false))
        assertFalse("both halves, and no permission", showsReadAlong(state(canBeMade = true), canMake = false, isWorking = false))
        assertTrue("one is being made", showsReadAlong(state(work = ReadAlongState.Work.Waiting), canMake = false, isWorking = true))
        assertFalse("made, with no grade and nothing to do", showsReadAlong(state(isMade = true), canMake = false, isWorking = false))
    }

    @Test
    fun `an account is offered what it may do`() {
        fun user(list: Boolean, process: Boolean, readOnly: Boolean? = null) =
            User("1", permissions = Permissions(bookList = list, bookProcess = process), readOnly = readOnly)
        val shelves = ShelfModel.State(shelves = emptyList())
        assertEquals(Allowed(shelves = true, changes = true, readAlongs = true), Allowed.of(user(list = true, process = true), shelves))
        assertEquals("no permission to make them", false, Allowed.of(user(list = true, process = false), shelves).readAlongs)
        assertEquals("a server with no shelves", false, Allowed.of(user(list = true, process = true), ShelfModel.State()).shelves)
        val shown = Allowed.of(user(list = true, process = true, readOnly = true), shelves)
        assertEquals("a demonstration account looks and changes nothing", Allowed(shelves = true, changes = false, readAlongs = false), shown)
    }

    @Test
    fun `a typed number is read, whatever it is typed with`() {
        assertEquals(1.5, typedNumber("1.5")!!, 0.0)
        assertEquals(1.5, typedNumber("1,5")!!, 0.0)
        assertEquals(200.0, typedNumber(" 200 ")!!, 0.0)
        assertEquals("in Arabic's digits", 20.5, typedNumber("٢٠٫٥")!!, 0.0)
        for (none in listOf("", ".", "ten", "1.2.3", "-", "NaN", "Infinity")) assertEquals(none, null, typedNumber(none))
        for (number in listOf(0.0, 1.0, 1.5, 200.0, 12345.25)) assertEquals(number, typedNumber(boxText(number, isWhole = false))!!, 0.0)
    }
}
