package com.benjaminissa.issareader.render

/**
 * One link in a chapter that a tap can follow.
 *
 * @property range the characters to tap, with no space or line break at either
 *   end: the blank after a line that ends in a note number is not the number.
 * @property href as the book wrote it. `EpubPackage.link` says where it leads.
 * @property ordinal which of the document's links it is, counting from 0 and
 *   counting the ones that are not marked. This is how `NoteFinder` finds it
 *   again.
 * @property isMarkedNote whether the publisher marked it as the number of a
 *   note. A link that is not so marked can still turn out to be one; see
 *   `NoteFinder`.
 */
data class ChapterLink(
    val range: TextRange,
    val href: String,
    val ordinal: Int,
    val isMarkedNote: Boolean,
)
