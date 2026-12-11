package com.benjaminissa.issareader.ask

import com.benjaminissa.issareader.testing.Fixtures
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * No pattern in the app asks for `(?U)`.
 *
 * The JVM reads that flag, so every unit test passes with it; Android's ICU
 * engine rejects it, and a pattern that uses it throws on a phone and nowhere
 * else. It has shipped twice: the library's search threw on every call, and
 * then a series question that named nobody failed with "Something went
 * wrong". The classes are spelled out instead (`LibraryStore.WHITESPACE`,
 * `Patterns.BOUNDARY`). So every Kotlin source the app is built from is read
 * here, and a string literal holding the flag fails the build's tests.
 */
class InlineRegexFlagTest {
    @Test
    fun `no string in the app's sources asks for the Unicode flag`() {
        val android = File(Fixtures.repoRoot, "Android")
        val sources = android.listFiles().orEmpty()
            .map { File(it, "src/main") }
            .filter { it.isDirectory }
            .flatMap { main -> main.walk().filter { it.isFile && it.extension == "kt" }.toList() }
        assertTrue("found only ${sources.size} sources under ${android.absolutePath}", sources.size > 100)

        val offenders = sources.flatMap { file ->
            KotlinLiterals.of(file.readText()).filter(::asksForUnicodeFlag).map { "${file.relativeTo(android)}: \"$it\"" }
        }
        assertEquals("patterns Android's regex engine rejects", emptyList<String>(), offenders)
    }

    /** The scan finds the flag where a pattern would have it, and only there. */
    @Test
    fun `the scan reads string literals, not comments`() {
        val source = """
            // A comment may name (?U), as this one does.
            /* So may /* a nested */ block (?U). */
            val url = "https://example.invalid/(?U)"
            val raw = ${"\"\"\""}(?iU)\bword${"\"\"\""}
            val templated = "${'$'}{ "inner" }(?U:x)"
            val char = '"'
            val plain = "no flag (?i) here"
        """.trimIndent()
        val flagged = KotlinLiterals.of(source).filter(::asksForUnicodeFlag)
        assertEquals(listOf("https://example.invalid/(?U)", "(?iU)\\bword", "(?U:x)"), flagged)
    }

    private val unicodeFlag = Regex("""\(\?[a-zA-Z]*U[a-zA-Z]*(?:-[a-zA-Z]*)?[:)]""")

    private fun asksForUnicodeFlag(literal: String): Boolean = unicodeFlag.containsMatchIn(literal)

    /**
     * The text of every string literal in a Kotlin source: plain and raw
     * strings, with a template's own code read as code, so a string inside
     * it is a literal of its own. Comments, nested ones included, and
     * character literals are passed over.
     */
    private class KotlinLiterals private constructor(private val source: String) {
        private val literals = ArrayList<String>()

        /** Code from [from]; inside a template, up to the brace that closes it. */
        private fun code(from: Int, inTemplate: Boolean): Int {
            var index = from
            var depth = 0
            while (index < source.length) {
                when {
                    source.startsWith("//", index) -> index = source.indexOf('\n', index).let { if (it < 0) source.length else it }
                    source.startsWith("/*", index) -> index = blockComment(index)
                    source.startsWith("\"\"\"", index) -> index = string(index + 3, raw = true)
                    source[index] == '"' -> index = string(index + 1, raw = false)
                    source[index] == '\'' -> index = character(index)
                    source[index] == '{' -> {
                        depth += 1
                        index += 1
                    }
                    source[index] == '}' -> {
                        if (inTemplate && depth == 0) return index + 1
                        depth -= 1
                        index += 1
                    }
                    else -> index += 1
                }
            }
            return index
        }

        private fun blockComment(from: Int): Int {
            var index = from + 2
            var depth = 1
            while (index < source.length && depth > 0) {
                when {
                    source.startsWith("/*", index) -> {
                        depth += 1
                        index += 2
                    }
                    source.startsWith("*/", index) -> {
                        depth -= 1
                        index += 2
                    }
                    else -> index += 1
                }
            }
            return index
        }

        private fun string(from: Int, raw: Boolean): Int {
            val text = StringBuilder()
            var index = from
            while (index < source.length) {
                if (raw && source.startsWith("\"\"\"", index)) {
                    // A raw string can end in more quotes than its closing three.
                    var end = index + 3
                    while (end < source.length && source[end] == '"') end += 1
                    text.append(source, index, end - 3)
                    literals += text.toString()
                    return end
                }
                if (!raw && source[index] == '"') {
                    literals += text.toString()
                    return index + 1
                }
                if (!raw && source[index] == '\\' && index + 1 < source.length) {
                    text.append(source, index, index + 2)
                    index += 2
                    continue
                }
                if (source.startsWith("\${", index)) {
                    index = code(index + 2, inTemplate = true)
                    continue
                }
                text.append(source[index])
                index += 1
            }
            literals += text.toString()
            return index
        }

        private fun character(from: Int): Int {
            var index = from + 1
            while (index < source.length && source[index] != '\'') {
                if (source[index] == '\\') index += 1
                index += 1
            }
            return index + 1
        }

        companion object {
            fun of(source: String): List<String> = KotlinLiterals(source).apply { code(0, inTemplate = false) }.literals
        }
    }
}
