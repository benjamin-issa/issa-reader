package com.benjaminissa.issareader.ask

import android.content.pm.PackageManager
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.benjaminissa.issareader.app.ask.PlayModelPack
import com.benjaminissa.issareader.ask.android.EmbeddingModelState
import com.benjaminissa.issareader.ask.android.LiteRtEmbeddingModel
import com.google.android.play.core.assetpacks.AssetPackManagerFactory
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.security.MessageDigest
import java.util.concurrent.CopyOnWriteArrayList

/**
 * The search model, delivered by Google Play's asset pack on a device: the
 * one path no suite on this machine's JVM can take, because it is Play's own
 * library that walks it.
 *
 * It needs an app installed the way Play installs it, with the pack to hand.
 * Without Play, bundletool's local testing is that:
 * `scripts/android-pack-check.sh <serial>` builds the bundle with the model's
 * file staged, installs it so, and runs this. Run any other way — an APK from
 * Gradle, which has no pack — it skips, unless `ISSA_PACK_CHECK=1` says the
 * pack was meant to be there, when it fails.
 *
 * The download it could fall back to is pointed at an address nothing answers
 * on, so a model that ends up installed can only have come from the pack.
 */
@RunWith(AndroidJUnit4::class)
class PlayModelPackDeviceTest {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext
    private val asked = InstrumentationRegistry.getArguments().getString("ISSA_PACK_CHECK") == "1"

    /** bundletool marks an app it installed for local testing with where its packs are. */
    private val installedWithItsPacks: Boolean
        get() = context.packageManager.getApplicationInfo(context.packageName, PackageManager.GET_META_DATA)
            .metaData?.containsKey("local_testing_dir") == true

    @Test
    fun theModelArrivesFromThePackIsCheckedInstalledAndThePackRemoved() = runBlocking {
        if (!asked) assumeTrue("installed without its asset packs; see scripts/android-pack-check.sh", installedWithItsPacks)
        assertTrue("this install has no asset packs to deliver: it was not installed by bundletool's local testing", installedWithItsPacks)

        val root = File(context.cacheDir, "pack-check").also { it.deleteRecursively() }
        val play = AssetPackManagerFactory.getInstance(context)
        val model = LiteRtEmbeddingModel(
            modelDirectory = File(root, "AskModels/${LiteRtEmbeddingModel.MODEL_ID}"),
            cacheDirectory = File(root, "cache"),
            // Nothing listens here: only the pack can deliver.
            baseUrl = "https://127.0.0.1:9/",
            pack = PlayModelPack(context, fileName = LiteRtEmbeddingModel.FILE_NAME),
        )
        try {
            assertEquals(EmbeddingModelState.NotInstalled, model.state.value)
            val progress = CopyOnWriteArrayList<Double>()
            model.download { progress.add(it) }

            assertEquals(EmbeddingModelState.Ready, model.state.value)
            val installed = File(model.modelDirectory, LiteRtEmbeddingModel.FILE_NAME)
            assertEquals(LiteRtEmbeddingModel.TOTAL_DOWNLOAD_BYTES, installed.length())
            assertEquals("2d079ee2f6f066b1f368e8d7c819f55214eaef1d0513b312321901f30ab286fb", sha256(installed))
            assertEquals("the last word is that it is in place", 1.0, progress.last(), 0.0)
            assertTrue("in the app's own folder, not Play's", installed.path.startsWith(root.path))
            // Stored once: Play's copy is gone.
            assertNull("the pack is still on the device", play.getPackLocation(PlayModelPack.PACK_NAME))
            // And it is the model: it loads from where it was installed, and embeds.
            val vector = model.embed(listOf("Alice followed the White Rabbit."), EmbeddingMode.QUERY).single()
            assertEquals(LiteRtEmbeddingModel.EMBEDDING_DIMENSIONS, vector.size)
        } finally {
            model.remove()
            root.deleteRecursively()
        }
    }

    private fun sha256(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val chunk = ByteArray(1 shl 20)
            while (true) {
                val read = input.read(chunk)
                if (read < 0) break
                digest.update(chunk, 0, read)
            }
        }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }
}
