package com.benjaminissa.issareader.core.opds

import com.benjaminissa.issareader.core.StorageRoot
import com.benjaminissa.issareader.core.auth.TokenPersisting
import com.benjaminissa.issareader.core.diagnostics.IssaLog
import com.benjaminissa.issareader.core.networking.isWebLink
import kotlinx.serialization.KSerializer
import kotlinx.serialization.Required
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.SerializationException
import kotlinx.serialization.descriptors.PrimitiveKind
import kotlinx.serialization.descriptors.PrimitiveSerialDescriptor
import kotlinx.serialization.descriptors.SerialDescriptor
import kotlinx.serialization.encoding.Decoder
import kotlinx.serialization.encoding.Encoder
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import java.io.File
import java.net.URI
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.time.Instant
import java.time.OffsetDateTime
import java.time.format.DateTimeFormatter
import java.time.temporal.ChronoUnit
import java.util.TreeMap
import java.util.UUID

/**
 * A catalog the reader added: its name, its address, and whether it wants a
 * sign-in.
 *
 * Everything about it that is kept on the device except the password, which
 * is in Keystore-sealed storage under the catalog's [id] and nowhere else
 * ([CatalogStore]).
 */
@Serializable
data class OpdsCatalog(
    /**
     * A fresh lowercase uuid per catalog: the account its password is kept
     * under, and what a downloaded book remembers it came from.
     */
    @Required val id: String = UUID.randomUUID().toString().lowercase(),
    /**
     * What the list calls it. Filled in from the catalog's own title, and
     * the reader's to change.
     */
    val name: String,
    /** The catalog's first page, as it answered when it was added. */
    @Serializable(with = UriSerializer::class) val url: URI,
    /** To the second, which is what the list's file keeps. */
    @Required
    @Serializable(with = Iso8601Serializer::class)
    val addedAt: Instant = Instant.now().truncatedTo(ChronoUnit.SECONDS),
    @Required val needsSignIn: Boolean = false,
    val username: String? = null,
    /**
     * Null for a catalog with no sign-in, and read as [SignInScheme.CHALLENGE]
     * for one saved without it.
     */
    val signInScheme: SignInScheme? = null,
) {
    /** How the username and password reach a catalog that wants them. */
    @Serializable
    enum class SignInScheme {
        /**
         * The server challenges (`WWW-Authenticate: Basic` or `Digest`) and
         * the challenge is answered. Nearly every catalog.
         */
        @SerialName("challenge") CHALLENGE,

        /**
         * The server's 401 carries an OPDS Authentication Document offering
         * Basic and no challenge header to answer, so the header is sent
         * with each request to the catalog's own origin.
         */
        @SerialName("basicHeader") BASIC_HEADER,
    }

    /** Where this catalog's sign-in may be sent, and nowhere else. */
    val origin: OpdsOrigin? get() = OpdsOrigin.of(url)

    /** Whether the catalog is spoken to over plain `http://`. */
    val isCleartext: Boolean get() = url.scheme?.lowercase() == "http"

    /**
     * The address a row shows, so two catalogs with one name can be told
     * apart: the host and path, without the scheme or a query that may hold
     * a key.
     */
    val displayAddress: String
        get() {
            val origin = origin ?: return url.toString()
            val isDefault = origin.port == (if (origin.isEncrypted) 443 else 80)
            val host = if (origin.host.contains(':')) "[${origin.host}]" else origin.host
            val path = (url.path ?: "").removeSuffix("/")
            return host + (if (isDefault) "" else ":${origin.port}") + path
        }

    /** An address as the one string it is. */
    internal object UriSerializer : KSerializer<URI> {
        override val descriptor: SerialDescriptor =
            PrimitiveSerialDescriptor("com.benjaminissa.issareader.core.opds.Address", PrimitiveKind.STRING)

        override fun serialize(encoder: Encoder, value: URI) = encoder.encodeString(value.toString())

        override fun deserialize(decoder: Decoder): URI = try {
            URI(decoder.decodeString())
        } catch (error: Exception) {
            throw SerializationException("not an address", error)
        }
    }

    /** A date as the list's file writes one: `2026-12-01T09:00:00Z`, as Swift's `.iso8601` strategy does. */
    internal object Iso8601Serializer : KSerializer<Instant> {
        override val descriptor: SerialDescriptor =
            PrimitiveSerialDescriptor("com.benjaminissa.issareader.core.opds.Iso8601", PrimitiveKind.STRING)

        override fun serialize(encoder: Encoder, value: Instant) =
            encoder.encodeString(DateTimeFormatter.ISO_INSTANT.format(value.truncatedTo(ChronoUnit.SECONDS)))

        override fun deserialize(decoder: Decoder): Instant = try {
            OffsetDateTime.parse(decoder.decodeString()).toInstant()
        } catch (error: Exception) {
            throw SerializationException("not a date", error)
        }
    }
}

/**
 * The reader's catalogs, kept on this device.
 *
 * A small JSON file under the app's storage root, and the passwords apart
 * from it, in Keystore-sealed storage: through [TokenPersisting], the same
 * seam the server's token goes through, so a test uses memory and the file
 * never holds a secret. Removing a catalog removes its password.
 *
 * Synchronous, behind a lock: the list is a handful of rows, read once at
 * launch and written when the reader adds, renames or removes one.
 *
 * @param directory where `catalogs.json` goes; a test passes a temporary one.
 * @param secrets where passwords go: Keystore-sealed storage in the app.
 */
class CatalogStore(directory: File = defaultDirectory, private val secrets: TokenPersisting) {
    private val file = File(directory, "catalogs.json")
    private val lock = Any()
    private var cached: List<OpdsCatalog>? = null

    /**
     * Rows this build could not read, kept as they were and written back.
     * A row a later build wrote in another shape must not be dropped by an
     * older one saving the list: its password would stay in storage with
     * nothing left to show or remove it.
     */
    private var unreadable: List<JsonObject> = emptyList()

    /** Every catalog, in the order added. */
    val catalogs: List<OpdsCatalog> get() = synchronized(lock) { load() }

    fun catalog(id: String): OpdsCatalog? = catalogs.firstOrNull { it.id == id }

    /**
     * Adds a catalog, with its password when it has one.
     *
     * The password first: a catalog listed as signed in with no password
     * behind it would ask the reader for one they have just typed. Storage
     * that refuses the write fails the add.
     *
     * @return false when the password or the list could not be kept.
     */
    fun add(catalog: OpdsCatalog, password: String? = null): Boolean = synchronized(lock) {
        if (password != null && !secrets.write(password, catalog.id)) return false
        val all = load().filter { it.id != catalog.id } + catalog
        if (!save(all)) {
            if (password != null) secrets.delete(catalog.id)
            return false
        }
        true
    }

    /** Replaces a catalog's record: a new name, or a sign-in that changed. */
    fun update(catalog: OpdsCatalog): Boolean = synchronized(lock) {
        val all = load().toMutableList()
        val index = all.indexOfFirst { it.id == catalog.id }
        if (index < 0) return false
        all[index] = catalog
        save(all)
    }

    /**
     * Takes a catalog off the list, and its password out of storage.
     *
     * The password goes whether or not the list could be written: a
     * catalog still listed without one asks for it again, which is right; a
     * password kept for a catalog that is gone is a credential nothing shows
     * and nothing would ever remove.
     */
    fun remove(id: String): Boolean = synchronized(lock) {
        val forgotten = secrets.delete(id)
        val all = load()
        if (all.none { it.id == id }) return forgotten
        save(all.filter { it.id != id }) && forgotten
    }

    fun password(id: String): String? = secrets.read(id)

    /** Keeps a new password for a catalog already on the list. */
    fun setPassword(password: String, id: String): Boolean = secrets.write(password, id)

    // The file

    private fun load(): List<OpdsCatalog> {
        cached?.let { return it }
        val found = ArrayList<OpdsCatalog>()
        val kept = ArrayList<JsonObject>()
        val rows = try {
            (json.parseToJsonElement(file.readText()) as? JsonObject)?.get("catalogs") as? JsonArray
        } catch (_: Exception) {
            null
        }
        if (rows != null) {
            val seen = HashSet<String>()
            for (row in rows.take(MAXIMUM_CATALOGS)) {
                if (row !is JsonObject) continue
                val catalog = try {
                    json.decodeFromJsonElement(OpdsCatalog.serializer(), row).takeIf { it.url.isWebLink }
                } catch (_: Exception) {
                    null
                }
                if (catalog == null) {
                    kept.add(row)
                    continue
                }
                if (seen.add(catalog.id)) found.add(catalog)
            }
        }
        unreadable = kept
        cached = found
        return found
    }

    private fun save(catalogs: List<OpdsCatalog>): Boolean = try {
        file.parentFile?.mkdirs()
        val rows = catalogs.map { json.encodeToJsonElement(OpdsCatalog.serializer(), it) } + unreadable
        val document = JsonObject(mapOf("version" to JsonPrimitive(1), "catalogs" to JsonArray(rows)))
        // Beside the list and then over it, so a write cut short leaves the
        // list as it was.
        val scratch = File(file.parentFile, "${file.name}.tmp")
        scratch.writeText(json.encodeToString(JsonElement.serializer(), sorted(document)))
        Files.move(
            scratch.toPath(), file.toPath(), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE,
        )
        cached = catalogs
        true
    } catch (error: Exception) {
        IssaLog.failure("save catalogs", error)
        false
    }

    companion object {
        /** `StorageRoot/Catalogs`. */
        val defaultDirectory: File get() = StorageRoot.directory("Catalogs")

        /**
         * More than any reader keeps, and a bound on what a damaged file can
         * make the list draw.
         */
        internal const val MAXIMUM_CATALOGS = 200

        /**
         * Strict about a row's shape, as Swift's decoder is: a value of the
         * wrong type fails the row rather than being coerced, and the row is
         * kept unread.
         */
        private val json = Json {
            ignoreUnknownKeys = true
            explicitNulls = false
            encodeDefaults = true
        }

        /** Every object's keys in order, as Swift writes the file (`.sortedKeys`). */
        private fun sorted(element: JsonElement): JsonElement = when (element) {
            is JsonObject -> JsonObject(TreeMap(element.mapValues { sorted(it.value) }))
            is JsonArray -> JsonArray(element.map(::sorted))
            else -> element
        }
    }
}
