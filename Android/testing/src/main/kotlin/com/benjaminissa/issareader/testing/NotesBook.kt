package com.benjaminissa.issareader.testing

import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.util.zip.CRC32
import java.util.zip.DeflaterOutputStream
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

/**
 * The book links and footnotes are tested against, zipped from the folder
 * `Packages/IssaEPUB/Tests/Fixtures/notes`. `NotesBook.swift` in
 * `Packages/IssaEPUB/Tests` says what is in it.
 */
object NotesBook {
    /** What the goldens call the book. There is no such file: only its text is committed. */
    const val PATH = "Packages/IssaEPUB/Tests/Fixtures/notes.epub"

    private val members = listOf(
        "mimetype", "META-INF/container.xml", "OEBPS/content.opf", "OEBPS/nav.xhtml", "OEBPS/book.css",
        "OEBPS/ch1.xhtml", "OEBPS/ch2.xhtml", "OEBPS/notes.xhtml", "OEBPS/loose.xhtml",
    )

    /** The whole archive. */
    fun bytes(): ByteArray {
        val out = ByteArrayOutputStream()
        ZipOutputStream(out).use { zip ->
            for (name in members) zip.store(name, Fixtures.epub("notes/$name").readBytes())
            // The plan of the board's room, drawn here because it cannot be read as text.
            zip.store("OEBPS/images/plan.png", picture(width = 160, height = 100))
        }
        return out.toByteArray()
    }

    private fun ZipOutputStream.store(name: String, payload: ByteArray) {
        putNextEntry(
            ZipEntry(name).apply {
                method = ZipEntry.STORED
                size = payload.size.toLong()
                crc = CRC32().apply { update(payload) }.value
            },
        )
        write(payload)
        closeEntry()
    }

    /** A black rectangle, as a PNG. By hand, because `:testing` is on the device too, which has no `ImageIO`. */
    private fun picture(width: Int, height: Int): ByteArray {
        fun chunk(kind: String, body: ByteArray): ByteArray {
            val typed = kind.toByteArray() + body
            val crc = CRC32().apply { update(typed) }.value.toInt()
            return ByteBuffer.allocate(typed.size + 8).putInt(body.size).put(typed).putInt(crc).array()
        }
        val header = ByteBuffer.allocate(13).putInt(width).putInt(height).put(byteArrayOf(8, 0, 0, 0, 0)).array()
        val pixels = ByteArrayOutputStream()
        // Each row is a byte that says it is not filtered, then a byte a pixel.
        DeflaterOutputStream(pixels).use { it.write(ByteArray(height * (width + 1))) }
        val signature = byteArrayOf(0x89.toByte(), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A)
        return signature + chunk("IHDR", header) + chunk("IDAT", pixels.toByteArray()) + chunk("IEND", ByteArray(0))
    }
}
