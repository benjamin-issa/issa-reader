package com.benjaminissa.issareader.app.ask

import android.os.BatteryManager
import android.os.PowerManager
import com.benjaminissa.issareader.app.ask.EmbeddingPolicy.DeviceConditions
import com.benjaminissa.issareader.app.ask.EmbeddingPolicy.Pace
import com.benjaminissa.issareader.app.ask.EmbeddingPolicy.PowerReading
import com.benjaminissa.issareader.app.ask.EmbeddingPolicy.Priority
import com.benjaminissa.issareader.app.ask.EmbeddingPolicy.Thermal
import com.benjaminissa.issareader.app.ask.EmbeddingPolicy.Tier
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.time.Duration
import kotlin.time.Duration.Companion.milliseconds
import kotlin.time.Duration.Companion.seconds

/**
 * The pace a book is indexed at, held to the iPhone's numbers: Swift's
 * `EmbeddingPolicy` suites, with Android's inputs — seven thermal statuses
 * for four states, Battery Saver for Low Power Mode, and the battery
 * broadcast's fields.
 */
class EmbeddingPolicyTest {
    private fun pace(tier: Tier, conditions: DeviceConditions = DeviceConditions()) = EmbeddingPolicy.pace(tier, conditions)

    private val onBattery = DeviceConditions(isCharging = false, batteryLevel = 0.8f)
    private val charging = DeviceConditions(isCharging = true, batteryLevel = 0.8f)
    private val nearlyFlat = DeviceConditions(isCharging = false, batteryLevel = 0.12f)

    // The table

    @Test
    fun `cool and with power to spare, catch-up runs flat out and look-ahead rests between small bursts`() {
        assertEquals(Pace(8, Duration.ZERO, Priority.UTILITY), pace(Tier.CATCH_UP, onBattery))
        assertEquals(Pace(8, Duration.ZERO, Priority.UTILITY), pace(Tier.CATCH_UP, charging))
        assertEquals(Pace(4, 2_500.milliseconds, Priority.BACKGROUND), pace(Tier.LOOK_AHEAD, onBattery))
        assertEquals(Pace(8, 400.milliseconds, Priority.UTILITY), pace(Tier.LOOK_AHEAD, charging))
    }

    @Test
    fun `the Ask sheet open gives catch-up the reader's own priority, and look-ahead nothing`() {
        assertEquals(Pace(8, Duration.ZERO, Priority.USER_INITIATED), pace(Tier.CATCH_UP, onBattery.copy(askSheetOpen = true)))
        assertEquals(Pace(8, Duration.ZERO, Priority.USER_INITIATED), pace(Tier.CATCH_UP, charging.copy(askSheetOpen = true)))
        assertEquals(
            "the unread chapters are no part of the question being typed",
            pace(Tier.LOOK_AHEAD, onBattery), pace(Tier.LOOK_AHEAD, onBattery.copy(askSheetOpen = true)),
        )
    }

    @Test
    fun `ten seconds of catch-up on battery steps down, and not before, and never on the charger`() {
        assertEquals(10.0, EmbeddingPolicy.SUSTAINED_BURST_LIMIT_SECONDS, 0.0)
        assertEquals(Pace(8, Duration.ZERO, Priority.UTILITY), pace(Tier.CATCH_UP, onBattery.copy(sustainedCatchUpSeconds = 9.9)))
        assertEquals(Pace(4, 200.milliseconds, Priority.UTILITY), pace(Tier.CATCH_UP, onBattery.copy(sustainedCatchUpSeconds = 10.0)))
        assertEquals(Pace(4, 200.milliseconds, Priority.UTILITY), pace(Tier.CATCH_UP, onBattery.copy(sustainedCatchUpSeconds = 600.0)))
        assertEquals(Pace(8, Duration.ZERO, Priority.UTILITY), pace(Tier.CATCH_UP, charging.copy(sustainedCatchUpSeconds = 600.0)))
        // The reader is waiting on it: the step-down is for a pass nobody is watching.
        assertEquals(
            Pace(8, Duration.ZERO, Priority.USER_INITIATED),
            pace(Tier.CATCH_UP, onBattery.copy(sustainedCatchUpSeconds = 600.0, askSheetOpen = true)),
        )
    }

    @Test
    fun `a slowed model doubles look-ahead's rest, up to fifteen seconds, and only past twice the pace`() {
        assertEquals(2_500.milliseconds, pace(Tier.LOOK_AHEAD, onBattery.copy(slowdownFactor = 2.0))?.cooldown)
        assertEquals(5.seconds, pace(Tier.LOOK_AHEAD, onBattery.copy(slowdownFactor = 2.1))?.cooldown)
        assertEquals(800.milliseconds, pace(Tier.LOOK_AHEAD, charging.copy(slowdownFactor = 3.0))?.cooldown)
        // Catch-up is the reader's, and is not slowed for it.
        assertEquals(Duration.ZERO, pace(Tier.CATCH_UP, onBattery.copy(slowdownFactor = 3.0))?.cooldown)
    }

    @Test
    fun `under a fifth of the battery and unplugged, catch-up goes gently and look-ahead waits`() {
        assertTrue(nearlyFlat.isLowBatteryUnplugged)
        assertEquals(Pace(4, 1.seconds, Priority.UTILITY), pace(Tier.CATCH_UP, nearlyFlat))
        assertEquals(Pace(4, 200.milliseconds, Priority.USER_INITIATED), pace(Tier.CATCH_UP, nearlyFlat.copy(askSheetOpen = true)))
        assertNull(pace(Tier.LOOK_AHEAD, nearlyFlat))
        assertNull(pace(Tier.LOOK_AHEAD, nearlyFlat.copy(askSheetOpen = true)))

        // Exactly a fifth is not under it; plugged in, the level is no matter; unknown is not low.
        assertFalse(DeviceConditions(isCharging = false, batteryLevel = 0.20f).isLowBatteryUnplugged)
        assertTrue(DeviceConditions(isCharging = false, batteryLevel = 0.19f).isLowBatteryUnplugged)
        assertFalse(DeviceConditions(isCharging = true, batteryLevel = 0.05f).isLowBatteryUnplugged)
        assertFalse(DeviceConditions(isCharging = false, batteryLevel = null).isLowBatteryUnplugged)
        assertEquals(Pace(8, 400.milliseconds, Priority.UTILITY), pace(Tier.LOOK_AHEAD, DeviceConditions(isCharging = true, batteryLevel = 0.05f)))
    }

    @Test
    fun `Battery Saver indexes only on the charger, or for a reader who has opened Ask`() {
        val saver = onBattery.copy(isPowerSaveMode = true)
        assertNull(pace(Tier.CATCH_UP, saver))
        assertEquals(Pace(4, 500.milliseconds, Priority.UTILITY), pace(Tier.CATCH_UP, saver.copy(isCharging = true)))
        assertEquals(Pace(4, 200.milliseconds, Priority.USER_INITIATED), pace(Tier.CATCH_UP, saver.copy(askSheetOpen = true)))
        assertNull(pace(Tier.LOOK_AHEAD, saver))
        assertNull(pace(Tier.LOOK_AHEAD, saver.copy(isCharging = true)))
        assertNull(pace(Tier.LOOK_AHEAD, saver.copy(askSheetOpen = true)))
    }

    @Test
    fun `a warm phone catches up slowly and looks no further ahead`() {
        val fair = onBattery.copy(thermal = Thermal.FAIR)
        assertEquals(Pace(4, 1_500.milliseconds, Priority.UTILITY), pace(Tier.CATCH_UP, fair))
        assertEquals(Pace(4, 800.milliseconds, Priority.UTILITY), pace(Tier.CATCH_UP, fair.copy(isCharging = true)))
        assertEquals(Pace(4, 400.milliseconds, Priority.USER_INITIATED), pace(Tier.CATCH_UP, fair.copy(askSheetOpen = true)))
        assertNull(pace(Tier.CATCH_UP, fair.copy(isPowerSaveMode = true)))
        assertNull(pace(Tier.CATCH_UP, fair.copy(batteryLevel = 0.1f)))
        // The sheet still wins over both.
        assertEquals(
            Pace(4, 400.milliseconds, Priority.USER_INITIATED),
            pace(Tier.CATCH_UP, fair.copy(isPowerSaveMode = true, batteryLevel = 0.1f, askSheetOpen = true)),
        )
        assertNull(pace(Tier.LOOK_AHEAD, fair))
        assertNull(pace(Tier.LOOK_AHEAD, fair.copy(isCharging = true, askSheetOpen = true)))
    }

    @Test
    fun `a hot phone catches up only for a reader in the Ask sheet, and a critical one not at all`() {
        val serious = charging.copy(thermal = Thermal.SERIOUS)
        assertNull(pace(Tier.CATCH_UP, serious))
        assertEquals(Pace(4, 500.milliseconds, Priority.USER_INITIATED), pace(Tier.CATCH_UP, serious.copy(askSheetOpen = true)))
        assertNull(pace(Tier.LOOK_AHEAD, serious.copy(askSheetOpen = true)))

        val critical = charging.copy(thermal = Thermal.CRITICAL, askSheetOpen = true)
        assertNull(pace(Tier.CATCH_UP, critical))
        assertNull(pace(Tier.LOOK_AHEAD, critical))
    }

    @Test
    fun `for a minute after the phone warmed, the unread chapters wait and catch-up does not`() {
        assertEquals(60.0, EmbeddingPolicy.THERMAL_HYSTERESIS_SECONDS, 0.0)
        assertNull(pace(Tier.LOOK_AHEAD, charging.copy(inThermalHysteresis = true)))
        assertEquals(Pace(8, Duration.ZERO, Priority.UTILITY), pace(Tier.CATCH_UP, charging.copy(inThermalHysteresis = true)))
    }

    /** Every combination: with the phone's own model answering, nothing is indexed. */
    @Test
    fun `an answer being worked out on this phone pauses every tier, whatever else is true`() {
        for (tier in Tier.entries) for (thermal in Thermal.entries) for (saver in listOf(false, true)) {
            for (plugged in listOf(false, true)) for (sheet in listOf(false, true)) for (level in listOf(null, 0.1f, 0.9f)) {
                val conditions = DeviceConditions(
                    thermal = thermal, isPowerSaveMode = saver, isCharging = plugged, batteryLevel = level,
                    askSheetOpen = sheet, onDeviceAskRunning = true,
                )
                assertNull("$tier under $conditions", pace(tier, conditions))
            }
        }
    }

    /**
     * The whole table's shape, by every combination: a batch is four or eight
     * spans, look-ahead never runs anywhere catch-up would not, never without
     * a rest, and never with the reader's priority.
     */
    @Test
    fun `look-ahead is never brisker than catch-up, and never runs where catch-up is paused`() {
        for (thermal in Thermal.entries) for (saver in listOf(false, true)) for (plugged in listOf(false, true)) {
            for (sheet in listOf(false, true)) for (level in listOf(null, 0.1f, 0.9f)) for (sustained in listOf(0.0, 30.0)) {
                val conditions = DeviceConditions(
                    thermal = thermal, isPowerSaveMode = saver, isCharging = plugged, batteryLevel = level,
                    askSheetOpen = sheet, sustainedCatchUpSeconds = sustained,
                )
                val catchUp = pace(Tier.CATCH_UP, conditions)
                val lookAhead = pace(Tier.LOOK_AHEAD, conditions)
                for (found in listOfNotNull(catchUp, lookAhead)) assertTrue("$conditions", found.batchSize == 4 || found.batchSize == 8)
                if (lookAhead != null) {
                    assertTrue("look-ahead while catch-up is paused, under $conditions", catchUp != null)
                    assertTrue("look-ahead with no rest, under $conditions", lookAhead.cooldown > Duration.ZERO)
                    assertTrue("look-ahead at the reader's priority, under $conditions", lookAhead.priority != Priority.USER_INITIATED)
                    assertTrue(lookAhead.cooldown >= catchUp!!.cooldown && lookAhead.batchSize <= catchUp.batchSize)
                }
                // The reader's own priority is only ever for a reader in the sheet.
                assertEquals("$conditions", sheet && catchUp != null, catchUp?.priority == Priority.USER_INITIATED)
            }
        }
    }

    /** Swift's ninth case: the earlier books of a series are paced as the unread chapters are, whatever the phone is doing. */
    @Test
    fun `earlier series volumes are paced exactly as look-ahead is`() {
        for (thermal in Thermal.entries) for (saver in listOf(false, true)) for (plugged in listOf(false, true)) {
            for (sheet in listOf(false, true)) for (level in listOf(null, 0.1f, 0.9f)) for (sustained in listOf(0.0, 30.0)) {
                for (answering in listOf(false, true)) for (hysteresis in listOf(false, true)) for (slowdown in listOf(1.0, 3.0)) {
                    val conditions = DeviceConditions(
                        thermal = thermal, isPowerSaveMode = saver, isCharging = plugged, batteryLevel = level,
                        askSheetOpen = sheet, onDeviceAskRunning = answering, sustainedCatchUpSeconds = sustained,
                        slowdownFactor = slowdown, inThermalHysteresis = hysteresis,
                    )
                    assertEquals("$conditions", pace(Tier.LOOK_AHEAD, conditions), pace(Tier.EARLIER_VOLUMES, conditions))
                }
            }
        }
        // And is its own tier, between the chapters read and the unread ones.
        assertEquals(listOf(Tier.CATCH_UP, Tier.EARLIER_VOLUMES, Tier.LOOK_AHEAD), Tier.entries)
    }

    @Test
    fun `the numbers the loop and the reader's mark go by`() {
        assertEquals(60.seconds, EmbeddingPolicy.idleUnloadDelay)
        assertEquals(450.milliseconds, EmbeddingPolicy.spinnerDebounceDelay)
        assertEquals(2, EmbeddingPolicy.ZERO_PROGRESS_LIMIT)
    }

    // Android's inputs

    @Test
    fun `Android's seven thermal statuses are the four states the rules are written in`() {
        assertEquals(Thermal.NOMINAL, Thermal.of(PowerManager.THERMAL_STATUS_NONE))
        assertEquals(Thermal.NOMINAL, Thermal.of(PowerManager.THERMAL_STATUS_LIGHT))
        assertEquals(Thermal.FAIR, Thermal.of(PowerManager.THERMAL_STATUS_MODERATE))
        assertEquals(Thermal.SERIOUS, Thermal.of(PowerManager.THERMAL_STATUS_SEVERE))
        assertEquals(Thermal.CRITICAL, Thermal.of(PowerManager.THERMAL_STATUS_CRITICAL))
        assertEquals(Thermal.CRITICAL, Thermal.of(PowerManager.THERMAL_STATUS_EMERGENCY))
        assertEquals(Thermal.CRITICAL, Thermal.of(PowerManager.THERMAL_STATUS_SHUTDOWN))
        // One this build has never heard of: the worst, which pauses.
        assertEquals(Thermal.CRITICAL, Thermal.of(99))
        // In order, so "hotter than a moment ago" is a comparison.
        assertTrue(Thermal.NOMINAL < Thermal.FAIR && Thermal.FAIR < Thermal.SERIOUS && Thermal.SERIOUS < Thermal.CRITICAL)
    }

    @Test
    fun `the battery broadcast says whether the phone is on the mains and how full it is`() {
        val unplugged = BatteryManager.BATTERY_STATUS_DISCHARGING
        assertEquals(PowerReading(isCharging = false, batteryLevel = 0.15f), PowerReading.of(unplugged, plugged = 0, level = 15, scale = 100))
        assertEquals(
            PowerReading(isCharging = true, batteryLevel = 0.8f),
            PowerReading.of(BatteryManager.BATTERY_STATUS_CHARGING, BatteryManager.BATTERY_PLUGGED_USB, level = 80, scale = 100),
        )
        assertTrue(PowerReading.of(BatteryManager.BATTERY_STATUS_FULL, plugged = 0, level = 100, scale = 100).isCharging)
        // Plugged in and holding at a charge limit: "not charging", and on the mains all the same.
        assertTrue(PowerReading.of(BatteryManager.BATTERY_STATUS_NOT_CHARGING, BatteryManager.BATTERY_PLUGGED_AC, level = 80, scale = 100).isCharging)
        // A scale that is not a hundred, and a phone that does not say.
        assertEquals(0.5f, PowerReading.of(unplugged, plugged = 0, level = 100, scale = 200).batteryLevel)
        assertNull(PowerReading.of(unplugged, plugged = 0, level = -1, scale = 100).batteryLevel)
        assertNull(PowerReading.of(unplugged, plugged = 0, level = 50, scale = 0).batteryLevel)
        assertFalse(PowerReading.of(-1, plugged = 0, level = -1, scale = -1).isCharging)
    }

    /** What reading the battery is for: the same phone, paced three ways. */
    @Test
    fun `a phone on battery is paced as one on battery, and a nearly flat one more gently still`() {
        fun conditions(power: PowerReading) = DeviceConditions(isCharging = power.isCharging, batteryLevel = power.batteryLevel)
        val plugged = conditions(PowerReading.of(BatteryManager.BATTERY_STATUS_CHARGING, BatteryManager.BATTERY_PLUGGED_AC, 60, 100))
        val unplugged = conditions(PowerReading.of(BatteryManager.BATTERY_STATUS_DISCHARGING, 0, 60, 100))
        val flat = conditions(PowerReading.of(BatteryManager.BATTERY_STATUS_DISCHARGING, 0, 12, 100))

        assertEquals(Pace(8, 400.milliseconds, Priority.UTILITY), pace(Tier.LOOK_AHEAD, plugged))
        assertEquals(Pace(4, 2_500.milliseconds, Priority.BACKGROUND), pace(Tier.LOOK_AHEAD, unplugged))
        assertNull(pace(Tier.LOOK_AHEAD, flat))
        assertEquals(1.seconds, pace(Tier.CATCH_UP, flat)?.cooldown)
    }
}
