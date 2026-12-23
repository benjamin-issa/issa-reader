package com.benjaminissa.issareader.app.ui.reader

import android.content.Context
import android.content.Intent
import android.net.Uri
import com.benjaminissa.issareader.core.diagnostics.IssaLog
import com.benjaminissa.issareader.epub.BookLink

/**
 * What opens a link that leaves the book: the reader's browser, or another app
 * they have let answer for the site, for a web address, and their mail app for
 * an email one. Null for a place in the book, which never leaves the app.
 */
internal fun outsideIntent(link: BookLink): Intent? = when (link) {
    // `BROWSABLE`, so that only what is prepared to be opened from a web page
    // is asked: a book is no more to be trusted than one.
    is BookLink.Web -> Intent(Intent.ACTION_VIEW, Uri.parse(link.url)).addCategory(Intent.CATEGORY_BROWSABLE)
    is BookLink.Mail -> Intent(Intent.ACTION_SENDTO, Uri.fromParts("mailto", link.address, null))
    is BookLink.Place, is BookLink.OffSpine -> null
}

/**
 * Opens a link that leaves the book. A phone with nothing to open it with does
 * nothing: there is nothing the reader could do about it here.
 */
internal fun Context.openOutside(link: BookLink) {
    val intent = outsideIntent(link) ?: return
    try {
        startActivity(intent)
    } catch (e: Exception) {
        // Said without the address, which is the book's and the reader's business.
        IssaLog.info("link not opened", mapOf("kind" to if (link is BookLink.Mail) "mail" else "web", "why" to e.javaClass.simpleName))
    }
}
