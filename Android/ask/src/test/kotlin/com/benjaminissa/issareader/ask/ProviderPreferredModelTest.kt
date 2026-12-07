package com.benjaminissa.issareader.ask

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Which model a new connection starts on. Swift's
 * `ProviderPreferredModelTests`.
 *
 * A decision a reader meets once, on the page that connects their account,
 * and gets no second look at: the page ticks a model for them, and the
 * button under it stores that model for every question after.
 */
class ProviderPreferredModelTest {
    private fun model(id: String, created: Long? = null) =
        ProviderModel(id = id, displayName = id, contextSize = 1_000_000, created = created)

    private fun preferred(ids: List<String>, kind: ProviderKind = ProviderKind.OPENAI): String? =
        kind.preferredModel(ids.map { model(it) })?.id

    // OpenAI: the newest Terra

    /**
     * The feedback this answers: Terra answers nearly as well as Sol and
     * costs the reader a fraction of it, so it is where a connection starts.
     */
    @Test
    fun `OpenAI starts on Terra, wherever the account lists it`() {
        assertEquals("gpt-6.1-terra", preferred(listOf("gpt-6.2-sol", "gpt-6.2-astra", "gpt-6.1-terra", "gpt-6-luna")))
        assertEquals("gpt-6.1-terra", preferred(listOf("gpt-6.1-terra", "gpt-6.2-sol")))
    }

    /**
     * Compared as text, 6.9 beats 6.10, and the default would stay a release
     * behind from the tenth minor version on.
     */
    @Test
    fun `the newest Terra is the highest version, read as numbers`() {
        assertEquals("gpt-6.10-terra", preferred(listOf("gpt-6.9-terra", "gpt-6.10-terra", "gpt-6.2-sol")))
        assertEquals("gpt-6.10-terra", preferred(listOf("gpt-6.10-terra", "gpt-6.9-terra")))
        // The major version before the minor one.
        assertEquals("gpt-7-terra", preferred(listOf("gpt-6.12-terra", "gpt-7-terra", "gpt-5.99-terra")))
        assertEquals("gpt-10.1-terra", preferred(listOf("gpt-10.1-terra", "gpt-9.9-terra")))
        // A version with no minor part is that version's ".0".
        assertEquals("gpt-7.1-terra", preferred(listOf("gpt-7-terra", "gpt-7.1-terra")))
    }

    /**
     * The version decides before any date does: an older family re-released
     * last week is not the newest Terra.
     */
    @Test
    fun `the version outranks the release date`() {
        val models = listOf(
            model("gpt-5.6-terra", created = 1_795_000_000),
            model("gpt-6.1-terra", created = 1_785_000_000),
        )
        assertEquals("gpt-6.1-terra", ProviderKind.OPENAI.preferredModel(models)?.id)
    }

    /**
     * Two builds of one version: the family's own id is the one the study
     * ran, so it is taken before a dated copy of it, and between two dated
     * copies the later release wins.
     */
    @Test
    fun `within one version, the plain id, then the later release`() {
        val withPlain = listOf(
            model("gpt-6.1-terra-2026-11-20", created = 1_795_000_000),
            model("gpt-6.1-terra", created = 1_785_000_000),
        )
        assertEquals("gpt-6.1-terra", ProviderKind.OPENAI.preferredModel(withPlain)?.id)

        val datedOnly = listOf(
            model("gpt-6.1-terra-2026-08-07", created = 1_785_000_000),
            model("gpt-6.1-terra-2026-11-20", created = 1_795_000_000),
        )
        assertEquals("gpt-6.1-terra-2026-11-20", ProviderKind.OPENAI.preferredModel(datedOnly)?.id)

        // No dates at all, as a ChatGPT plan lists them: the first listed.
        assertEquals("gpt-6.1-terra-preview", preferred(listOf("gpt-6.1-terra-preview", "gpt-6.1-terra-2026-08-07")))
    }

    /** A ChatGPT plan's list has no dates. The version alone finds the model. */
    @Test
    fun `a plan's list, which has no dates, still finds its newest Terra`() {
        val plan = listOf("gpt-6.2-astra", "gpt-5.6-terra", "gpt-6.2-sol", "gpt-6.1-terra", "gpt-6-luna")
        assertTrue(plan.map { model(it) }.all { it.created == null })
        assertEquals("gpt-6.1-terra", preferred(plan))
    }

    @Test
    fun `an account with no Terra starts on Sol, and with neither on the first listed`() {
        assertEquals("gpt-6.2-sol", preferred(listOf("gpt-6-luna", "gpt-6.2-sol", "gpt-6.2-astra")))
        assertEquals("gpt-6-luna", preferred(listOf("gpt-6-luna", "gpt-6.2-astra")))
        assertNull(preferred(emptyList()))
    }

    /**
     * The word alone does not make a Terra. A reader's own fine-tune names
     * the family it was made from and is not a model to choose for them.
     */
    @Test
    fun `only the family's own ids count as Terra`() {
        val table = listOf(
            "gpt-6.1-terra" to true,
            "GPT-6.1-Terra" to true,
            "gpt-7-terra" to true,
            "gpt-6.1-terra-2026-08-07" to true,
            "ft:gpt-6.1-terra:acme::abc123" to false,
            "gpt-6.2-sol" to false,
            "gpt-terra" to false,
            "gpt-6.x-terra" to false,
            "gpt-6.-terra" to false,
            "gpt-6.1-subterra" to false,
            "terra-6.1" to false,
            "o4-terra" to false,
        )
        for ((id, expected) in table) {
            assertEquals(id, expected, ProviderKind.terraVersion(id) != null)
            // And never preferred over Sol when it does not count.
            if (!expected && id != "gpt-6.2-sol") {
                assertEquals(id, "gpt-6.2-sol", preferred(listOf(id, "gpt-6.2-sol")))
            }
        }
    }

    /** What the id says, read out: the numbers, and whether anything follows the family's name. */
    @Test
    fun `a Terra's version is its numbers, and anything after the name makes it a variant`() {
        assertEquals(ProviderKind.TerraVersion(listOf(6, 1), isVariant = false), ProviderKind.terraVersion("gpt-6.1-terra"))
        assertEquals(ProviderKind.TerraVersion(listOf(7), isVariant = false), ProviderKind.terraVersion("gpt-7-terra"))
        assertEquals(ProviderKind.TerraVersion(listOf(6, 1), isVariant = true), ProviderKind.terraVersion("gpt-6.1-terra-2026-08-07"))
        // An empty part after the name is still a part: not the family's own id.
        assertEquals(ProviderKind.TerraVersion(listOf(6, 1), isVariant = true), ProviderKind.terraVersion("gpt-6.1-terra-"))
        assertNull("a version with nothing in it", ProviderKind.terraVersion("gpt--terra"))
        // Digits of another script are not a version.
        assertNull(ProviderKind.terraVersion("gpt-٦.١-terra"))
    }

    // Anthropic: unchanged

    @Test
    fun `Anthropic still starts on Opus 5_5, or on the first model listed`() {
        assertEquals("claude-opus-5-5", preferred(listOf("claude-haiku-5-5", "claude-opus-5-5"), kind = ProviderKind.ANTHROPIC))
        assertEquals("claude-haiku-5-5", preferred(listOf("claude-haiku-5-5", "claude-sonnet-5-5"), kind = ProviderKind.ANTHROPIC))
        // Another provider's rule does not leak in.
        assertEquals("claude-haiku-5-5", preferred(listOf("claude-haiku-5-5", "gpt-6.1-terra"), kind = ProviderKind.ANTHROPIC))
    }

    // A reader already connected

    /**
     * The owner's rule for 1.11.0: readers who are already connected keep the
     * model they chose. Replacing a key, signing in again, or a key in place
     * of a sign-in ticked the newest default, and the page's button stored it.
     */
    @Test
    fun `an account already connected keeps its model while the new list has it`() {
        val listed = listOf(model("gpt-6.2-sol"), model("gpt-6.2-astra"), model("gpt-6.1-terra"), model("gpt-6-luna"))
        val stored = ProviderModel(id = "gpt-6.2-sol", displayName = "Sol, as stored", contextSize = 400_000)
        val ticked = ProviderKind.OPENAI.modelToTick(listed, stored)
        assertEquals("gpt-6.2-sol", ticked?.id)
        // The list's own entry, as it now describes the model, not the stored copy.
        assertEquals(1_000_000, ticked?.contextSize)
        // Wherever the stored one is listed, last included.
        assertEquals("gpt-6-luna", ProviderKind.OPENAI.modelToTick(listed, model("gpt-6-luna"))?.id)
        assertEquals(
            "claude-haiku-5-5",
            ProviderKind.ANTHROPIC.modelToTick(listOf(model("claude-opus-5-5"), model("claude-haiku-5-5")), model("claude-haiku-5-5"))?.id,
        )
    }

    /** A new connection, and a stored model the account no longer lists, start where a new connection does. */
    @Test
    fun `with no account, or a stored model gone from the list, the preferred model is ticked`() {
        val listed = listOf(model("gpt-6.2-sol"), model("gpt-6.1-terra"))
        assertEquals("gpt-6.1-terra", ProviderKind.OPENAI.modelToTick(listed, stored = null)?.id)
        assertEquals("gpt-6.1-terra", ProviderKind.OPENAI.modelToTick(listed, model("gpt-5-retired"))?.id)
        assertEquals("claude-opus-5-5", ProviderKind.ANTHROPIC.modelToTick(listOf(model("claude-haiku-5-5"), model("claude-opus-5-5")), null)?.id)
        assertNull(ProviderKind.OPENAI.modelToTick(emptyList(), model("gpt-6.2-sol")))
    }
}
