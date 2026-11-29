package com.benjaminissa.issareader.app.ask

import com.benjaminissa.issareader.app.ask.AskHarness.Companion.boundary
import com.benjaminissa.issareader.app.ask.AskHarness.Companion.source
import com.benjaminissa.issareader.ask.AskAvailability
import com.benjaminissa.issareader.ask.AskFailure
import com.benjaminissa.issareader.ask.ScriptedAnswerModel
import com.benjaminissa.issareader.ask.android.MlKitStartup
import com.benjaminissa.issareader.ask.android.ModelDownload
import kotlinx.coroutines.delay
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The Ask switch, and the reader's decision that with it off nothing reaches
 * Google: ML Kit reports to Google from its first call, so while Ask is off
 * nothing from `:ask-android` may be constructed or called — not at launch,
 * not when Settings opens, not when a book opens. Android's own; the iPhone
 * reads Apple Intelligence's availability freely, and its suite has nothing
 * like this.
 */
class AskSwitchTest {
    private val noun = "phone"

    /** Waits, bounded, for something the coordinator's own thread will do. */
    private suspend fun eventually(condition: () -> Boolean) {
        repeat(400) {
            if (condition()) return
            delay(5)
        }
    }

    @Test
    fun `nothing reaches Gemini Nano while Ask is off`() {
        val notifier = CountingNotifier()
        AskHarness(askEnabled = false, notifier = notifier).use { harness ->
            harness.run {
                // Launch, the app going and coming back, Settings drawing its
                // section, a book opening its sheet, a question tried anyway.
                coordinator.appDidBecomeActive()
                coordinator.appDidEnterBackground()
                coordinator.appDidBecomeActive()
                assertNull("no check is even started", coordinator.checkAvailability())
                assertEquals(AskSettingsState.Off, coordinator.settingsState)
                assertEquals(AskCopy.promise(), AskSettingsState.Off.footer())
                assertFalse(coordinator.isOffered)
                assertFalse(coordinator.isReady)
                assertEquals(AskCopy.TURNED_OFF, coordinator.sheetNotice)
                coordinator.prepare(source())
                assertNull(coordinator.warmUp(source().bookUuid))
                assertNull(coordinator.ask("What did Alice follow?", source(), boundary()))
                coordinator.reopened(source().bookUuid)
                coordinator.purgeAll(keeping = emptySet())
                delay(50)

                assertEquals("no call into Gemini Nano with Ask off", 0, platform.calls)
                assertFalse("and ML Kit never started", MlKitStartup.isStarted)
                assertEquals("nor a permission asked for a feature that is off", 0, notifier.authorizationRequests)
            }
        }
    }

    @Test
    fun `turning Ask on asks this phone once, and an available phone stays on`() = AskHarness(askEnabled = false).use { harness ->
        harness.run {
            coordinator.setEnabled(true)
            coordinator.checkAvailability()?.join()

            assertEquals(1, platform.availabilityCalls)
            assertTrue(settings.askEnabled)
            assertEquals(AskSettingsState.On, coordinator.settingsState)
            assertEquals(AskCopy.promise(noun), coordinator.settingsState.footer(noun))
            assertTrue(coordinator.isOffered)
            assertTrue(coordinator.isReady)
            assertNull(coordinator.sheetNotice)
            assertEquals("the model is made when first needed, not when the switch moves", 0, platform.modelCalls)
        }
    }

    @Test
    fun `a model that can be downloaded is downloaded, with its progress under the switch`() {
        val platform = CountingPlatform(availability = AskAvailability.MODEL_DOWNLOADABLE, scriptedDownload = null)
        AskHarness(askEnabled = false, platform = platform).use { harness ->
            harness.run {
                coordinator.setEnabled(true)
                coordinator.checkAvailability()?.join()
                assertEquals(1, platform.downloadCalls)
                assertTrue(settings.askEnabled)
                assertEquals(AskSettingsState.Downloading(null), coordinator.settingsState)
                assertEquals("Gemini Nano is downloading to this phone…", coordinator.settingsState.footer(noun))
                assertTrue("still offered: it comes right on its own", coordinator.isOffered)
                assertFalse(coordinator.isReady)

                platform.downloadEvents.send(ModelDownload.Started(1_000))
                platform.downloadEvents.send(ModelDownload.Progress(420, 1_000))
                eventually { coordinator.settingsState == AskSettingsState.Downloading(0.42) }
                assertEquals("Gemini Nano is downloading to this phone… 42%", coordinator.settingsState.footer(noun))

                platform.downloadEvents.send(ModelDownload.Completed)
                eventually { coordinator.isReady }
                assertEquals(AskSettingsState.On, coordinator.settingsState)
            }
        }
    }

    @Test
    fun `a model the system is downloading already is waited for`() {
        val platform = CountingPlatform(availability = AskAvailability.MODEL_DOWNLOADING)
        AskHarness(askEnabled = false, platform = platform).use { harness ->
            harness.run {
                coordinator.setEnabled(true)
                coordinator.checkAvailability()?.join()
                assertTrue(settings.askEnabled)
                assertEquals(AskSettingsState.SystemDownloading, coordinator.settingsState)
                assertEquals(
                    "Gemini Nano is still downloading its model to this phone. Asking will work once it finishes.",
                    coordinator.settingsState.footer(noun),
                )
                assertEquals(0, platform.downloadCalls)
            }
        }
    }

    /**
     * The sheet a reader reaches by tapping a sparkle that cannot answer yet
     * says how to make the button go away (d184805's `hideButtonSentence`).
     */
    @Test
    fun `the sheet of a model still on its way says how to hide the button`() {
        for (availability in listOf(AskAvailability.MODEL_DOWNLOADING, AskAvailability.MODEL_DOWNLOADABLE)) {
            val platform = CountingPlatform(availability = availability, scriptedDownload = null)
            AskHarness(askEnabled = false, platform = platform).use { harness ->
                harness.run {
                    coordinator.setEnabled(true)
                    coordinator.checkAvailability()?.join()
                    assertEquals(
                        "$availability",
                        "Gemini Nano is still downloading its model to this phone. Asking will work once it finishes. " +
                            "To hide the button, turn off Ask AI about your books in Settings.",
                        coordinator.sheetNotice,
                    )
                }
            }
        }
    }

    @Test
    fun `the copy that needs a system update, and the one that is off, are asked for the way out as they should be`() {
        assertEquals(
            "Gemini Nano needs a system update on this phone before it can answer. Check for updates in Settings, then come back. " +
                "To hide the button, turn off Ask AI about your books in Settings.",
            AskCopy.sheetNeedsSystemUpdate("phone"),
        )
        // With the switch already off the sentence would point at a thing already done.
        assertFalse(AskCopy.TURNED_OFF.contains("hide the button"))
        assertFalse(AskCopy.unsupported("phone").contains("hide the button"))
        assertTrue(AskCopy.HIDE_BUTTON.contains(AskCopy.SWITCH_TITLE))
    }

    @Test
    fun `a phone that needs a system update turns the switch back off, and says so`() {
        val platform = CountingPlatform(availability = AskAvailability.NEEDS_SYSTEM_UPDATE)
        AskHarness(askEnabled = false, platform = platform).use { harness ->
            harness.run {
                coordinator.setEnabled(true)
                coordinator.checkAvailability()?.join()
                assertFalse(settings.askEnabled)
                assertEquals(AskSettingsState.NeedsSystemUpdate, coordinator.settingsState)
                assertFalse(coordinator.settingsState.isOn)
                assertEquals(
                    "Gemini Nano needs a system update on this phone before it can answer. Check for updates in Settings, then come back.",
                    coordinator.settingsState.footer(noun),
                )
                assertFalse(coordinator.isOffered)
            }
        }
    }

    @Test
    fun `a phone that cannot run the model turns the switch back off, and says so`() {
        val platform = CountingPlatform(availability = AskAvailability.UNSUPPORTED_DEVICE)
        AskHarness(askEnabled = false, platform = platform).use { harness ->
            harness.run {
                coordinator.setEnabled(true)
                coordinator.checkAvailability()?.join()
                assertFalse(settings.askEnabled)
                assertEquals(AskSettingsState.Unsupported, coordinator.settingsState)
                assertEquals("This phone can't run Gemini Nano, so asking isn't available here.", coordinator.settingsState.footer(noun))

                // And with it back off, nothing more is asked of ML Kit.
                val calls = platform.calls
                coordinator.appDidBecomeActive()
                delay(20)
                assertEquals(calls, platform.calls)
            }
        }
    }

    @Test
    fun `a download that fails turns the switch back off with the reason, and on again retries`() {
        val failure = AskFailure.Other("Gemini Nano needs more free storage to download its model. Free up some space and try again.")
        val platform = CountingPlatform(
            availability = AskAvailability.MODEL_DOWNLOADABLE,
            scriptedDownload = listOf(ModelDownload.Started(10), ModelDownload.Failed(failure)),
        )
        AskHarness(askEnabled = false, platform = platform).use { harness ->
            harness.run {
                coordinator.setEnabled(true)
                coordinator.checkAvailability()?.join()
                eventually { !settings.askEnabled }
                assertEquals(AskSettingsState.DownloadFailed(failure), coordinator.settingsState)
                assertEquals(failure.sentence, coordinator.settingsState.footer(noun))

                coordinator.setEnabled(true)
                coordinator.checkAvailability()?.join()
                eventually { platform.downloadCalls == 2 }
                assertEquals(2, platform.downloadCalls)
            }
        }
    }

    @Test
    fun `availability is read again on coming back only while Ask is on`() = AskHarness(askEnabled = false).use { harness ->
        harness.run {
            coordinator.appDidBecomeActive()
            assertEquals(0, platform.availabilityCalls)

            coordinator.setEnabled(true)
            coordinator.checkAvailability()?.join()
            assertEquals(1, platform.availabilityCalls)

            coordinator.appDidEnterBackground()
            coordinator.appDidBecomeActive()
            coordinator.checkAvailability()?.join()
            assertEquals(2, platform.availabilityCalls)

            coordinator.setEnabled(false)
            coordinator.appDidBecomeActive()
            delay(20)
            assertEquals(2, platform.availabilityCalls)
            assertEquals(AskSettingsState.Off, coordinator.settingsState)
        }
    }

    /** Off means off now: a warm-up that is mid-way does not go on to prewarm the model. */
    @Test
    fun `turning Ask off stops a warm-up in flight`() {
        val inner = ScriptedAnswerModel()
        val reached = kotlinx.coroutines.CompletableDeferred<Unit>()
        val release = kotlinx.coroutines.CompletableDeferred<Unit>()
        var finished = false
        val model = object : com.benjaminissa.issareader.ask.AnswerModel by inner {
            override suspend fun prewarm() {
                reached.complete(Unit)
                release.await()
                finished = true
            }
        }
        AskHarness(platform = CountingPlatform(model = model)).use { harness ->
            harness.run {
                val source = source()
                coordinator.prepare(source)
                val warmUp = coordinator.warmUp(source.bookUuid)!!
                reached.await()

                coordinator.setEnabled(false)
                release.complete(Unit)
                warmUp.join()

                assertTrue("the warm-up was cancelled", warmUp.isCancelled)
                assertFalse("and never finished its prewarm", finished)
                assertNull(coordinator.warmUp(source.bookUuid))
            }
        }
    }

    /** ... and a question that has not finished is stopped and forgotten. */
    @Test
    fun `turning Ask off stops a question in flight`() = AskHarness().use { harness ->
        harness.run {
            val source = source()
            val job = coordinator.ask("What did Alice follow?", source, boundary())!!
            val task = job.task!!
            assertTrue(coordinator.jobs.containsKey(source.bookUuid))

            coordinator.setEnabled(false)

            assertTrue("the question is gone", coordinator.jobs.isEmpty())
            assertTrue("and its work is cancelled", task.isCancelled)
        }
    }

    /** An answer already given is not in flight: turning Ask off leaves it for the reader to read. */
    @Test
    fun `turning Ask off keeps an answer already given`() = AskHarness().use { harness ->
        harness.run {
            val source = source()
            val job = coordinator.ask("What did Alice follow?", source, boundary())!!
            job.task!!.join()
            assertTrue("the question has to have been answered", job.state.isAnswered)

            coordinator.setEnabled(false)

            assertTrue("the answer was removed with the switch", coordinator.jobs.containsKey(source.bookUuid))
        }
    }
}
