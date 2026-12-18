package com.benjaminissa.issareader.app.ui

import androidx.compose.ui.test.hasTestTag
import com.benjaminissa.issareader.app.ui.fixture.Sweep
import org.junit.Test
import org.robolectric.annotation.Config

/**
 * The sweep on a foldable's inner display, open flat with its hinge down the
 * middle (1.12.1): every screen the phones draw, at 707 dp, as a Galaxy Z
 * Fold's is, and the screens only a foldable has. Written to
 * `build/sweep/707/`, beside the phones' widths.
 */
@Config(qualifiers = "w707dp-h823dp-xxhdpi")
class SweepFold707ScreenshotTest : SweepScreenshotTest(Sweep.FOLD, fold = true) {
    /** The reader: two pages either side of the hinge, turning together. */
    @Test
    fun readerSpread() {
        val opening = showPrintedBook()
        try {
            driver.waitForNode(hasTestTag("reader.spread"))
            capture("readerSpread")
        } finally {
            opening.tearDown()
        }
    }
}
