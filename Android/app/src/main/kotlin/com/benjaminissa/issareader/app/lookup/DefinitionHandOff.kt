package com.benjaminissa.issareader.app.lookup

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import com.benjaminissa.issareader.core.diagnostics.IssaLog

/**
 * "Open in another app": a word given to whichever app on the phone looks
 * words up, for a book that is not in English and a word the app's own
 * dictionary has not got.
 *
 * Android names no such app. It has an action for the job, `ACTION_DEFINE`,
 * and nothing that promises anyone answers it, so three requests are tried in
 * turn and the first that is answered is sent:
 *
 * 1. `ACTION_DEFINE` with no type, which is all its documentation describes.
 * 2. The same, typed `text/plain`. A filter that names a type answers only a
 *    typed request, and one that names none only an untyped one.
 * 3. `ACTION_PROCESS_TEXT`, which translators and dictionaries offer for text
 *    selected in any app, with a chooser: it is a list of apps to pick from and
 *    not one that has been set up for this. Marked read-only, so that nobody
 *    offers to replace the word in the book.
 *
 * From Android 11 the app is only told of apps its manifest asks about, so the
 * three are in `<queries>` as well.
 *
 * @param answers whether any app on the phone takes a request.
 * @param start sends one.
 */
class DefinitionHandOff(private val answers: (Intent) -> Boolean, private val start: (Intent) -> Unit) {
    /** @param context the activity's, so that Back from the other app returns to the book. */
    constructor(context: Context) : this(
        answers = { request ->
            context.packageManager.queryIntentActivities(request, PackageManager.MATCH_DEFAULT_ONLY).any { it.activityInfo?.exported == true }
        },
        start = context::startActivity,
    )

    /** Whether there is anywhere to send a word. Asks the system, so not for the main thread. */
    fun isOffered(): Boolean = requests("").any(answers)

    /**
     * Sends a word to the first app that takes it.
     *
     * @return whether one did. An app can be removed, or refuse, between being
     *   found and being asked; the next request is tried then.
     */
    fun open(word: String): Boolean = requests(word).filter(answers).any { request ->
        try {
            start(if (request.action == Intent.ACTION_PROCESS_TEXT) Intent.createChooser(request, null) else request)
            true
        } catch (failure: ActivityNotFoundException) {
            refused(failure)
        } catch (failure: SecurityException) {
            // The app answers, but only to callers holding a permission of its own.
            refused(failure)
        }
    }

    /** Never the word, nor who refused it. */
    private fun refused(failure: RuntimeException): Boolean {
        IssaLog.warning("no app took the word", mapOf("error" to failure.javaClass.simpleName))
        return false
    }

    private fun requests(word: String): Sequence<Intent> = sequenceOf(
        Intent(Intent.ACTION_DEFINE).putExtra(Intent.EXTRA_TEXT, word),
        Intent(Intent.ACTION_DEFINE).setType(PLAIN_TEXT).putExtra(Intent.EXTRA_TEXT, word),
        Intent(Intent.ACTION_PROCESS_TEXT).setType(PLAIN_TEXT)
            .putExtra(Intent.EXTRA_PROCESS_TEXT, word)
            .putExtra(Intent.EXTRA_PROCESS_TEXT_READONLY, true),
    )

    private companion object {
        const val PLAIN_TEXT = "text/plain"
    }
}
