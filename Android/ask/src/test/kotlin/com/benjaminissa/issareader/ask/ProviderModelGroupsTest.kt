package com.benjaminissa.issareader.ask

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * How the list a model is chosen from is laid out: the tested models in
 * view, the rest folded under "Other models". Swift's
 * `ProviderModelGroupsTests`.
 *
 * The screen that draws it has only its own tests, and each rule here is a
 * way for a reader to lose sight of the model they are about to connect.
 */
class ProviderModelGroupsTest {
    private fun model(id: String) = ProviderModel(id = id, displayName = id, contextSize = 1_000_000)

    /**
     * The account the page was built for: the four tested models, then a long
     * tail of everything else OpenAI lets the key use.
     */
    private val openAiList: List<ProviderModel> =
        listOf("gpt-6.1-terra", "gpt-6.2-astra", "gpt-6.2-sol", "gpt-5.6-terra", "gpt-6-luna", "gpt-4.1-mini", "gpt-4o").map(::model)

    @Test
    fun `the tested models are the list, in the catalogue's order, and the rest are folded`() {
        val groups = ProviderKind.OPENAI.modelGroups(openAiList, chosen = openAiList[0])
        assertEquals(listOf("gpt-6.1-terra", "gpt-6.2-astra", "gpt-6.2-sol", "gpt-6-luna"), groups.shown.map { it.id })
        assertEquals(listOf("gpt-5.6-terra", "gpt-4.1-mini", "gpt-4o"), groups.others.map { it.id })
        assertFalse("the choice is in view: nothing to unfold", groups.othersStartOpen)
        // Every model is in exactly one place.
        assertTrue(groups.shown.map { it.id }.intersect(groups.others.map { it.id }.toSet()).isEmpty())
        assertEquals(openAiList.size, groups.shown.size + groups.others.size)
    }

    /**
     * The model connected can be one the app never tested: a reader chose it
     * from the long list last month. Folded, the page would open with no tick
     * anywhere on it.
     */
    @Test
    fun `the fold opens when the model chosen is inside it`() {
        val table = listOf(
            "gpt-4.1-mini" to true,
            "gpt-4o" to true,
            "gpt-5.6-terra" to true,
            "gpt-6-luna" to false,
            "gpt-6.2-sol" to false,
        )
        for ((chosenId, open) in table) {
            val chosen = openAiList.first { it.id == chosenId }
            val groups = ProviderKind.OPENAI.modelGroups(openAiList, chosen)
            assertEquals(chosenId, open, groups.othersStartOpen)
            assertEquals(chosenId, open, groups.isAmongOthers(chosen))
        }
    }

    @Test
    fun `nothing chosen, or a model the account no longer lists, leaves the fold closed`() {
        assertFalse(ProviderKind.OPENAI.modelGroups(openAiList, chosen = null).othersStartOpen)
        val gone = model("gpt-5-gone")
        val groups = ProviderKind.OPENAI.modelGroups(openAiList, chosen = gone)
        assertFalse(groups.othersStartOpen)
        assertFalse(groups.isAmongOthers(gone))
        assertFalse(groups.isAmongOthers(null))
    }

    @Test
    fun `an account with none of the tested models lists everything, with no fold`() {
        val listed = listOf("gpt-5.6-terra", "gpt-4.1-mini", "gpt-4o").map(::model)
        val groups = ProviderKind.OPENAI.modelGroups(listed, chosen = listed[0])
        assertEquals(listed, groups.shown)
        assertTrue(groups.others.isEmpty())
        assertFalse(groups.othersStartOpen)
    }

    @Test
    fun `an account with only tested models has no fold either`() {
        val listed = listOf("claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5").map(::model)
        val groups = ProviderKind.ANTHROPIC.modelGroups(listed, chosen = listed[0])
        assertEquals(listed, groups.shown)
        assertTrue(groups.others.isEmpty())
    }

    /**
     * The catalogue leads with the preselected model already. This holds the
     * same when a list arrives in some other order: the row ticked as the
     * page opens is the first row.
     */
    @Test
    fun `the preselected model leads the tested ones, whatever order the list came in`() {
        val unordered = listOf("gpt-6.2-sol", "gpt-4o", "gpt-6-luna", "gpt-6.1-terra", "gpt-6.2-astra").map(::model)
        val groups = ProviderKind.OPENAI.modelGroups(unordered, chosen = null)
        assertEquals(listOf("gpt-6.1-terra", "gpt-6.2-sol", "gpt-6-luna", "gpt-6.2-astra"), groups.shown.map { it.id })
        assertEquals(listOf("gpt-4o"), groups.others.map { it.id })
    }

    /**
     * A Terra newer than any the app was tested with is still where a new
     * connection starts. It is not a tested model, so it is not passed off as
     * one: it is under "Other models", which opens for it.
     */
    @Test
    fun `a newer Terra than the tested one is preselected, and found under the open fold`() {
        val listed = listOf("gpt-6.3-terra", "gpt-6.2-sol", "gpt-6.1-terra", "gpt-6-luna", "gpt-4o").map(::model)
        val chosen = checkNotNull(ProviderKind.OPENAI.preferredModel(listed))
        assertEquals("gpt-6.3-terra", chosen.id)
        val groups = ProviderKind.OPENAI.modelGroups(listed, chosen)
        assertEquals(listOf("gpt-6.2-sol", "gpt-6.1-terra", "gpt-6-luna"), groups.shown.map { it.id })
        assertEquals(listOf("gpt-6.3-terra", "gpt-4o"), groups.others.map { it.id })
        assertTrue(groups.othersStartOpen)
    }
}
