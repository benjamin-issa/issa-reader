package com.benjaminissa.issareader.app.ask

import android.app.Application
import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.BatteryManager
import android.os.Looper
import android.os.PowerManager
import android.os.Process
import androidx.test.core.app.ApplicationProvider
import com.benjaminissa.issareader.app.ui.settings.Licences
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.shadows.ShadowNetworkCapabilities
import org.w3c.dom.Element
import java.io.File
import javax.xml.parsers.DocumentBuilderFactory

/**
 * Where the search model meets Android itself: what the network costs, what
 * the phone says about heat and power, the thread a batch runs on, the hosts
 * its download may reach, and the notices its runtime is shipped with.
 */
@RunWith(RobolectricTestRunner::class)
class SearchModelPlatformTest {
    private val application: Application = ApplicationProvider.getApplicationContext()
    private val connectivity = application.getSystemService(ConnectivityManager::class.java)
    private val power = application.getSystemService(PowerManager::class.java)

    // The network, at the tap

    /** Mobile data is what the system calls metered; Wi-Fi is not. */
    private fun online(metered: Boolean) {
        val type = if (metered) ConnectivityManager.TYPE_MOBILE else ConnectivityManager.TYPE_WIFI
        shadowOf(connectivity).setActiveNetworkInfo(connectivity.getNetworkInfo(type))
        val capabilities = ShadowNetworkCapabilities.newInstance()
        shadowOf(capabilities).addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
        if (!metered) shadowOf(capabilities).addCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED)
        shadowOf(connectivity).setNetworkCapabilities(connectivity.activeNetwork, capabilities)
        assertEquals(metered, connectivity.isActiveNetworkMetered)
    }

    @Test
    fun `Wi-Fi costs nothing, mobile data is metered, and Data Saver on it holds background data back`() {
        online(metered = false)
        assertEquals(NetworkCost(isOnline = true, isMetered = false, restrictsBackgroundData = false), NetworkCost.current(application))

        online(metered = true)
        assertEquals(NetworkCost(isOnline = true, isMetered = true, restrictsBackgroundData = false), NetworkCost.current(application))

        shadowOf(connectivity).setRestrictBackgroundStatus(ConnectivityManager.RESTRICT_BACKGROUND_STATUS_ENABLED)
        assertEquals(NetworkCost(isOnline = true, isMetered = true, restrictsBackgroundData = true), NetworkCost.current(application))

        // The reader exempted this app from Data Saver: it is only metered.
        shadowOf(connectivity).setRestrictBackgroundStatus(ConnectivityManager.RESTRICT_BACKGROUND_STATUS_WHITELISTED)
        assertFalse(NetworkCost.current(application).restrictsBackgroundData)

        // Data Saver leaves Wi-Fi alone.
        online(metered = false)
        shadowOf(connectivity).setRestrictBackgroundStatus(ConnectivityManager.RESTRICT_BACKGROUND_STATUS_ENABLED)
        assertEquals(NetworkCost(isOnline = true, isMetered = false, restrictsBackgroundData = false), NetworkCost.current(application))
    }

    @Test
    fun `no network is offline, whatever else is set`() {
        online(metered = true)
        shadowOf(connectivity).setRestrictBackgroundStatus(ConnectivityManager.RESTRICT_BACKGROUND_STATUS_ENABLED)
        shadowOf(connectivity).setActiveNetworkInfo(null)
        assertEquals(NetworkCost(isOnline = false, isMetered = false, restrictsBackgroundData = false), NetworkCost.current(application))
    }

    // Heat and power

    private fun battery(status: Int, plugged: Int, level: Int) {
        application.sendStickyBroadcast(
            Intent(Intent.ACTION_BATTERY_CHANGED)
                .putExtra(BatteryManager.EXTRA_STATUS, status)
                .putExtra(BatteryManager.EXTRA_PLUGGED, plugged)
                .putExtra(BatteryManager.EXTRA_LEVEL, level)
                .putExtra(BatteryManager.EXTRA_SCALE, 100),
        )
    }

    @Test
    fun `the phone's heat, Battery Saver and battery are read as they stand`() {
        val environment = AndroidEmbeddingEnvironment(application)
        assertEquals(EmbeddingPolicy.Thermal.NOMINAL, environment.thermal)
        assertFalse(environment.isPowerSaveMode)

        shadowOf(power).setCurrentThermalStatus(PowerManager.THERMAL_STATUS_SEVERE)
        shadowOf(power).setIsPowerSaveMode(true)
        battery(BatteryManager.BATTERY_STATUS_DISCHARGING, plugged = 0, level = 17)
        assertEquals(EmbeddingPolicy.Thermal.SERIOUS, environment.thermal)
        assertTrue(environment.isPowerSaveMode)
        assertEquals(EmbeddingPolicy.PowerReading(isCharging = false, batteryLevel = 0.17f), environment.power)

        battery(BatteryManager.BATTERY_STATUS_CHARGING, BatteryManager.BATTERY_PLUGGED_AC, level = 18)
        assertEquals(EmbeddingPolicy.PowerReading(isCharging = true, batteryLevel = 0.18f), environment.power)
    }

    @Test
    fun `the charger, Battery Saver and a change of heat are each announced, until it is closed`() {
        val environment = AndroidEmbeddingEnvironment(application)
        var changes = 0
        val observation = environment.observe { changes += 1 }
        fun settled(): Int {
            shadowOf(Looper.getMainLooper()).idle()
            return changes
        }

        application.sendBroadcast(Intent(Intent.ACTION_POWER_CONNECTED))
        assertEquals(1, settled())
        application.sendBroadcast(Intent(Intent.ACTION_POWER_DISCONNECTED))
        assertEquals(2, settled())
        application.sendBroadcast(Intent(PowerManager.ACTION_POWER_SAVE_MODE_CHANGED))
        assertEquals(3, settled())
        shadowOf(power).setCurrentThermalStatus(PowerManager.THERMAL_STATUS_MODERATE)
        assertEquals(4, settled())

        observation.close()
        application.sendBroadcast(Intent(Intent.ACTION_POWER_CONNECTED))
        shadowOf(power).setCurrentThermalStatus(PowerManager.THERMAL_STATUS_NONE)
        assertEquals(4, settled())
    }

    // The thread a batch runs on

    @Test
    fun `a batch's thread is made less urgent for as long as the batch has it, and put back after`() = runBlocking {
        val before = Process.getThreadPriority(Process.myTid())
        withContext(Dispatchers.Unconfined + ThreadPriority(Process.THREAD_PRIORITY_BACKGROUND)) {
            assertEquals(Process.THREAD_PRIORITY_BACKGROUND, Process.getThreadPriority(Process.myTid()))
        }
        assertEquals(before, Process.getThreadPriority(Process.myTid()))
    }

    // The hosts the download may reach

    @Test
    fun `GitHub and its file host are HTTPS only and trust the system's authorities alone`() {
        val config = listOf("src/main/res/xml/network_security_config.xml", "app/src/main/res/xml/network_security_config.xml")
            .map(::File).first { it.isFile }
        val document = DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(config)
        fun Element.children(tag: String): List<Element> = getElementsByTagName(tag).let { found -> (0 until found.length).map { found.item(it) as Element } }
        val blocks = document.getElementsByTagName("domain-config").let { found -> (0 until found.length).map { found.item(it) as Element } }
        val block = blocks.single { block -> block.children("domain").any { it.textContent.trim() == "github.com" } }

        assertEquals("false", block.getAttribute("cleartextTrafficPermitted"))
        assertEquals(listOf("system"), block.children("certificates").map { it.getAttribute("src") })
        val domains = block.children("domain")
        // The redirect lands on a host under githubusercontent.com, so both are named with what is under them.
        assertEquals(setOf("github.com", "githubusercontent.com"), domains.map { it.textContent.trim() }.toSet())
        assertTrue(domains.all { it.getAttribute("includeSubdomains") == "true" })
        // And the address the model is fetched from is one of them.
        val host = java.net.URI(com.benjaminissa.issareader.ask.android.LiteRtEmbeddingModel.DEFAULT_BASE_URL).host
        assertEquals("github.com", host)
        // Hugging Face is no longer anywhere the app downloads from.
        val named = document.getElementsByTagName("domain").let { found -> (0 until found.length).map { found.item(it).textContent.trim() } }
        assertTrue(named.none { "huggingface" in it || it == "hf.co" })
        // The providers and the sign-in keep their own block, exact hosts only.
        val providers = blocks.single { block -> block.children("domain").any { it.textContent.trim() == "auth.openai.com" } }
        assertEquals("false", providers.getAttribute("cleartextTrafficPermitted"))
        assertEquals(listOf("system"), providers.children("certificates").map { it.getAttribute("src") })
        assertEquals(
            setOf("api.anthropic.com", "api.openai.com", "auth.openai.com"),
            providers.children("domain").map { it.textContent.trim() }.toSet(),
        )
    }

    // The pack Play delivers

    @Test
    fun `the pack the app asks Play for is the one the bundle carries, with the app's own file in it`() {
        val build = listOf("../ask_search_model/build.gradle.kts", "ask_search_model/build.gradle.kts").map(::File).first { it.isFile }.readText()
        assertTrue(build, "packName = \"${PlayModelPack.PACK_NAME}\"" in build)
        assertTrue("on demand, never with the install", "deliveryType = \"on-demand\"" in build)
        assertTrue(PlayModelPack.PACK_NAME.matches(Regex("[A-Za-z][A-Za-z0-9_]*")))
        val app = listOf("build.gradle.kts", "app/build.gradle.kts").map(::File).first { it.isFile && "assetPacks" in it.readText() }.readText()
        assertTrue("assetPacks += \":${PlayModelPack.PACK_NAME}\"" in app)
    }

    // The runtime's notices

    @Test
    fun `the licences screen carries the runtime's notice, with the Apache licence under it`() {
        val context: Context = application
        val licence = Licences.libraries.single { it.id == "litert" }
        assertEquals("LiteRT-LM and LiteRT", licence.title)
        assertEquals("Google LLC · Apache License 2.0", licence.subtitle(context))
        val text = licence.text(context)
        assertNotNull(text)
        text!!
        assertTrue(text.startsWith("LiteRT-LM and LiteRT"))
        assertTrue("who made each", "The LiteRT-LM Authors" in text && "The MediaPipe Authors" in text)
        assertTrue("that the model is the reader's download, and whose", "litert-community/embeddinggemma-2-text-270m-litert-lm" in text)
        assertTrue("what each library's own licence file carries besides", "Regents of the University of California" in text && "three.js authors" in text)
        assertTrue("the licence itself, once", text.split("TERMS AND CONDITIONS FOR USE, REPRODUCTION, AND DISTRIBUTION").size == 2)
        assertTrue("and last, under everything that refers to it", text.indexOf("three.js authors") < text.indexOf("TERMS AND CONDITIONS FOR USE"))
        assertTrue("and where the model comes from now", "Google Play delivers it" in text && "releases on GitHub" in text)
        // After the libraries that were there, with the model it runs after it: found by name, not by place.
        assertEquals(listOf("litert", "embeddinggemma"), Licences.libraries.takeLast(2).map { it.id })
        assertEquals(licence, Licences.all.single { it.id == "litert" })
    }

    @Test
    fun `the licences screen carries the model's own notice, word for word, with the Apache licence under it`() {
        val context: Context = application
        val licence = Licences.all.single { it.id == "embeddinggemma" }
        assertEquals("EmbeddingGemma 2", licence.title)
        assertEquals("Google LLC · Apache License 2.0", licence.subtitle(context))
        val text = licence.text(context)!!
        // The notice the repository publishes beside the file's record, unchanged.
        val published = com.benjaminissa.issareader.testing.Fixtures.file("Models/embeddinggemma-2-litertlm/NOTICE").readText()
        assertTrue(text.startsWith(published.trimEnd()))
        assertTrue("which file, exactly", com.benjaminissa.issareader.ask.android.LiteRtEmbeddingModel.FILE_NAME in text)
        assertTrue("and Google's condition on its use", "Gemma Prohibited Use Policy" in text.replace(Regex("\\s+"), " "))
        assertTrue("the licence itself, once", text.split("TERMS AND CONDITIONS FOR USE, REPRODUCTION, AND DISTRIBUTION").size == 2)
    }

    @Test
    fun `the licences screen names Play's delivery library and the terms it comes under`() {
        val context: Context = application
        val licence = Licences.libraries.single { it.id == "play-asset-delivery" }
        assertEquals("Google Play asset delivery", licence.title)
        assertEquals("Google · Play Core Software Development Kit Terms of Service", licence.subtitle(context))
        val text = licence.text(context)!!
        assertTrue("Play Core Software Development Kit Terms of Service" in text)
        assertTrue("that it is used only for the download the reader asks for", "Used only if you choose to download" in text)
        assertFalse("not open source, so no Apache licence is claimed for it", "TERMS AND CONDITIONS FOR USE, REPRODUCTION, AND DISTRIBUTION" in text)
    }
}
