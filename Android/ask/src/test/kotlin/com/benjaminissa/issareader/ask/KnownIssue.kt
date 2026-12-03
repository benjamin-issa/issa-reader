package com.benjaminissa.issareader.ask

/**
 * Swift Testing's `withKnownIssue`, for JUnit: [block] asserts the behaviour
 * that is wanted and is known not to hold yet.
 *
 * Passes while [block] fails an assertion, so the suite stays green with the
 * gap on record. Once something fixes it and [block] passes, this fails with
 * "known issue fixed: flip this test", so the test is turned into an ordinary
 * one rather than left asserting nothing.
 */
internal inline fun expectKnownIssue(issue: String, block: () -> Unit) {
    try {
        block()
    } catch (_: AssertionError) {
        return
    }
    throw AssertionError("known issue fixed: flip this test ($issue)")
}
