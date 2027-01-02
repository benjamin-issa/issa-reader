package com.benjaminissa.issareader.core.model

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject

/**
 * How well a read-along's narration was matched to its text. Storyteller 3's
 * letters, S best, and its own words for what each means.
 */
enum class AlignmentGrade(val letter: String, val title: String, val meaning: String) {
    S("S", "Excellent match", "Practically all of the book is matched to the narration."),
    A("A", "Strong match", "Nearly all of the book is matched to the narration."),
    B("B", "Good match", "Most of the book is matched to the narration. You may notice a few gaps."),
    C("C", "Fair match", "Much of the book is matched to the narration. Expect some gaps."),
    D("D", "Weak match", "A good part of the book isn’t matched to the narration."),
    F("F", "Failed match", "Too little of the book is matched to the narration to follow along."),
    ;

    companion object {
        fun of(letter: String?): AlignmentGrade? = entries.firstOrNull { it.letter == letter }
    }
}

/** The result of making a read-along, on 3.x: `alignmentSummary` on a book. */
@Serializable(with = AlignmentSummarySerializer::class)
data class AlignmentSummary(
    val grade: AlignmentGrade?,
    /** 0...100. How much of the text has narration. */
    val sentenceCoverage: Double? = null,
    /** 0...100. How much of the narration has text. */
    val audioCoverage: Double? = null,
) {
    /** "96% of sentences, 98% of the audio", with whichever is known. */
    val coverage: String?
        get() = listOfNotNull(
            sentenceCoverage?.let(::percent)?.let { "$it of sentences" },
            audioCoverage?.let(::percent)?.let { "$it of the audio" },
        ).joinToString(", ").ifEmpty { null }

    companion object {
        /** Down, so that nothing short of all of it is said to be. */
        fun percent(value: Double): String? = if (value.isFinite()) "${value.coerceIn(0.0, 100.0).toInt()}%" else null
    }
}

/**
 * Leniently, and never failing: it is inside every book of the catalogue, and a
 * letter this app does not know is a book without a grade.
 */
internal object AlignmentSummarySerializer : LenientObject<AlignmentSummary>("AlignmentSummary") {
    override fun read(fields: kotlinx.serialization.json.JsonObject) = AlignmentSummary(
        AlignmentGrade.of(fields.text("grade")), fields.number("sentenceCoverage"), fields.number("audioCoverage"),
    )

    override fun write(value: AlignmentSummary) = buildJsonObject {
        value.grade?.let { put("grade", JsonPrimitive(it.letter)) }
        value.sentenceCoverage?.let { put("sentenceCoverage", jsonNumber(it)) }
        value.audioCoverage?.let { put("audioCoverage", jsonNumber(it)) }
    }
}

/** Work a 3.x server is doing on a book, or has lined up: `processingJob`. */
@Serializable(with = ProcessingJobSerializer::class)
data class ProcessingJob(
    /** QUEUED, RUNNING or PAUSED. */
    val status: String?,
    val stage: String? = null,
    /** 0...1, within the stage. */
    val progress: Double? = null,
    /** What the work is: `book_align`, or `book_transcode`, which is the audio being put in another format. */
    val type: String? = null,
) {
    /** The work is on the book's read-along. One that does not say is taken to be. */
    val isReadAlong: Boolean get() = type == null || type == "book_align"
}

internal object ProcessingJobSerializer : LenientObject<ProcessingJob>("ProcessingJob") {
    override fun read(fields: kotlinx.serialization.json.JsonObject) =
        ProcessingJob(fields.text("status"), fields.text("stage"), fields.number("progress"), fields.text("type"))

    override fun write(value: ProcessingJob) = buildJsonObject {
        value.status?.let { put("status", JsonPrimitive(it)) }
        value.stage?.let { put("stage", JsonPrimitive(it)) }
        value.progress?.let { put("progress", jsonNumber(it)) }
        value.type?.let { put("type", JsonPrimitive(it)) }
    }
}

/**
 * Where a book stands with having a read-along, for its page: one answer from
 * the several things the two generations say.
 */
data class ReadAlongState(
    /**
     * Whether there is one to read now. While another is being made, the one
     * there is keeps working.
     */
    val isMade: Boolean,
    val work: Work?,
    /** The last try did not get to the end, and there is none from before. */
    val isUnfinished: Boolean,
    /** An ebook and an audiobook are here to make one from. */
    val canBeMade: Boolean,
    /** How good the one there is is. 3.x only, and not for one it did not make. */
    val summary: AlignmentSummary?,
) {
    /** What the server is doing about it now. */
    sealed interface Work {
        /** Asked for, behind other books. */
        data object Waiting : Work

        /** Held by someone on the server until they let it go on. */
        data object Paused : Work

        /**
         * Being made: which step of how many, what the step is, and how far
         * through it, 0...1.
         */
        data class Making(val step: Int, val of: Int, val stage: Stage, val progress: Double?) : Work
    }

    enum class Stage(val words: String) {
        PREPARING("getting the audiobook ready"),
        LISTENING("listening to the audiobook"),
        MATCHING("matching the text"),
    }

    companion object {
        fun of(book: Book): ReadAlongState {
            val made = book.hasFinishedReadalong
            val work = work(book.readaloud, book.processingJob?.takeIf { it.isReadAlong })
            return ReadAlongState(
                isMade = made,
                work = work,
                isUnfinished = !made && work == null && book.readaloud?.status in setOf("STOPPED", "ERROR"),
                canBeMade = book.ebook != null && book.ebook.missing != true &&
                    book.audiobook != null && book.audiobook.missing != true,
                summary = book.alignmentSummary?.takeIf { made && it.grade != null },
            )
        }

        private fun work(readaloud: ReadaloudFormat?, job: ProcessingJob?): Work? = when (job?.status ?: readaloud?.status) {
            "QUEUED", "CREATED" -> Work.Waiting
            "PAUSED" -> Work.Paused
            "RUNNING", "PROCESSING" -> {
                val progress = (job?.progress ?: readaloud?.stageProgress)?.takeIf { it.isFinite() }?.coerceIn(0.0, 1.0)
                // 3.x listens and matches. 2.x has a step before, in which it
                // cuts the audio up.
                val (first, steps) = if (job == null) 2 to 3 else 1 to 2
                when (job?.stage ?: readaloud?.currentStage) {
                    "SPLIT_TRACKS" -> Work.Making(1, 3, Stage.PREPARING, progress)
                    "TRANSCRIBE_CHAPTERS" -> Work.Making(first, steps, Stage.LISTENING, progress)
                    "SYNC_CHAPTERS" -> Work.Making(steps, steps, Stage.MATCHING, progress)
                    else -> Work.Making(1, steps, Stage.PREPARING, null)
                }
            }
            else -> null
        }

        /** "Step 1 of 2: listening to the audiobook, 42%". */
        fun line(work: Work): String = when (work) {
            Work.Waiting -> "It’s working on other books first."
            Work.Paused -> "It goes on when it’s resumed on your server."
            is Work.Making ->
                "Step ${work.step} of ${work.of}: ${work.stage.words}" +
                    (work.progress?.let { ", ${(it * 100).toInt()}%" } ?: "")
        }
    }
}

/**
 * Whether there is a finished read-along to open: the file, and not one the
 * server is still on its first try at.
 *
 * The server's status is about the copy it is building. While it makes one again
 * the status leaves ALIGNED, for hours sometimes, and the file it serves is the
 * one from before, whole. Going by the status alone took a reader's read-along
 * away for as long as that took. A finished one is known by what only finishing
 * gives it: a length, a date, or a grade.
 */
val Book.hasFinishedReadalong: Boolean
    get() {
        val readaloud = readaloud ?: return false
        if (readaloud.filepath == null || readaloud.missing == true) return false
        return readaloud.isAligned || (readaloud.duration ?: 0.0) > 0 || alignedAt != null || alignmentSummary != null
    }

/** What a tap on a read-along's controls asks the server for. */
enum class ReadAlongRequest(
    /** `restart` on `POST /books/{uuid}/process`. */
    internal val restart: String?,
) {
    /** Make one, or go on with one that stopped. */
    MAKE(null),

    /** Match the text again, from what was heard the last time. */
    MATCH_AGAIN("sync"),

    /** From nothing. */
    START_OVER("full"),
}
