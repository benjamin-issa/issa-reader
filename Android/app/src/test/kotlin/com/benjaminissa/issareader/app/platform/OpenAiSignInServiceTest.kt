package com.benjaminissa.issareader.app.platform

import android.app.Activity
import android.app.Application
import android.app.NotificationManager
import android.content.ComponentName
import android.content.ContextWrapper
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import androidx.browser.customtabs.CustomTabsIntent
import androidx.test.core.app.ApplicationProvider
import com.benjaminissa.issareader.app.ask.SearchModelDownloadWork
import com.benjaminissa.issareader.app.download.WorkManagerTransferBackend
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.runBlocking
import okhttp3.HttpUrl.Companion.toHttpUrl
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.w3c.dom.Element
import java.io.File
import javax.xml.parsers.DocumentBuilderFactory

/**
 * What keeps a ChatGPT sign-in alive while the browser is in front — the
 * foreground service and the hold on it — and what opens the browser.
 */
@RunWith(RobolectricTestRunner::class)
class OpenAiSignInServiceTest {
    private val application: Application = ApplicationProvider.getApplicationContext()

    /** Waits for the hold to have asked for the service, then starts it as the system would. */
    private fun startRequested(): OpenAiSignInService {
        val deadline = System.nanoTime() + 10_000_000_000
        var intent: Intent? = null
        while (intent == null && System.nanoTime() < deadline) {
            intent = shadowOf(application).nextStartedService
            if (intent == null) Thread.sleep(10)
        }
        assertEquals(ComponentName(application, OpenAiSignInService::class.java), intent?.component)
        return Robolectric.buildService(OpenAiSignInService::class.java, intent).create().startCommand(0, 1).get()
    }

    // The service

    @Test
    fun `the service enters the foreground as data sync, saying what is waited for`() {
        val service = Robolectric.buildService(OpenAiSignInService::class.java).create().startCommand(0, 1).get()
        val shadow = shadowOf(service)

        assertEquals(OpenAiSignInService.NOTIFICATION_ID, shadow.lastForegroundNotificationId)
        val notification = shadow.lastForegroundNotification
        assertEquals("Waiting for ChatGPT sign-in…", shadowOf(notification).contentTitle)
        assertEquals(OpenAiSignInService.CHANNEL, notification.channelId)
        assertEquals(ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC, service.foregroundServiceType)
        val channel = application.getSystemService(NotificationManager::class.java).getNotificationChannel(OpenAiSignInService.CHANNEL)
        assertEquals("Sign-in", channel.name)
        assertEquals("quiet: it is a wait, not news", NotificationManager.IMPORTANCE_LOW, channel.importance)
        assertNull("nothing to tap: a tap would close the page being waited on", notification.contentIntent)
    }

    /**
     * A foreground service's notification is found by its id: two services
     * with one id share one notification, and the first to stop removes it
     * from under the other.
     */
    @Test
    fun `every foreground service has a notification id of its own`() {
        val ids = mapOf(
            "book downloads" to WorkManagerTransferBackend.NOTIFICATION_ID,
            "the search model download" to SearchModelDownloadWork.NOTIFICATION_ID,
            "the ChatGPT sign-in" to OpenAiSignInService.NOTIFICATION_ID,
        )
        assertEquals("$ids", ids.size, ids.values.toSet().size)
    }

    @Test
    fun `the manifest declares the service, unexported, as data sync, with the permission for it`() {
        val manifest = listOf("src/main/AndroidManifest.xml", "app/src/main/AndroidManifest.xml").map(::File).first { it.isFile }
        val document = DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(manifest)
        val services = document.getElementsByTagName("service").let { found -> (0 until found.length).map { found.item(it) as Element } }
        val service = services.single { it.getAttribute("android:name") == ".app.platform.OpenAiSignInService" }
        assertEquals("false", service.getAttribute("android:exported"))
        assertEquals("dataSync", service.getAttribute("android:foregroundServiceType"))
        val permissions = document.getElementsByTagName("uses-permission").let { found ->
            (0 until found.length).map { (found.item(it) as Element).getAttribute("android:name") }
        }
        assertTrue("android.permission.FOREGROUND_SERVICE" in permissions)
        assertTrue("android.permission.FOREGROUND_SERVICE_DATA_SYNC" in permissions)
    }

    /**
     * Requests to OpenAI's sign-in host carry a code, its verifier and the
     * refresh token: over HTTPS only, trusting the system's authorities only.
     */
    @Test
    fun `the sign-in host is HTTPS only and trusts the system's authorities alone`() {
        val config = listOf("src/main/res/xml/network_security_config.xml", "app/src/main/res/xml/network_security_config.xml")
            .map(::File).first { it.isFile }
        val document = DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(config)
        val blocks = document.getElementsByTagName("domain-config").let { found -> (0 until found.length).map { found.item(it) as Element } }
        fun Element.children(tag: String): List<Element> = getElementsByTagName(tag).let { found -> (0 until found.length).map { found.item(it) as Element } }
        val block = blocks.single { block -> block.children("domain").any { it.textContent.trim() == "auth.openai.com" } }

        assertEquals("false", block.getAttribute("cleartextTrafficPermitted"))
        assertEquals(listOf("system"), block.children("certificates").map { it.getAttribute("src") })
        val domains = block.children("domain")
        assertEquals(setOf("api.anthropic.com", "api.openai.com", "auth.openai.com"), domains.map { it.textContent.trim() }.toSet())
        assertTrue("each host by name, and no other under it", domains.all { it.getAttribute("includeSubdomains") == "false" })
        // Nothing was opened up for the loopback redirect, which is not the app's own request.
        assertTrue(blocks.none { block -> block.children("domain").any { "127.0.0.1" in it.textContent || "localhost" in it.textContent } })
    }

    // The hold

    @Test
    fun `the hold starts the service, waits for it to enter the foreground, and stops it when let go`() = runBlocking<Unit> {
        val scope = CoroutineScope(Dispatchers.Default)
        val acquiring = scope.async { ForegroundServiceHold(application).acquire() }

        startRequested()
        val held = acquiring.await()

        assertNotNull("the service is up, so the process is held", held)
        assertNull("not stopped while it is held", shadowOf(application).nextStoppedService)
        held!!.close()
        assertEquals(ComponentName(application, OpenAiSignInService::class.java), shadowOf(application).nextStoppedService?.component)
        // Letting go twice stops nothing twice.
        held.close()
        assertNull(shadowOf(application).nextStoppedService)
    }

    @Test
    fun `a service the system will not put in the foreground is no hold`() = runBlocking<Unit> {
        val scope = CoroutineScope(Dispatchers.Default)
        val acquiring = scope.async { ForegroundServiceHold(application).acquire() }
        val deadline = System.nanoTime() + 10_000_000_000
        while (shadowOf(application).peekNextStartedService() == null && System.nanoTime() < deadline) Thread.sleep(10)
        assertNotNull(shadowOf(application).nextStartedService)

        // What the service reports when `startForeground` throws.
        ForegroundServiceHold.entered(false)

        assertNull(acquiring.await())
        assertNotNull("and nothing is left started", shadowOf(application).nextStoppedService)
    }

    @Test
    fun `a service the app may not start is no hold`() = runBlocking<Unit> {
        // As Android answers an app that is not in front.
        val refusing = object : ContextWrapper(application) {
            override fun startService(service: Intent?): ComponentName? = throw IllegalStateException("Not allowed to start service")
        }
        assertNull(ForegroundServiceHold(refusing).acquire())

        val missing = object : ContextWrapper(application) {
            override fun startService(service: Intent?): ComponentName? = null
        }
        assertNull(ForegroundServiceHold(missing).acquire())
    }

    @Test
    fun `a hold cancelled while the service is starting lets it go`() = runBlocking<Unit> {
        val scope = CoroutineScope(Dispatchers.Default)
        val acquiring = scope.async { ForegroundServiceHold(application).acquire() }
        val deadline = System.nanoTime() + 10_000_000_000
        while (shadowOf(application).peekNextStartedService() == null && System.nanoTime() < deadline) Thread.sleep(10)

        acquiring.cancelAndJoin()

        assertTrue(acquiring.isCancelled)
        assertNotNull(shadowOf(application).nextStoppedService)
        try {
            acquiring.await()
        } catch (_: CancellationException) {
            // As it should.
        }
    }

    @Test
    fun `a second sign-in's hold outlasts the first one being let go`() = runBlocking<Unit> {
        val scope = CoroutineScope(Dispatchers.Default)
        val first = scope.async { ForegroundServiceHold(application).acquire() }
        startRequested()
        val one = first.await()!!
        val second = scope.async { ForegroundServiceHold(application).acquire() }
        startRequested()
        val two = second.await()!!

        // The first sign-in, cancelled as the second began, finishes leaving.
        one.close()
        assertNull("the service the second is waiting under is not stopped", shadowOf(application).nextStoppedService)
        two.close()
        assertNotNull(shadowOf(application).nextStoppedService)
    }

    // The page

    private val address = "https://auth.openai.com/api/accounts/authorize?client_id=dynamic_agent_client&state=s".toHttpUrl()

    @Test
    fun `with nothing to open a web page, the page says so`() {
        shadowOf(application).checkActivities(true)

        val reason = CustomTabSignInPage(application).open(address)

        assertEquals("Couldn't open ChatGPT's sign-in page. Check this phone has a web browser, then try again.", CustomTabSignInPage.couldNotOpen("phone"))
        assertEquals(CustomTabSignInPage.couldNotOpen(), reason)
        assertNull(shadowOf(application).nextStartedActivity)
    }

    @Test
    fun `a browser without Custom Tabs is asked to view the page`() {
        shadowOf(application).checkActivities(true)
        val browser = ComponentName("org.example.browser", "org.example.browser.Main")
        shadowOf(application.packageManager).apply {
            addActivityIfNotPresent(browser)
            addIntentFilterForActivity(
                browser,
                IntentFilter(Intent.ACTION_VIEW).apply {
                    addCategory(Intent.CATEGORY_DEFAULT)
                    addCategory(Intent.CATEGORY_BROWSABLE)
                    addDataScheme("https")
                },
            )
        }

        assertNull("opened", CustomTabSignInPage(application).open(address))

        val started = shadowOf(application).nextStartedActivity
        assertEquals(Intent.ACTION_VIEW, started.action)
        assertEquals(address.toString(), started.dataString)
        assertTrue("from outside an activity, in a task of its own", started.flags and Intent.FLAG_ACTIVITY_NEW_TASK != 0)
    }

    @Test
    fun `from the app's window the page opens in the window's own task`() {
        val activity = Robolectric.buildActivity(Activity::class.java).setup().get()
        val page = CustomTabSignInPage(application).apply { attach(activity) }

        assertNull(page.open(address))

        val started = shadowOf(activity).nextStartedActivity
        assertEquals(address.toString(), started.dataString)
        assertFalse("over the app, so closing it lands on the app", started.flags and Intent.FLAG_ACTIVITY_NEW_TASK != 0)
        assertFalse("nothing claims to be a Custom Tab where no browser offers one", started.hasExtra(CustomTabsIntent.EXTRA_SESSION))
    }

    @Test
    fun `coming back brings the app's own window forward`() {
        CustomTabSignInPage(application).returnToApp()

        val started = shadowOf(application).nextStartedActivity
        assertNotNull("the app's launcher was not found", started)
        assertEquals(application.packageName, started.component?.packageName)
        assertEquals(com.benjaminissa.issareader.app.MainActivity::class.java.name, started.component?.className)
        // Over the tab above it, and to the window that is already there.
        assertTrue(started.flags and Intent.FLAG_ACTIVITY_CLEAR_TOP != 0)
        assertTrue(started.flags and Intent.FLAG_ACTIVITY_SINGLE_TOP != 0)
        assertNull("it carries nothing", started.data)
    }
}
