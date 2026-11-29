package com.benjaminissa.issareader.ask.android

import com.benjaminissa.issareader.testing.Fixtures
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The file the app will install, held to its record in the repository:
 * `Models/embeddinggemma-2-litertlm/MANIFEST.tsv`, which is what was published
 * as the GitHub Release the app downloads from and what
 * `scripts/android-fetch-ask-model.sh` checks the Play asset pack's copy
 * against. A build that pinned anything else would refuse the file every
 * reader is sent.
 */
class EmbeddingModelPinTest {
    private val pinned = EmbeddingModelDownloader.PINNED_FILE

    /** The manifest's rows, after its header: relativePath, remoteName, sizeBytes, sha256. */
    private val rows: List<List<String>> = Fixtures.file("Models/embeddinggemma-2-litertlm/MANIFEST.tsv").readLines()
        .filter { it.isNotBlank() }
        .map { it.split('\t') }

    @Test
    fun `the manifest names one file, and the app pins exactly that file`() {
        assertEquals(listOf("relativePath", "remoteName", "sizeBytes", "sha256"), rows.first())
        val (relativePath, remoteName, sizeBytes, sha256) = rows.drop(1).single()
        assertEquals(relativePath, pinned.name)
        assertEquals("the release serves it under the name it is installed by", relativePath, remoteName)
        assertEquals(sizeBytes.toLong(), pinned.sizeBytes)
        assertEquals(sha256, pinned.sha256)
        assertTrue(sha256.matches(Regex("[0-9a-f]{64}")))
        // What the screens and the store's pack are told about is the pin itself.
        assertEquals(pinned.sizeBytes, LiteRtEmbeddingModel.TOTAL_DOWNLOAD_BYTES)
        assertEquals(pinned.name, LiteRtEmbeddingModel.FILE_NAME)
    }

    /** Written out, so a change to any of it is a change someone made on purpose. */
    @Test
    fun `the pin is Google's file, at the release this project published it as`() {
        assertEquals("embeddinggemma-2-text-270m.litertlm", pinned.name)
        assertEquals(164_626_432L, pinned.sizeBytes)
        assertEquals("2d079ee2f6f066b1f368e8d7c819f55214eaef1d0513b312321901f30ab286fb", pinned.sha256)
        assertEquals("embeddinggemma-2-litertlm-v1", pinned.revision)
        assertEquals(
            "https://github.com/benjamin-issa/issa-reader/releases/download/embeddinggemma-2-litertlm-v1/",
            LiteRtEmbeddingModel.DEFAULT_BASE_URL,
        )
        assertEquals("embeddinggemma-2-text-270m-litertlm", LiteRtEmbeddingModel.MODEL_ID)
        assertEquals(128L * 1_024 * 1_024, EmbeddingModelDownloader.FREE_SPACE_HEADROOM_BYTES)
    }

    @Test
    fun `the record beside the manifest gives the same digest and the same release`() {
        val sums = Fixtures.file("Models/embeddinggemma-2-litertlm/SHA256SUMS.txt").readLines().filter { it.isNotBlank() }
        assertEquals(listOf("${pinned.sha256}  ${pinned.name}"), sums)
        val provenance = Fixtures.file("Models/embeddinggemma-2-litertlm/PROVENANCE.md").readText()
        assertTrue(EmbeddingModelDownloader.RELEASE_TAG in provenance)
        assertTrue(pinned.sha256 in provenance.replace("\n", ""))
        assertTrue(Fixtures.file("Models/embeddinggemma-2-litertlm/NOTICE").readText().contains(pinned.sha256))
    }

    /**
     * The release build stages the pack's file with this script, and the
     * device suite is run against whatever it fetched
     * (`scripts/android-push-ask-model.sh`).
     */
    @Test
    fun `the script that fetches the file reads the manifest, and asks the release the app asks`() {
        val script = Fixtures.file("scripts/android-fetch-ask-model.sh").readText()
        assertTrue(script.contains("RELEASE_URL=\"${LiteRtEmbeddingModel.DEFAULT_BASE_URL.trimEnd('/')}\""))
        assertTrue(script.contains("Models/embeddinggemma-2-litertlm/MANIFEST.tsv"))
        // Encrypted through the redirect to the file host too.
        assertTrue(script.contains("--proto '=https' --proto-redir '=https'"))
        // The digest and the size are the manifest's, never a second copy to drift.
        assertFalse(script.contains(pinned.sha256))
        assertFalse(script.contains(pinned.sizeBytes.toString()))
        // Where the staged file goes is the pack module's assets.
        assertTrue(script.contains("Android/ask_search_model/src/main/assets"))

        val push = Fixtures.file("scripts/android-push-ask-model.sh").readText()
        assertTrue(push.contains("scripts/android-fetch-ask-model.sh"))
        assertFalse("Hugging Face is not where the file is fetched from", "huggingface" in (script + push).lowercase())
    }
}
