package com.benjaminissa.issareader.ask

import java.io.File
import java.util.zip.CRC32
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

/**
 * A minimal EPUB 2 written for a test: one paragraph per spine file, an NCX
 * for the navigation, and nothing else. Swift's `TestEPUB` (in
 * `FrontMatterClassifierTests`), over `java.util.zip`.
 */
internal object TestEpub {
    /** One spine file: its path, its navigation title (none for an untitled file), and its one paragraph. */
    data class Chapter(val href: String, val navTitle: String?, val bodyText: String)

    fun write(file: File, title: String, authors: List<String>, chapters: List<Chapter>) {
        val container = """
            |<?xml version="1.0" encoding="UTF-8"?>
            |<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
            |  <rootfiles>
            |    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
            |  </rootfiles>
            |</container>
        """.trimMargin()
        val creators = authors.joinToString("\n") { "<dc:creator>${escape(it)}</dc:creator>" }
        val manifestItems = chapters.withIndex().joinToString("\n") { (index, chapter) ->
            "<item id=\"s$index\" href=\"${chapter.href}\" media-type=\"application/xhtml+xml\"/>"
        }
        val spineItems = chapters.indices.joinToString("\n") { "<itemref idref=\"s$it\"/>" }
        val opf = """
            |<?xml version="1.0" encoding="UTF-8"?>
            |<package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="uid">
            |  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            |    <dc:identifier id="uid">urn:uuid:frontmatter-test</dc:identifier>
            |    <dc:title>${escape(title)}</dc:title>
            |    $creators
            |    <dc:language>en</dc:language>
            |  </metadata>
            |  <manifest>
            |    <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
            |    $manifestItems
            |  </manifest>
            |  <spine toc="ncx">
            |    $spineItems
            |  </spine>
            |</package>
        """.trimMargin()
        val navPoints = chapters.withIndex().mapNotNull { (index, chapter) ->
            val navTitle = chapter.navTitle ?: return@mapNotNull null
            """
                |<navPoint id="np$index" playOrder="${index + 1}">
                |  <navLabel><text>${escape(navTitle)}</text></navLabel>
                |  <content src="${chapter.href}"/>
                |</navPoint>
            """.trimMargin()
        }.joinToString("\n")
        val ncx = """
            |<?xml version="1.0" encoding="UTF-8"?>
            |<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
            |  <navMap>
            |    $navPoints
            |  </navMap>
            |</ncx>
        """.trimMargin()

        ZipOutputStream(file.outputStream()).use { zip ->
            // The mimetype first and stored, as the specification asks.
            val mimetype = "application/epub+zip".toByteArray()
            zip.putNextEntry(
                ZipEntry("mimetype").apply {
                    method = ZipEntry.STORED
                    size = mimetype.size.toLong()
                    compressedSize = mimetype.size.toLong()
                    crc = CRC32().apply { update(mimetype) }.value
                },
            )
            zip.write(mimetype)
            zip.closeEntry()
            fun entry(name: String, text: String) {
                zip.putNextEntry(ZipEntry(name))
                zip.write(text.toByteArray())
                zip.closeEntry()
            }
            entry("META-INF/container.xml", container)
            entry("OEBPS/content.opf", opf)
            entry("OEBPS/toc.ncx", ncx)
            for (chapter in chapters) {
                entry(
                    "OEBPS/${chapter.href}",
                    """
                        |<?xml version="1.0" encoding="UTF-8"?>
                        |<html xmlns="http://www.w3.org/1999/xhtml">
                        |  <body><p>${escape(chapter.bodyText)}</p></body>
                        |</html>
                    """.trimMargin(),
                )
            }
        }
    }

    private fun escape(text: String): String =
        text.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace("\"", "&quot;")
}
