package com.benjaminissa.issareader.app.ui.personal

import androidx.activity.ComponentActivity
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.state.ToggleableState
import androidx.compose.ui.test.hasAnyAncestor
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.longClick
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTextReplacement
import androidx.compose.ui.test.performTouchInput
import com.benjaminissa.issareader.app.model.AppModel
import com.benjaminissa.issareader.app.ui.fixture.AppDriver
import com.benjaminissa.issareader.app.ui.fixture.FixtureLibrary
import com.benjaminissa.issareader.app.ui.fixture.Storyteller3
import com.benjaminissa.issareader.core.IssaJson
import java.util.concurrent.CountDownLatch
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * What a tap on the screens Storyteller 3 brought (1.15.0) reaches, read back
 * from the server's side: the whole app in front of [Storyteller3]. Each list
 * is pressed on a middle row and on the last, and the test says which book,
 * shelf or rule was changed and that no other was (AGENTS.md, "Tests").
 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = "w402dp-h1600dp-xxhdpi")
class PersonalFlowTest {
    @get:Rule val compose = createAndroidComposeRule<ComponentActivity>()

    @get:Rule val temp = TemporaryFolder()

    private val driver by lazy { AppDriver(compose, temp.root, "build/sweep/personal-timed-out.png") }
    private val server = Storyteller3()

    private fun launch(server: Storyteller3? = this.server): AppModel {
        val app = driver.launch(signedIn = true, storyteller3 = server).app
        if (server != null) driver.waitFor { app.shelves.state.value.shelves != null }
        driver.tab("Library")
        return app
    }

    private fun AppModel.page(book: String) {
        requestBook(book, AppModel.PendingBook.Destination.DETAILS)
        driver.waitForNode(hasTestTag("screen.bookDetail"))
        driver.settle()
    }

    private fun press(tag: String) {
        compose.onNodeWithTag(tag).performClick()
        driver.settle()
    }

    private fun changes(path: String) = synchronized(server) { server.changes.filter { path in it.first } }

    // Shelves

    private fun tick(row: String, uuid: String, book: String, isOn: Boolean) {
        val app = launch()
        val before = SHELVES.associateWith(server::booksOn)
        app.page(book)
        compose.onNodeWithTag("bookDetail.editShelves").performScrollTo()
        press("bookDetail.editShelves")
        driver.waitForNode(hasTestTag("shelves.row.$row"))
        press("shelves.row.$row")
        driver.waitFor { (book in server.booksOn(uuid)) == isOn }
        val after = SHELVES.associateWith(server::booksOn)
        assertEquals("only $row changed", before - uuid, after - uuid)
        assertEquals("and only by this book", before.getValue(uuid) - book, after.getValue(uuid) - book)
        // Only the books were sent: the name, the picture and the colour are left alone.
        assertEquals(setOf("books"), IssaJson.parseToJsonElement(changes("/shelves/").single().second).jsonObject.keys)
        driver.waitFor {
            compose.onNodeWithTag("shelves.row.$row").fetchSemanticsNode().config.getOrNull(SemanticsProperties.ToggleableState) ==
                if (isOn) ToggleableState.On else ToggleableState.Off
        }
    }

    @Test
    fun `a tick on the middle shelf puts the book on that shelf alone`() =
        tick("Rainy afternoons", Storyteller3.RAINY, Storyteller3.PRIDE, isOn = true)

    @Test
    fun `a tick on the last shelf takes the book off that shelf alone`() =
        tick("Book club", Storyteller3.CLUB, Storyteller3.PRIDE, isOn = false)

    @Test
    fun `a new shelf made from a book holds that book`() {
        launch().page(Storyteller3.DRACULA)
        press("bookDetail.editShelves")
        press("shelves.new")
        compose.onNodeWithTag("newShelf.name").performTextInput("  Autumn  ")
        driver.settle()
        press("newShelf.next")
        driver.waitFor { server.shelfNamed("Autumn") != null }
        assertEquals(listOf(Storyteller3.DRACULA), server.booksOn(server.shelfNamed("Autumn")!!.getValue("uuid").jsonPrimitive.content))
    }

    @Test
    fun `a name that is taken cannot be used again`() {
        launch().page(Storyteller3.DRACULA)
        press("bookDetail.editShelves")
        press("shelves.new")
        compose.onNodeWithTag("newShelf.name").performTextInput("favourites")
        driver.settle()
        assertTrue(driver.exists(hasText("You already have a shelf called “favourites”.")))
        press("newShelf.next")
        assertEquals(emptyList<Any>(), changes("/shelves"))
    }

    private fun takeOff(uuid: String, index: Int) {
        launch()
        driver.openShelf(uuid)
        val before = server.booksOn(uuid)
        val book = before[index]
        compose.onNodeWithTag("cell.book.$book").performTouchInput { longClick() }
        driver.settle()
        compose.onNode(hasText("Remove from shelf")).performClick()
        driver.waitFor { book !in server.booksOn(uuid) }
        assertEquals(before - book, server.booksOn(uuid))
        driver.waitFor { !driver.exists(hasTestTag("cell.book.$book")) }
    }

    @Test
    fun `the middle book of a shelf comes off it`() = takeOff(Storyteller3.FAVOURITES, 1)

    @Test
    fun `the last book of a shelf comes off it`() = takeOff(Storyteller3.FAVOURITES, 2)

    @Test
    fun `a book is not taken off a shelf its rules put it on`() {
        launch()
        driver.openShelf(Storyteller3.GOTHIC)
        compose.onNodeWithTag("cell.book.${Storyteller3.DRACULA}").performTouchInput { longClick() }
        driver.settle()
        assertTrue(driver.exists(hasText("Edit shelves…")))
        assertFalse(driver.exists(hasText("Remove from shelf")))
    }

    private fun choose(index: Int) {
        val app = launch()
        driver.openShelf(Storyteller3.CLUB)
        press("shelf.options")
        compose.onNode(hasText("Choose books…")).performClick()
        driver.waitForNode(hasTestTag("chooseBooks.row"))
        driver.settle()
        val rows = compose.onAllNodesWithTag("chooseBooks.row")
        val labels = rows.fetchSemanticsNodes().map { node ->
            (node.config.getOrNull(SemanticsProperties.Text).orEmpty().map { it.text } + node.config.getOrNull(SemanticsProperties.ContentDescription).orEmpty()).joinToString(" ")
        }
        assertEquals(6, labels.size)
        assertTrue("a row reads out something before its title: $labels", labels.all { label -> app.books.any { label.startsWith(it.title) } })
        val at = if (index < 0) labels.lastIndex else index
        val book = app.books.first { it.title in labels[at] }
        val before = server.booksOn(Storyteller3.CLUB)
        rows[at].performClick()
        driver.settle()
        press("chooseBooks.done")
        driver.waitFor { (book.uuid in server.booksOn(Storyteller3.CLUB)) != (book.uuid in before) }
        assertEquals(before.toSet() - book.uuid, server.booksOn(Storyteller3.CLUB).toSet() - book.uuid)
    }

    @Test
    fun `choosing the middle book changes that book alone`() = choose(3)

    @Test
    fun `choosing the last book changes that book alone`() = choose(-1)

    @Test
    fun `a shelf is renamed, and nothing else of it is sent`() {
        launch()
        driver.openShelf(Storyteller3.RAINY)
        press("shelf.options")
        compose.onNode(hasText("Rename…")).performClick()
        driver.settle()
        compose.onNodeWithTag("shelf.newName").performTextReplacement("Stormy afternoons")
        driver.settle()
        press("shelf.rename")
        driver.waitFor { server.shelfNamed("Stormy afternoons") != null }
        assertEquals("""{"name":"Stormy afternoons"}""", changes("/shelves/${Storyteller3.RAINY}").single().second)
    }

    @Test
    fun `a shelf is deleted, and the others stay`() {
        val app = launch()
        driver.openShelf(Storyteller3.RAINY)
        press("shelf.options")
        compose.onNode(hasText("Delete shelf…")).performClick()
        driver.settle()
        assertTrue("it is asked about first", changes("/shelves/").isEmpty())
        press("dialog.confirm")
        driver.waitFor { changes("/shelves/").isNotEmpty() }
        assertEquals("DELETE /api/v2/shelves/${Storyteller3.RAINY}", changes("/shelves/").single().first)
        driver.waitFor { app.shelves.state.value.shelves?.map { it.uuid } == listOf(Storyteller3.FAVOURITES, Storyteller3.CLUB, Storyteller3.GOTHIC) }
        driver.waitForNode(hasTestTag("rail.shelves"))
    }

    /** The answer took the page that was showing with it, whichever it was. */
    @Test
    fun `a shelf deleted after the reader went on leaves them where they are`() {
        val app = launch()
        driver.openShelf(Storyteller3.FAVOURITES)
        server.hold = CountDownLatch(1)
        press("shelf.options")
        compose.onNode(hasText("Delete shelf…")).performClick()
        driver.settle()
        press("dialog.confirm")
        driver.waitFor { changes("/shelves/").isNotEmpty() }
        press("cell.book.${Storyteller3.PRIDE}")
        driver.waitForNode(hasTestTag("screen.bookDetail"))
        server.hold!!.countDown()
        driver.waitFor { app.shelves.state.value.shelf(Storyteller3.FAVOURITES) == null }
        driver.settle()
        assertTrue("the book's page went with the shelf", driver.exists(hasTestTag("screen.bookDetail")))
    }

    @Test
    fun `a tick refused after the sheet is shut is still said to have failed`() {
        val app = launch()
        app.page(Storyteller3.PRIDE)
        server.hold = CountDownLatch(1)
        server.refusesShelves = true
        compose.onNodeWithTag("bookDetail.editShelves").performScrollTo()
        press("bookDetail.editShelves")
        press("shelves.row.Rainy afternoons")
        driver.waitFor { changes("/shelves/").isNotEmpty() }
        androidx.test.espresso.Espresso.pressBack()
        driver.waitFor { !driver.exists(hasTestTag("screen.editShelves")) }
        server.hold!!.countDown()
        driver.waitForNode(hasText("That didn’t work"))
        assertFalse(Storyteller3.PRIDE in app.shelves.state.value.shelf(Storyteller3.RAINY)!!.bookUuids)
    }

    @Test
    fun `books to choose from are found with or without their accents`() {
        launch()
        driver.openShelf(Storyteller3.CLUB)
        press("shelf.options")
        compose.onNode(hasText("Choose books…")).performClick()
        driver.waitForNode(hasTestTag("chooseBooks.row"))
        compose.onNode(hasSetTextAction() and hasAnyAncestor(hasTestTag("screen.chooseBooks"))).performTextInput("drácula")
        driver.settle()
        assertEquals(1, compose.onAllNodesWithTag("chooseBooks.row").fetchSemanticsNodes().size)
        assertTrue(driver.exists(hasText("Dracula")))
    }

    // Rules

    private fun rulesOf(shelf: String) = server.shelf(shelf).getValue("filter").jsonObject.getValue("children").jsonArray

    private fun openRules() {
        launch()
        driver.openShelf(Storyteller3.GOTHIC)
        press("shelf.editRules")
        driver.waitForNode(hasTestTag("screen.shelfRules"))
    }

    private fun removeRule(index: Int, tag: String) {
        openRules()
        val before = rulesOf(Storyteller3.GOTHIC)
        press("rules.row.$index")
        driver.waitForNode(hasTestTag(tag))
        press(tag)
        driver.waitForNode(hasTestTag("rules.save"))
        press("rules.save")
        driver.waitFor { rulesOf(Storyteller3.GOTHIC).size == before.size - 1 }
        assertEquals(before.filterIndexed { at, _ -> at != index }, rulesOf(Storyteller3.GOTHIC).toList())
    }

    @Test
    fun `removing a middle rule leaves every other as it was`() = removeRule(1, "rule.remove")

    @Test
    fun `removing the last rule, a group of them, leaves every other as it was`() = removeRule(3, "rules.removeGroup")

    @Test
    fun `a rule inside a group is changed in its own place`() {
        openRules()
        val before = rulesOf(Storyteller3.GOTHIC)
        press("rules.row.3")
        driver.waitForNode(hasTestTag("rules.row.3.1"))
        press("rules.row.3.1")
        driver.waitForNode(hasTestTag("rule.remove"))
        press("rule.remove")
        driver.waitForNode(hasTestTag("rules.removeGroup"))
        compose.onNodeWithTag("screen.ruleGroup").assertExists()
        androidx.test.espresso.Espresso.pressBack()
        driver.waitForNode(hasTestTag("rules.save"))
        press("rules.save")
        driver.waitFor { rulesOf(Storyteller3.GOTHIC) != before }
        val after = rulesOf(Storyteller3.GOTHIC)
        assertEquals(before.take(3), after.take(3))
        assertEquals(before[3].jsonObject.getValue("children").jsonArray.take(1), after[3].jsonObject.getValue("children").jsonArray.toList())
    }

    @Test
    fun `a new smart shelf starts with no rules and saves the one added`() {
        launch()
        driver.scrollTo(hasTestTag("rail.shelves"))
        compose.onAllNodes(hasText("See all") and hasAnyAncestor(hasTestTag("rail.shelves")))[0].performClick()
        driver.waitForNode(hasTestTag("screen.shelves"))
        press("shelves.new")
        compose.onNodeWithTag("newShelf.name").performTextInput("Short ones")
        compose.onNode(hasText("Fill it with rules")).performClick()
        driver.settle()
        press("newShelf.next")
        driver.waitForNode(hasTestTag("rules.add"))
        press("rules.add")
        compose.onNodeWithTag("rules.field.pageCount").performScrollTo()
        press("rules.field.pageCount")
        driver.waitForNode(hasTestTag("rule.number"))
        compose.onNodeWithTag("rule.number").performTextReplacement("200")
        driver.settle()
        androidx.test.espresso.Espresso.pressBack()
        driver.waitForNode(hasTestTag("rules.save"))
        press("rules.save")
        driver.waitFor { server.shelfNamed("Short ones") != null }
        val made = server.shelfNamed("Short ones")!!
        val rule = made.getValue("filter").jsonObject.getValue("children").jsonArray.single().jsonObject
        assertEquals(JsonPrimitive("pageCount"), rule["field"])
        assertEquals("200", rule.getValue("value").jsonPrimitive.content.removeSuffix(".0"))
        // And the reader is taken to it.
        driver.waitForNode(hasTestTag("content.shelf"))
    }

    // Ratings

    private fun score(category: String, id: String) {
        launch().page(Storyteller3.TIME_WAR)
        val before = server.rating(Storyteller3.TIME_WAR)!!.getValue("dimensions").jsonObject
        press("bookDetail.editRating")
        compose.onNodeWithContentDescription("$category, 2 stars").performScrollTo().performClick()
        driver.settle()
        press("rating.save")
        driver.waitFor { server.rating(Storyteller3.TIME_WAR)!!.getValue("dimensions").jsonObject != before }
        val after = server.rating(Storyteller3.TIME_WAR)!!
        assertEquals("2", after.getValue("dimensions").jsonObject.getValue(id).jsonPrimitive.content.removeSuffix(".0"))
        assertEquals("no other score moved", before - id, after.getValue("dimensions").jsonObject - id)
        assertEquals("nor the review", "Two rivals", after.getValue("review").jsonPrimitive.content.take(10))
    }

    @Test
    fun `a score in the middle category changes that one`() = score("Prose", "prose")

    @Test
    fun `a score in the last category changes that one`() = score("World building", "world")

    @Test
    fun `stars tapped and tapped again leave no rating behind`() {
        val app = launch()
        app.page(Storyteller3.DRACULA)
        compose.onNodeWithContentDescription("Rate 4 stars").performClick()
        driver.waitFor { server.rating(Storyteller3.DRACULA)?.get("rating")?.jsonPrimitive?.content?.startsWith("4") == true }
        compose.onNodeWithContentDescription("Rate 4 stars").performClick()
        driver.waitFor { changes("/rating").any { it.first.startsWith("DELETE") } }
        assertNull("the server has none", server.rating(Storyteller3.DRACULA))
        assertNull(app.ratings[Storyteller3.DRACULA])
    }

    /** The whole of it was deleted once, the review and every score with the stars. */
    @Test
    fun `stars cleared on a reviewed book leave its review and its scores`() {
        val app = launch()
        driver.waitFor { app.ratings[Storyteller3.TIME_WAR] != null }
        val before = server.rating(Storyteller3.TIME_WAR)!!
        runBlocking { app.setRating(null, app.bookByUuid.getValue(Storyteller3.TIME_WAR)) }
        driver.waitFor { changes("/rating").isNotEmpty() }
        driver.settle()
        val after = server.rating(Storyteller3.TIME_WAR)!!
        assertEquals(before["review"], after["review"])
        assertEquals(before["dimensions"], after["dimensions"])
        assertTrue(changes("/rating").none { it.first.startsWith("DELETE") })
    }

    /** A widget or a link opened its book, and took the page and the words on it away. */
    @Test
    fun `a book asked for from outside waits for a review being written`() {
        val app = launch()
        app.page(Storyteller3.TIME_WAR)
        press("bookDetail.editRating")
        compose.onNodeWithTag("rating.review").performTextReplacement("Half a thought")
        driver.settle()
        app.requestBook(Storyteller3.DRACULA, AppModel.PendingBook.Destination.DETAILS)
        driver.settle()
        assertTrue("the words went", driver.exists(hasText("Half a thought")))
        press("rating.save")
        driver.waitFor { server.rating(Storyteller3.TIME_WAR)?.get("review") == JsonPrimitive("Half a thought") }
        driver.waitForNode(hasText("Dracula") and hasAnyAncestor(hasTestTag("screen.bookDetail")))
    }

    @Test
    fun `a review changed sends the review, and the stars and scores stay`() {
        launch().page(Storyteller3.TIME_WAR)
        press("bookDetail.editRating")
        compose.onNodeWithTag("rating.review").performTextReplacement("Better still the second time.")
        driver.settle()
        press("rating.save")
        driver.waitFor { server.rating(Storyteller3.TIME_WAR)?.get("review") == JsonPrimitive("Better still the second time.") }
        val sent = IssaJson.parseToJsonElement(changes("/rating").last().second).jsonObject
        assertEquals("only what changed is sent", setOf("review"), sent.keys)
        val kept = server.rating(Storyteller3.TIME_WAR)!!
        assertEquals("4.5", kept.getValue("rating").jsonPrimitive.content)
        assertEquals(5, kept.getValue("dimensions").jsonObject.size)
    }

    // The read-along card

    @Test
    fun `a read-along is asked for, and stopped, for the book on the page`() {
        launch().page(Storyteller3.TIME_WAR)
        compose.onNodeWithTag("readAlong.Create read-along").performScrollTo()
        press("readAlong.Create read-along")
        driver.waitFor { changes("/process").isNotEmpty() }
        assertEquals("POST /api/v2/books/${Storyteller3.TIME_WAR}/process", changes("/process").single().first)
        driver.waitForNode(hasTestTag("readAlong.Stop"))
        press("readAlong.Stop")
        driver.waitFor { changes("/process").size == 2 }
        assertEquals("DELETE /api/v2/books/${Storyteller3.TIME_WAR}/process", changes("/process").last().first)
    }

    @Test
    fun `without the permission nothing offers to make one, and the grade still shows`() {
        val app = launch(Storyteller3(canMakeReadAlongs = false))
        app.page(Storyteller3.TIME_WAR)
        assertFalse("not made, and nothing to do about it", driver.exists(hasTestTag("bookDetail.readAlong")))
        app.page(FixtureLibrary.READALONG_UUID)
        assertTrue(driver.exists(hasTestTag("bookDetail.grade")))
        assertFalse(driver.exists(hasTestTag("readAlong.options")))
    }

    // Statuses of the server's own

    private fun chooseStatus(name: String) {
        val app = launch()
        app.page(Storyteller3.DRACULA)
        compose.onNodeWithContentDescription("Change reading status").performClick()
        driver.settle()
        compose.onNode(hasText(name)).performClick()
        driver.waitFor { app.bookByUuid[Storyteller3.DRACULA]?.status?.name == name }
        driver.waitFor { changes("/status").isNotEmpty() }
        val sent = changes("/status").single()
        assertTrue(sent.first, Storyteller3.DRACULA in sent.first || Storyteller3.DRACULA in sent.second)
        assertTrue(sent.second, "status-$name" in sent.second)
        assertEquals("no other book moved", "Did not finish", app.bookByUuid[Storyteller3.FRANKENSTEIN]?.status?.name)
    }

    @Test
    fun `a status of the server's own in the middle of the list is chosen`() = chooseStatus("Did not finish")

    @Test
    fun `the last status in the list is chosen`() = chooseStatus("Lent out")

    // Storyteller 2

    @Test
    fun `Storyteller 2 shows none of what it does not have`() {
        val app = launch(server = null)
        assertNull(app.shelves.state.value.shelves)
        assertFalse(driver.exists(hasTestTag("rail.shelves")))
        app.page(FixtureLibrary.READALONG_UUID)
        for (tag in listOf("bookDetail.editShelves", "bookDetail.grade")) assertFalse(tag, driver.exists(hasTestTag(tag)))
        assertTrue("the stars are there", driver.exists(hasTestTag("bookDetail.editRating")))
    }

    private companion object {
        val SHELVES = listOf(Storyteller3.FAVOURITES, Storyteller3.RAINY, Storyteller3.CLUB, Storyteller3.GOTHIC)
    }
}
