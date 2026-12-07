package com.benjaminissa.issareader.app.model

import com.benjaminissa.issareader.core.KeyValueStore

/**
 * Whether this install has ever been signed in to a server, which is all
 * that decides between "Welcome." and "Welcome back.".
 *
 * One flag in the preferences, written when a sign-in succeeds. Not the stored
 * server address: that is written as soon as an address answers, before
 * anyone has signed in, so a new reader who typed an address and backed out
 * of the browser would be welcomed back to an app they have never used.
 *
 * An install that predates the flag is the one case the address has to
 * stand in for it. The first time the flag is asked for and found missing,
 * it is settled from the address: a reader updating from an earlier build
 * has one, and is welcomed back; a fresh install has none.
 */
object SignInHistory {
    internal const val KEY = "issa.signedInBefore"

    fun hasSignedInBefore(defaults: KeyValueStore): Boolean {
        defaults.getBooleanOrNull(KEY)?.let { return it }
        val earlier = hasEarlierUse(defaults)
        defaults.putBoolean(KEY, earlier)
        return earlier
    }

    /** A sign-in has succeeded: from here on this reader is coming back. */
    fun noteSignedIn(defaults: KeyValueStore) {
        if (defaults.getBooleanOrNull(KEY) != true) defaults.putBoolean(KEY, true)
    }

    /**
     * Whether [defaults] hold the server address an earlier run stored: that
     * one key and no other, as Swift's `InstallMarker.hasEarlierUse` reads it.
     */
    private fun hasEarlierUse(defaults: KeyValueStore): Boolean = !defaults.getString(AppModel.LAST_SERVER_KEY).isNullOrEmpty()
}

/** The sign-in form's heading and the line under it. */
enum class SignInGreeting {
    /** Nobody has signed in on this install. */
    FIRST,

    /** Somebody has. */
    RETURNING,
    ;

    val title: String
        get() = when (this) {
            FIRST -> "Welcome."
            RETURNING -> "Welcome back."
        }

    val lead: String
        get() = when (this) {
            FIRST -> "Connect to your Storyteller server for your library, sync and read-along."
            RETURNING -> "Connect to your server and pick up exactly where the narrator left off."
        }

    companion object {
        fun of(signedInBefore: Boolean): SignInGreeting = if (signedInBefore) RETURNING else FIRST
    }
}
