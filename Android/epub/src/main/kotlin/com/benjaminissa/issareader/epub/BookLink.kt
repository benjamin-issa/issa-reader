package com.benjaminissa.issareader.epub

import com.benjaminissa.issareader.core.model.removingPercentEncoding
import java.text.Normalizer

/**
 * Where a link in a book leads, decided from its href alone.
 *
 * A book is a file from anywhere, and its links are written by whoever wrote
 * it. So this is a list of what is allowed rather than of what is not: the web,
 * an email address, and a place in the same book. Everything else is refused,
 * the app's own `issareader:` first among them, because a book that could open
 * one would be a book that could open another book, or sign the reader in
 * somewhere. On Android the list matters for a second reason: `intent:` and
 * `content:` name things on the phone itself. A refused link is null, and the
 * page does not mark it.
 */
sealed interface BookLink {
    /** A page on the web: `http` or `https`, with a real host and no user name. */
    data class Web(val url: String) : BookLink

    /** An email address, and nothing else the link carried. */
    data class Mail(val address: String) : BookLink

    /** A place in one of the book's own chapters. */
    data class Place(val spineIndex: Int, val fragment: String?) : BookLink

    /**
     * A file of the book's that is not one of its chapters: an endnotes file a
     * publisher left out of the reading order. There is no page of it to turn
     * to, but a note in it can still be shown. Only with an id, which is what a
     * note is found by: a link to the file alone, as from a plate to a larger
     * copy of it, leads to nothing this reader can show, and is refused.
     */
    data class OffSpine(val href: String, val fragment: String) : BookLink

    companion object {
        /**
         * The longest web address that is followed. Browsers take more; no
         * address printed in a book is near it, and one that is longer is
         * carrying something other than a place.
         */
        internal const val LONGEST_ADDRESS = 2_048

        /**
         * @param href as the book wrote it.
         * @param relativeTo archive path of the chapter it is written in.
         * @param spineIndex where a file is in the reading order, if it is in it.
         * @param exists whether the book holds a file there that could be read.
         *   Asked only of one that is not in the reading order. A link to one
         *   that is not there, or is a picture, is refused, so it is not drawn
         *   as something to tap.
         */
        fun resolve(
            href: String,
            relativeTo: String,
            spineIndex: (String) -> Int?,
            exists: (String) -> Boolean,
        ): BookLink? {
            val written = href.trimmingWhitespaceAndNewlines()
            if (written.isEmpty()) return null
            scheme(written)?.let { scheme ->
                val rest = written.substring(scheme.length + 1)
                return when (scheme) {
                    "http", "https" -> webAddress(scheme, rest)?.let { Web(it) }
                    "mailto" -> mailAddress(rest)?.let { Mail(it) }
                    else -> null
                }
            }
            // `//example.com/x` borrows the scheme of the page it is on, and a
            // page in a book has none.
            if (written.startsWith("//") || written == "#") return null
            val path = EpubPackage.resolve(written, relativeTo)
            val fragment = EpubPackage.fragmentIdentifier(written)
            spineIndex(path)?.let { return Place(it, fragment) }
            return if (fragment != null && exists(path)) OffSpine(path, fragment) else null
        }

        /**
         * The id a link's fragment names, among those that exist.
         *
         * Tried as written and only then decoded: `#caf%C3%A9` names the id
         * `café`, and an id that really is written `100%25` must not be decoded
         * away from itself.
         */
        fun identifier(fragment: String, exists: (String) -> Boolean): String? {
            if (exists(fragment)) return fragment
            return fragment.removingPercentEncoding()?.takeIf { it != fragment && exists(it) }
        }

        // Reading an address

        /**
         * The scheme of an href, lowercased, or null for a path in the book.
         *
         * Letters, digits, `+`, `-` and `.` up to the first colon, opening with
         * a letter. Anything else before the colon makes it a path, which is
         * then looked for in the book and not found.
         */
        internal fun scheme(href: String): String? {
            val colon = href.indexOf(':')
            if (colon < 1 || !isAsciiLetter(href[0].code)) return null
            val name = href.substring(0, colon)
            if (!name.all { isAsciiLetter(it.code) || isAsciiDigit(it.code) || it in "+-." }) return null
            return name.lowercase()
        }

        /** [rest] is what follows `http:`. */
        private fun webAddress(scheme: String, rest: String): String? {
            if (!rest.startsWith("//")) return null
            val afterSlashes = rest.substring(2)
            val end = afterSlashes.indexOfFirst { it in "/?#" }.let { if (it < 0) afterSlashes.length else it }
            var authority = afterSlashes.substring(0, end)
            // A browser reads `\` as `/` and a parser that follows the letter
            // does not, so the two would disagree about which host this is.
            if ('\\' in authority) return null
            // `https://the-bank.example@elsewhere.example/` goes elsewhere. The
            // name before the `@` is there to be read, not used, so it does not
            // leave.
            authority = authority.substringAfterLast('@')

            var port = ""
            val colon = authority.lastIndexOf(':')
            if (colon >= 0) {
                val digits = authority.substring(colon + 1)
                if (!digits.all { isAsciiDigit(it.code) }) return null
                if (digits.isNotEmpty()) {
                    val number = digits.toIntOrNull()?.takeIf { it in 1..65_535 } ?: return null
                    port = ":$number"
                }
                authority = authority.substring(0, colon)
            }
            val host = realHost(authority) ?: return null
            val address = "$scheme://$host$port${escaped(afterSlashes.substring(end))}"
            return address.takeIf { it.toByteArray(Charsets.UTF_8).size <= LONGEST_ADDRESS }
        }

        /**
         * A host someone could have printed in a book: names joined by dots,
         * the last of them not a number.
         *
         * So `localhost`, `192.168.1.1` and `[::1]` are refused with the empty
         * ones. They name the reader's own phone and their own network, and a
         * book has no business sending a browser there. Neither has it any with
         * `x.localhost`, which a browser sends to the same place,
         * `router.local`, or `192.168.1.0x1`, where a last name written as a
         * hexadecimal number makes the whole of it an address.
         */
        internal fun realHost(written: String): String? {
            // Composed first: `é` written as two characters is the same name.
            val host = Normalizer.normalize(written, Normalizer.Form.NFC).lowercase()
            // A name in another alphabet is allowed, with the marks and figures
            // it is written with, and it is the browser's to show; anything that
            // could be read as punctuation is not.
            val isWritable = host.codePoints().allMatch { scalar ->
                isAsciiLetter(scalar) || isAsciiDigit(scalar) ||
                    scalar == '.'.code || scalar == '-'.code || scalar == '_'.code ||
                    (scalar > 0x7F && (Character.isAlphabetic(scalar) || isMarkOrFigure(scalar)))
            }
            if (!isWritable) return null
            val labels = host.split('.')
            if (labels.size < 2 || labels.any { it.isEmpty() }) return null
            if (isNumber(labels.last()) || labels.last() == "localhost" || labels.last() == "local") return null
            // Counted before it is spelled out as well as after. Each character
            // comes out as one or more, so none of these could fit, and
            // spelling out a name costs the square of its length: a book could
            // stall its own chapter with a few long ones.
            if (labels.any { it.codePointCount(0, it.length) > LONGEST_LABEL }) return null
            val spelled = labels.map { punycoded(it) }
            return if (spelled.all { it.length <= LONGEST_LABEL }) spelled.joinToString(".") else null
        }

        /** The longest name DNS allows between two dots. */
        private const val LONGEST_LABEL = 63

        /**
         * Whether a browser reads the last name of a host as a number, and so
         * the host as an address: all digits, or `0x` and then only hexadecimal
         * ones, of which there may be none.
         */
        private fun isNumber(label: String): Boolean = label.all { isAsciiDigit(it.code) } ||
            (label.startsWith("0x") && label.drop(2).all { isAsciiDigit(it.code) || it in 'a'..'f' })

        private fun isMarkOrFigure(scalar: Int): Boolean = when (Character.getType(scalar)) {
            Character.NON_SPACING_MARK.toInt(),
            Character.COMBINING_SPACING_MARK.toInt(),
            Character.DECIMAL_DIGIT_NUMBER.toInt(),
            -> true
            else -> false
        }

        /**
         * [rest] is what follows `mailto:`. A subject or a body the book wrote
         * would be put in the reader's own mail for them to send, so everything
         * from the `?` on is dropped.
         */
        private fun mailAddress(rest: String): String? {
            val address = rest.takeWhile { it != '?' && it != '#' }
                .removingPercentEncoding()?.trimmingWhitespaceAndNewlines() ?: return null
            val halves = address.split('@')
            if (halves.size != 2 || halves[0].isEmpty()) return null
            if (address.toByteArray(Charsets.UTF_8).size > 254) return null
            if (!halves[0].all { isAsciiLetter(it.code) || isAsciiDigit(it.code) || it in ".!$'*+=_~-" }) return null
            val host = realHost(halves[1]) ?: return null
            return "${halves[0]}@$host"
        }

        // Characters

        private fun isAsciiLetter(scalar: Int): Boolean =
            scalar in 'a'.code..'z'.code || scalar in 'A'.code..'Z'.code

        private fun isAsciiDigit(scalar: Int): Boolean = scalar in '0'.code..'9'.code

        private const val HEX = "0123456789ABCDEF"

        /**
         * The path, query and fragment with everything a URL may not hold
         * written as escapes: a space, an accent, a stray `%`, a second `#`.
         * What is already escaped is left as it is.
         */
        internal fun escaped(text: String): String {
            val bytes = text.toByteArray(Charsets.UTF_8)
            fun isHex(index: Int) = index < bytes.size && bytes[index].toInt().toChar().uppercaseChar() in HEX
            val out = StringBuilder()
            var inFragment = false
            for ((index, byte) in bytes.withIndex()) {
                val value = byte.toInt() and 0xFF
                val character = value.toChar()
                var allowed = isAsciiLetter(value) || isAsciiDigit(value) || character in "-._~:/?@!$&'()*+,;="
                if (character == '#' && !inFragment) {
                    inFragment = true
                    allowed = true
                }
                if (allowed || (character == '%' && isHex(index + 1) && isHex(index + 2))) {
                    out.append(character)
                } else {
                    out.append('%').append(HEX[value shr 4]).append(HEX[value and 0xF])
                }
            }
            return out.toString()
        }

        /**
         * One label of a host as DNS spells it (RFC 3492): `bücher` is
         * `xn--bcher-kva`. Written out so that both platforms hand the browser
         * the same address, whatever each system's own URL type makes of the
         * original.
         */
        internal fun punycoded(label: String): String {
            val scalars = label.codePoints().toArray()
            val basic = scalars.filter { it < 0x80 }
            if (basic.size == scalars.size) return label

            val output = StringBuilder()
            for (scalar in basic) output.append(scalar.toChar())
            if (basic.isNotEmpty()) output.append('-')
            var next = 0x80
            var delta = 0
            var bias = 72
            var handled = basic.size
            while (handled < scalars.size) {
                val smallest = scalars.filter { it >= next }.minOrNull() ?: break
                delta += (smallest - next) * (handled + 1)
                next = smallest
                for (scalar in scalars) {
                    if (scalar < next) delta += 1
                    if (scalar != next) continue
                    var remaining = delta
                    var step = 36
                    while (true) {
                        val threshold = if (step <= bias) 1 else if (step >= bias + 26) 26 else step - bias
                        if (remaining < threshold) break
                        output.append(digit(threshold + (remaining - threshold) % (36 - threshold)))
                        remaining = (remaining - threshold) / (36 - threshold)
                        step += 36
                    }
                    output.append(digit(remaining))
                    // The bias for the next one, from how far this one was.
                    var spread = if (handled == basic.size) delta / 700 else delta / 2
                    spread += spread / (handled + 1)
                    var turns = 0
                    while (spread > 455) {
                        spread /= 35
                        turns += 36
                    }
                    bias = turns + 36 * spread / (spread + 38)
                    delta = 0
                    handled += 1
                }
                delta += 1
                next += 1
            }
            return "xn--$output"
        }

        private fun digit(value: Int): Char = (if (value < 26) value + 97 else value - 26 + 48).toChar()
    }
}

/**
 * Where a link in one of this book's chapters leads, or null when it is
 * refused. This is what decides both whether the page marks a link and what
 * tapping it does, so the two can never disagree.
 *
 * @param base archive path of the chapter the link is written in.
 */
fun EpubPackage.link(href: String, base: String): BookLink? = BookLink.resolve(
    href,
    relativeTo = base,
    spineIndex = { path -> spine.indexOfFirst { it.href == path }.takeIf { it >= 0 } },
    // What is shown of a file with no page is read out of it by `NoteFinder`,
    // and nothing can be read out of `plan.png#x`.
    exists = { path -> path in archive && manifest.values.any { it.href == path && it.isDocument } },
)
