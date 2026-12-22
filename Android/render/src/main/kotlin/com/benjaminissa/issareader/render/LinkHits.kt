package com.benjaminissa.issareader.render

import kotlin.math.hypot

/**
 * Finding the link under a finger, and the links on a page: the arithmetic of
 * the Swift client's `ChapterLayout+Links`.
 */
object LinkHits {
    /**
     * The links with any of their words on a page, in reading order: what
     * TalkBack offers for it, since the page is one element to it and a number
     * nobody can touch is a number nobody can follow.
     */
    fun links(links: List<ChapterLink>, page: RenderedPage): List<ChapterLink> =
        links.filter { it.range.intersection(page.characterRange).length > 0 }

    /**
     * The link a tap is meant for, or null when it is meant for none.
     *
     * Not the character under the tap and then a search for the link holding
     * it. That answers with the nearest character on the line however far off
     * it is, so the whole blank after a paragraph ending in a note number was
     * the number. This measures from the link's own rectangles.
     *
     * @param rects the rectangles a link's words cover on the page.
     * @param reach how far outside the link's own words still counts, on every
     *   side. A note number is six points wide and a finger is not, so the
     *   caller widens it, and by less where a tap has another meaning: at the
     *   page's edges it turns the page. Where two links are in reach the nearer
     *   one is meant.
     */
    fun link(
        x: Double,
        y: Double,
        reach: Double,
        links: List<ChapterLink>,
        rects: (ChapterLink) -> List<PageRect>,
    ): ChapterLink? {
        var nearest: ChapterLink? = null
        var nearestDistance = Double.POSITIVE_INFINITY
        for (link in links) {
            for (rect in rects(link)) {
                val across = maxOf(rect.minX - x, 0.0, x - rect.maxX)
                val down = maxOf(rect.minY - y, 0.0, y - rect.maxY)
                if (across > reach || down > reach) continue
                val distance = hypot(across, down)
                if (distance < nearestDistance) {
                    nearest = link
                    nearestDistance = distance
                }
            }
        }
        return nearest
    }
}
