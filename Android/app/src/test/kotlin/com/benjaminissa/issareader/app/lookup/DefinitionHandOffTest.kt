package com.benjaminissa.issareader.app.lookup

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.ComponentName
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ActivityInfo
import androidx.core.content.IntentCompat
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import java.io.File
import javax.xml.parsers.DocumentBuilderFactory

/** "Open in another app": which request is sent, in what order, and what happens when nobody takes it. */
@RunWith(RobolectricTestRunner::class)
class DefinitionHandOffTest {
    /** An activity, as the reader's is: only one may start another without a task of its own. */
    private val activity: Activity = Robolectric.buildActivity(Activity::class.java).get()
    private val asked = mutableListOf<Intent>()
    private val sent = mutableListOf<Intent>()

    private fun isDefine(intent: Intent) = intent.action == Intent.ACTION_DEFINE
    private fun isTyped(intent: Intent) = intent.type == "text/plain"

    /** A phone whose apps answer the requests [answers] says yes to. */
    private fun handOff(refusing: (Intent) -> RuntimeException? = { null }, answers: (Intent) -> Boolean): DefinitionHandOff =
        DefinitionHandOff(
            answers = {
                asked += it
                answers(it)
            },
            start = {
                sent += it
                refusing(it)?.let { failure -> throw failure }
            },
        )

    // The order

    @Test
    fun `with everything on offer, a dictionary is asked first and without a type`() {
        assertTrue(handOff { true }.open("rabbit"))
        val only = sent.single()
        assertEquals(Intent.ACTION_DEFINE, only.action)
        assertNull(only.type)
        assertEquals("rabbit", only.getStringExtra(Intent.EXTRA_TEXT))
        assertEquals("nobody else is asked", 1, asked.size)
    }

    @Test
    fun `a dictionary that names its type is asked second`() {
        assertTrue(handOff { isDefine(it) && isTyped(it) }.open("rabbit"))
        val only = sent.single()
        assertEquals(Intent.ACTION_DEFINE, only.action)
        assertEquals("text/plain", only.type)
        assertEquals("rabbit", only.getStringExtra(Intent.EXTRA_TEXT))
        assertEquals(2, asked.size)
    }

    @Test
    fun `the apps that take selected text come last, in a chooser, and may not change the word`() {
        assertTrue(handOff { !isDefine(it) }.open("rabbit"))
        val chooser = sent.single()
        assertEquals(Intent.ACTION_CHOOSER, chooser.action)
        val inside = checkNotNull(IntentCompat.getParcelableExtra(chooser, Intent.EXTRA_INTENT, Intent::class.java))
        assertEquals(Intent.ACTION_PROCESS_TEXT, inside.action)
        assertEquals("text/plain", inside.type)
        assertEquals("rabbit", inside.getCharSequenceExtra(Intent.EXTRA_PROCESS_TEXT).toString())
        assertTrue(inside.getBooleanExtra(Intent.EXTRA_PROCESS_TEXT_READONLY, false))
        assertEquals(listOf(Intent.ACTION_DEFINE, Intent.ACTION_DEFINE, Intent.ACTION_PROCESS_TEXT), asked.map { it.action })
    }

    // Nobody there

    @Test
    fun `with nobody to ask, nothing is offered and nothing is sent`() {
        val handOff = handOff { false }
        assertFalse(handOff.isOffered())
        assertFalse(handOff.open("rabbit"))
        assertEquals(emptyList<Intent>(), sent)
    }

    @Test
    fun `any one of the three is enough to offer it, and offering it sends nothing`() {
        assertTrue(handOff { isDefine(it) && !isTyped(it) }.isOffered())
        assertTrue(handOff { isDefine(it) && isTyped(it) }.isOffered())
        assertTrue(handOff { !isDefine(it) }.isOffered())
        assertEquals(emptyList<Intent>(), sent)
    }

    @Test
    fun `an app that is gone by the time it is asked gives way to the next`() {
        val handOff = handOff(refusing = { if (isDefine(it)) ActivityNotFoundException() else null }) { true }
        assertTrue(handOff.open("rabbit"))
        assertEquals(listOf(Intent.ACTION_DEFINE, Intent.ACTION_DEFINE, Intent.ACTION_CHOOSER), sent.map { it.action })
    }

    @Test
    fun `an app that will not be asked by this one gives way to the next`() {
        val handOff = handOff(refusing = { if (isDefine(it) && !isTyped(it)) SecurityException() else null }) { true }
        assertTrue(handOff.open("rabbit"))
        assertEquals(listOf(null, "text/plain"), sent.map { it.type })
    }

    @Test
    fun `all of them gone is an answer, not a crash`() {
        assertFalse(handOff(refusing = { ActivityNotFoundException() }) { true }.open("rabbit"))
        assertEquals(3, sent.size)
    }

    // The phone's own package manager

    /** An app on the phone with one activity, answering what [filter] says. */
    private fun install(packageName: String, exported: Boolean = true, filter: IntentFilter) {
        val component = ComponentName(packageName, "$packageName.Look")
        val packages = shadowOf(activity.packageManager)
        packages.addOrUpdateActivity(
            ActivityInfo().apply {
                this.packageName = component.packageName
                name = component.className
                this.exported = exported
            },
        )
        packages.addIntentFilterForActivity(component, filter.apply { addCategory(Intent.CATEGORY_DEFAULT) })
    }

    @Test
    fun `a dictionary is found whichever way it declares itself`() {
        assertFalse("a phone with no dictionary", DefinitionHandOff(activity).isOffered())
        install("org.example.typed", filter = IntentFilter(Intent.ACTION_DEFINE).apply { addDataType("text/plain") })
        assertTrue(DefinitionHandOff(activity).isOffered())
        assertTrue(DefinitionHandOff(activity).open("rabbit"))
        assertEquals("text/plain", shadowOf(activity).nextStartedActivity.type)

        install("org.example.untyped", filter = IntentFilter(Intent.ACTION_DEFINE))
        assertTrue(DefinitionHandOff(activity).open("rabbit"))
        assertNull(shadowOf(activity).nextStartedActivity.type)
    }

    @Test
    fun `an activity an app keeps to itself is not somewhere to send a word`() {
        install("org.example.private", exported = false, filter = IntentFilter(Intent.ACTION_DEFINE))
        assertFalse(DefinitionHandOff(activity).isOffered())
    }

    /**
     * From Android 11 the app is told only of the apps its manifest asks
     * about, which Robolectric does not enforce, so the manifest is read.
     */
    @Test
    fun `the manifest asks about all three`() {
        val manifest = listOf("src/main/AndroidManifest.xml", "app/src/main/AndroidManifest.xml").map(::File).first { it.isFile }
        val queries = DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(manifest)
            .getElementsByTagName("queries").item(0) as org.w3c.dom.Element
        val intents = queries.getElementsByTagName("intent").let { found -> (0 until found.length).map { found.item(it) as org.w3c.dom.Element } }
        fun org.w3c.dom.Element.attribute(tag: String, name: String): String? =
            (getElementsByTagName(tag).item(0) as? org.w3c.dom.Element)?.getAttribute(name)
        val asked = intents.map { it.attribute("action", "android:name") to it.attribute("data", "android:mimeType") }
        for (request in listOf(Intent.ACTION_DEFINE to null, Intent.ACTION_DEFINE to "text/plain", Intent.ACTION_PROCESS_TEXT to "text/plain")) {
            assertTrue("$request is not in $asked", request in asked)
        }
    }
}
