package com.benjaminissa.issareader.ask

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * What a reader's log can say about an exception: which one, and where in the
 * code, and nothing it said. The report this answers could name a
 * `NullPointerException` fourteen times and not one call it came from.
 */
class AskThrownTest {
    private fun frame(owner: String, method: String, file: String?, line: Int) = StackTraceElement(owner, method, file, line)

    private fun <T : Throwable> T.at(vararg frames: StackTraceElement): T = apply { stackTrace = arrayOf(*frames) }

    @Test
    fun `the exception and its frames are written as a stack trace writes them, innermost first`() {
        val fields = AskThrown.fields(
            NullPointerException().at(
                frame("java.util.Objects", "requireNonNull", "Objects.java", 207),
                frame("com.example.Client", "<init>", "Client.kt", 12),
                frame("com.example.App", "start", null, -1),
            ),
        )
        assertEquals("java.lang.NullPointerException", fields[AskThrown.ERROR])
        assertEquals(
            "at java.util.Objects.requireNonNull(Objects.java:207) at com.example.Client.<init>(Client.kt:12) at com.example.App.start(SourceFile)",
            fields[AskThrown.STACK],
        )
        assertNull("it is the first of its chain", fields[AskThrown.CAUSE])
        assertNull("no build of R8's made these", fields[AskThrown.MAP])
    }

    /** What it began as is what went wrong; what wrapped it is only where it was noticed. */
    @Test
    fun `a wrapped exception gives the frames it began with, and names both`() {
        val began = IllegalStateException("inner").at(frame("com.example.Deep", "read", "Deep.kt", 7))
        val between = RuntimeException("middle", began).at(frame("com.example.Middle", "pass", "Middle.kt", 8))
        val fields = AskThrown.fields(java.io.IOException("outer", between).at(frame("com.example.Outer", "wrap", "Outer.kt", 9)))
        assertEquals("java.io.IOException", fields[AskThrown.ERROR])
        assertEquals("java.lang.IllegalStateException", fields[AskThrown.CAUSE])
        assertEquals("at com.example.Deep.read(Deep.kt:7)", fields[AskThrown.STACK])
    }

    @Test
    fun `one that began without a stack leaves the frames of the one around it`() {
        val fields = AskThrown.fields(RuntimeException(Error("bare").at()).at(frame("com.example.Outer", "wrap", "Outer.kt", 9)))
        assertEquals("at com.example.Outer.wrap(Outer.kt:9)", fields[AskThrown.STACK])
        assertNull("nothing to say is not said", AskThrown.fields(Error("bare").at())[AskThrown.STACK])
    }

    /** A message can hold a path, an address or the text being worked on. */
    @Test
    fun `no message is ever kept, from any of the chain`() {
        val fields = AskThrown.fields(IllegalStateException("where is Aldric", RuntimeException("/data/user/0/book.epub")))
        assertFalse("$fields", fields.values.any { "Aldric" in it || "book.epub" in it })
    }

    @Test
    fun `R8's id for the build is written once, and not in every frame`() {
        val id = "0af475651678305a22690ec2de53c6bfcf5c54a2726323bb446e5970566b1081"
        val fields = AskThrown.fields(
            NullPointerException().at(
                // The JVM's own code carries no id.
                frame("java.util.Objects", "requireNonNull", "Objects.java", 207),
                frame("xm9", "<init>", "r8-map-id-$id", 4),
                frame("b5", "a", "r8-map-id-$id", 31),
            ),
        )
        assertEquals("0af475651678", fields[AskThrown.MAP])
        assertEquals(
            "at java.util.Objects.requireNonNull(Objects.java:207) at xm9.<init>(SourceFile:4) at b5.a(SourceFile:31)",
            fields[AskThrown.STACK],
        )
    }

    @Test
    fun `a long stack is cut, and a chain that loops ends`() {
        val long = Array(40) { frame("com.example.Deep", "call$it", "Deep.kt", it + 1) }
        val stack = AskThrown.fields(RuntimeException().at(*long)).getValue(AskThrown.STACK)
        assertEquals(AskThrown.MAX_FRAMES, Regex("(?:^| )at ").findAll(stack).count())
        assertTrue(stack.startsWith("at com.example.Deep.call0("))
        assertTrue(stack.endsWith("(Deep.kt:${AskThrown.MAX_FRAMES})"))

        val first = RuntimeException("first")
        val second = RuntimeException("second", first)
        first.initCause(second)
        assertEquals("java.lang.RuntimeException", AskThrown.fields(first)[AskThrown.ERROR])
    }
}
