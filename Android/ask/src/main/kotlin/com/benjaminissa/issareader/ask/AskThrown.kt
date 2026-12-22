package com.benjaminissa.issareader.ask

/**
 * What the log keeps of something thrown inside Ask: which exception it was
 * and the code it came through, and never what it said.
 *
 * The one report of Gemini Nano failing in a release build held fourteen
 * lines naming a `NullPointerException`, and nothing to tell which of ML Kit's
 * calls had thrown it. The frames would have named it the first time.
 *
 * An exception's *message* is left out, whatever it is: one can carry a path,
 * an address or a piece of the text being worked on. A frame holds only names
 * from the code, and in a release build R8's short ones; `retrace` turns them
 * back with the mapping kept beside the build, which [MAP] names.
 */
object AskThrown {
    /** The class of the exception that arrived. */
    const val ERROR = "error"

    /** The class of the one it began as, where that is another. */
    const val CAUSE = "cause"

    /** The code it came through, innermost first, each as a stack trace writes it: `at a.b.c(SourceFile:12)`. */
    const val STACK = "stack"

    /** The start of the id R8 gave this build's mapping (`pg_map_id` in the mapping file). */
    const val MAP = "map"

    /** Enough to get from a library's own check back to the app's call. */
    internal const val MAX_FRAMES = 12

    /** What R8 writes as every class's source file: the id of the mapping that undoes its renaming. */
    private const val MAP_ID_PREFIX = "r8-map-id-"

    /** As much of the mapping's 64-character id as tells one build from another. */
    private const val MAP_ID_LENGTH = 12

    /** How far down a chain of causes is followed: far past any real one, and an end to one that loops. */
    private const val MAX_CAUSES = 8

    /** The fields for a line about [error]. */
    fun fields(error: Throwable): Map<String, String> {
        val root = generateSequence(error) { it.cause }.take(MAX_CAUSES).last()
        // The one it began as holds the call that went wrong; one made without
        // a stack of its own leaves the frames of the one that wrapped it.
        val frames = root.stackTrace.takeIf { it.isNotEmpty() } ?: error.stackTrace
        return buildMap {
            put(ERROR, error.javaClass.name)
            if (root !== error) put(CAUSE, root.javaClass.name)
            if (frames.isNotEmpty()) put(STACK, frames.take(MAX_FRAMES).joinToString(" ", transform = ::written))
            frames.firstNotNullOfOrNull { it.fileName?.takeIf { name -> name.startsWith(MAP_ID_PREFIX) } }
                ?.let { put(MAP, it.removePrefix(MAP_ID_PREFIX).take(MAP_ID_LENGTH)) }
        }
    }

    private fun written(frame: StackTraceElement): String {
        // The mapping's id would be repeated in every frame, so it is written
        // once, above; `retrace` reads any name here.
        val file = frame.fileName?.takeUnless { it.startsWith(MAP_ID_PREFIX) } ?: "SourceFile"
        val place = if (frame.lineNumber > 0) "$file:${frame.lineNumber}" else file
        return "at ${frame.className}.${frame.methodName}($place)"
    }
}
