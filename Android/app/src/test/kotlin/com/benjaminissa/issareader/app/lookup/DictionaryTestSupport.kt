package com.benjaminissa.issareader.app.lookup

import com.benjaminissa.issareader.render.LookUpTerm
import com.benjaminissa.issareader.render.TextRange
import kotlinx.coroutines.Dispatchers
import java.io.File
import java.io.RandomAccessFile

/** The dictionary the app ships, read from the source tree. */
internal val shippedDictionary: File =
    listOf("src/main/assets", "app/src/main/assets").map { File(it, DictionaryBytes.ASSET) }.first { it.isFile }

/** A dictionary file as the app opens it. */
internal fun dictionaryBytes(file: File): DictionaryBytes {
    val opened = RandomAccessFile(file, "r")
    return DictionaryBytes(opened.channel, 0, opened.length(), opened)
}

/** A dictionary read on whichever thread asks. */
internal fun dictionary(file: File = shippedDictionary): EnglishDictionary =
    EnglishDictionary(Dispatchers.Unconfined) { dictionaryBytes(file) }

/** A term with [text] selected and its last word pressed. */
internal fun termFor(text: String): LookUpTerm =
    checkNotNull(LookUpTerm.of(text, TextRange(0, text.length), text.length - 1)) { "nothing to look up in “$text”" }
