// SPDX-License-Identifier: GPL-3.0-or-later
// Fetches bounded GitHub release metadata with conditional requests and Atom fallback.
package io.github.anisharyal09.anice.update

import android.content.Context
import android.content.SharedPreferences
import android.text.style.BulletSpan
import android.util.Xml
import androidx.core.text.HtmlCompat
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import org.xmlpull.v1.XmlPullParser
import java.io.ByteArrayOutputStream
import java.net.HttpURLConnection
import java.net.URL
import javax.net.ssl.HttpsURLConnection

internal data class ReleaseResponse(val status: Int, val body: String = "", val etag: String? = null)
internal fun interface ReleaseTransport {
    suspend fun request(url: String, method: String, etag: String?): ReleaseResponse
}

internal class GithubReleaseTransport(
    private val openConnection: (URL) -> HttpsURLConnection = { it.openConnection() as HttpsURLConnection },
) : ReleaseTransport {
    override suspend fun request(url: String, method: String, etag: String?): ReleaseResponse {
        var target = URL(url)
        repeat(6) {
            currentCoroutineContext().ensureActive()
            require(target.protocol == "https" && target.userInfo == null && (target.port == -1 || target.port == 443) &&
                target.host.lowercase() in setOf("api.github.com", "github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com", "github-releases.githubusercontent.com")) { "Untrusted update URL" }
            val connection = openConnection(target)
            try {
                connection.apply {
                    requestMethod = method
                    connectTimeout = 10_000
                    readTimeout = 15_000
                    instanceFollowRedirects = false
                    setRequestProperty("Accept", "application/vnd.github+json")
                    if (etag != null) setRequestProperty("If-None-Match", etag)
                }
                currentCoroutineContext().ensureActive()
                val status = connection.responseCode
                currentCoroutineContext().ensureActive()
                if (status in 300..399 && status != HttpURLConnection.HTTP_NOT_MODIFIED) {
                    val location = connection.getHeaderField("Location") ?: error("Missing redirect location")
                    target = URL(target, location)
                } else {
                    if (method == "HEAD" || status != HttpURLConnection.HTTP_OK) return ReleaseResponse(status)
                    require(connection.contentLengthLong <= 2_097_152) { "Release metadata is too large" }
                    val data = ByteArrayOutputStream()
                    connection.inputStream.use { input ->
                        val buffer = ByteArray(8192)
                        while (true) {
                            currentCoroutineContext().ensureActive()
                            val count = input.read(buffer)
                            currentCoroutineContext().ensureActive()
                            if (count < 0) break
                            require(data.size() + count <= 2_097_152) { "Release metadata is too large" }
                            data.write(buffer, 0, count)
                        }
                    }
                    currentCoroutineContext().ensureActive()
                    return ReleaseResponse(status, data.toString(Charsets.UTF_8.name()), connection.getHeaderField("ETag"))
                }
            } finally { connection.disconnect() }
        }
        error("Too many update redirects")
    }
}

internal sealed interface DiscoveryResult {
    data class Available(val release: AvailableRelease) : DiscoveryResult
    data object UpToDate : DiscoveryResult
    data object Deferred : DiscoveryResult
    data class Failed(val message: String) : DiscoveryResult
}

internal class ReleaseDiscovery(private val preferences: SharedPreferences, private val transport: ReleaseTransport = GithubReleaseTransport()) {
    private companion object {
        const val ATOM_NAMESPACE = "http://www.w3.org/2005/Atom"
        val atomHeading = Regex("""<(/?)h([1-6])(?:\s[^<>]*)?>""", RegexOption.IGNORE_CASE)
    }

    private data class AtomNotes(val text: String, val html: Boolean)

    constructor(context: Context) : this(context.applicationContext.getSharedPreferences("update_preferences", Context.MODE_PRIVATE))
    var includeBeta: Boolean
        get() = preferences.getBoolean("include_beta", false)
        set(value) { preferences.edit().putBoolean("include_beta", value).apply() }
    var automaticChecks: Boolean
        get() = preferences.getBoolean("automatic_checks", true)
        set(value) { preferences.edit().putBoolean("automatic_checks", value).apply() }
    fun skip(tag: String) { preferences.edit().putString("skipped_tag", tag).apply() }

    fun nextAutomaticCheck(now: Long = System.currentTimeMillis()): Long {
        val failures = preferences.getInt("failures", 0).coerceIn(0, 7)
        val last = preferences.getLong("last_attempt", 0L)
        val success = preferences.getLong("last_success", 0L)
        return UpdateSchedule.nextCheck(now, success, last, failures)
    }

    fun isEligible(release: AvailableRelease): Boolean =
        release.version.tag != preferences.getString("skipped_tag", null) && (includeBeta || !release.version.prerelease)

    fun shouldNotify(release: AvailableRelease): Boolean {
        if (!automaticChecks || !isEligible(release)) return false
        val previous = UpdateVersion.parse(preferences.getString(notificationKey(release), "").orEmpty())
        return previous == null || release.version > previous
    }

    fun markNotified(release: AvailableRelease) {
        preferences.edit().putString(notificationKey(release), release.version.tag).apply()
    }

    private fun notificationKey(release: AvailableRelease) =
        if (release.version.prerelease) "notified_prerelease" else "notified_stable"

    suspend fun cachedNotice(current: UpdateVersion): AvailableRelease? = withContext(Dispatchers.IO) {
        try {
            cachedRelease(current)?.takeIf(::isEligible)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            null
        }
    }

    suspend fun check(current: UpdateVersion, force: Boolean = false, now: Long = System.currentTimeMillis()): DiscoveryResult = withContext(Dispatchers.IO) {
        currentCoroutineContext().ensureActive()
        if (!force && !automaticChecks) return@withContext DiscoveryResult.Deferred
        val failures = preferences.getInt("failures", 0).coerceIn(0, 7)
        if (!force && now < nextAutomaticCheck(now)) {
            try {
                val cached = cachedRelease(current)
                if (cached != null) return@withContext if (isEligible(cached))
                    DiscoveryResult.Available(cached) else DiscoveryResult.Deferred
                val source = preferences.getString("last_source", null)
                if (failures == 0 && preferences.getLong("last_success", 0L) > 0L &&
                    (source == "atom" || (source == "api" && preferences.contains("cached_releases")))) {
                    return@withContext DiscoveryResult.UpToDate
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                return@withContext DiscoveryResult.Deferred
            }
            return@withContext DiscoveryResult.Deferred
        }
        preferences.edit().putLong("last_attempt", now).apply()
        try {
            val endpoint = "https://api.github.com/repos/anisharyal09/aniCe/releases?per_page=100"
            var response = transport.request(endpoint, "GET", preferences.getString("etag", null))
            currentCoroutineContext().ensureActive()
            if (response.status == HttpURLConnection.HTTP_NOT_MODIFIED && preferences.getString("cached_releases", null) == null) {
                preferences.edit().remove("etag").apply()
                response = transport.request(endpoint, "GET", null)
                currentCoroutineContext().ensureActive()
            }
            val release = when (response.status) {
                HttpURLConnection.HTTP_OK -> {
                    // Validate metadata before replacing the conditional-request cache.
                    val selected = ReleaseCatalog.fromJson(response.body, current, includeBeta)
                    currentCoroutineContext().ensureActive()
                    preferences.edit().putString("cached_releases", response.body).putString("etag", response.etag).putString("last_source", "api").apply()
                    selected
                }
                HttpURLConnection.HTTP_NOT_MODIFIED -> {
                    val cached = preferences.getString("cached_releases", null) ?: error("Update cache missing")
                    ReleaseCatalog.fromJson(cached, current, includeBeta).also { preferences.edit().putString("last_source", "api").apply() }
                }
                HttpURLConnection.HTTP_FORBIDDEN, 429 -> fromAtom(current).also {
                    currentCoroutineContext().ensureActive()
                    preferences.edit().putString("last_source", "atom")
                        .putString("atom_tag", it?.version?.tag).putString("atom_notes", it?.notes).apply()
                }
                else -> error("GitHub returned HTTP ${response.status}")
            }
            currentCoroutineContext().ensureActive()
            preferences.edit().putInt("failures", 0).putLong("last_success", now).apply()
            if (release != null && release.version.tag != preferences.getString("skipped_tag", null)) DiscoveryResult.Available(release)
            else DiscoveryResult.UpToDate
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            currentCoroutineContext().ensureActive()
            preferences.edit().putInt("failures", (failures + 1).coerceAtMost(7)).apply()
            DiscoveryResult.Failed(error.message ?: "Unable to check for updates")
        }
    }

    private fun cachedRelease(current: UpdateVersion): AvailableRelease? {
        // Read the source, tag and notes from the same preference snapshot.
        val cache = preferences.all
        if (cache["last_source"] == "api") {
            return (cache["cached_releases"] as? String)?.let { ReleaseCatalog.fromJson(it, current, includeBeta) }
        }
        val version = (cache["atom_tag"] as? String)?.let(UpdateVersion::parse) ?: return null
        if (version <= current || (!includeBeta && version.prerelease)) return null
        val notes = (cache["atom_notes"] as? String).orEmpty()
        return AvailableRelease(version, notes, ReleaseCatalog.assetUrl(version), null)
    }

    private suspend fun fromAtom(current: UpdateVersion): AvailableRelease? {
        val response = transport.request("$RELEASE_ROOT.atom", "GET", null)
        currentCoroutineContext().ensureActive()
        check(response.status == HttpURLConnection.HTTP_OK) { "Update feed unavailable (HTTP ${response.status})" }
        require(!response.body.contains("<!DOCTYPE", ignoreCase = true) && !response.body.contains("<!ENTITY", ignoreCase = true) &&
            !response.body.contains('\u0000')) { "Unsupported update feed." }
        val parser = Xml.newPullParser()
        parser.setFeature(XmlPullParser.FEATURE_PROCESS_NAMESPACES, true)
        parser.setFeature(XmlPullParser.FEATURE_PROCESS_DOCDECL, false)
        parser.setInput(response.body.reader())
        val entries = mutableMapOf<UpdateVersion, AtomNotes>()
        val releasePrefix = "$RELEASE_ROOT/tag/"
        var inEntry = false
        var version: UpdateVersion? = null
        var contentType: String? = null
        var html = false
        val notes = StringBuilder()
        var event = parser.eventType
        while (event != XmlPullParser.END_DOCUMENT) {
            if (event == XmlPullParser.START_TAG && parser.namespace == ATOM_NAMESPACE) {
                when {
                    parser.depth == 2 && parser.name == "entry" -> {
                        inEntry = true
                        version = null
                        contentType = null
                        html = false
                        notes.clear()
                    }
                    inEntry && parser.depth == 3 && parser.name == "link" -> {
                        val rel = parser.getAttributeValue(null, "rel")
                        val href = parser.getAttributeValue(null, "href").orEmpty()
                        if ((rel == null || rel == "alternate") && href.startsWith(releasePrefix)) {
                            version = UpdateVersion.parse(href.removePrefix(releasePrefix))
                        }
                    }
                    inEntry && parser.depth == 3 && parser.name == "content" -> {
                        contentType = parser.getAttributeValue(null, "type") ?: "text"
                        html = contentType == "html"
                    }
                }
            } else if (event == XmlPullParser.TEXT && inEntry && parser.depth == 3 &&
                (contentType == "html" || contentType == "text")) {
                notes.append(parser.text.orEmpty().take(ReleaseNotes.MAX_RAW_CHARS - notes.length))
            } else if (event == XmlPullParser.END_TAG && parser.namespace == ATOM_NAMESPACE && inEntry) {
                if (parser.depth == 3 && parser.name == "content") {
                    contentType = null
                } else if (parser.depth == 2 && parser.name == "entry") {
                    version?.let { entries.putIfAbsent(it, AtomNotes(notes.toString(), html)) }
                    inEntry = false
                }
            }
            event = parser.next()
        }
        for ((candidate, entryNotes) in entries.toSortedMap(compareByDescending { it.code })) {
            currentCoroutineContext().ensureActive()
            if (candidate <= current || (!includeBeta && candidate.prerelease)) continue
            val asset = ReleaseCatalog.assetUrl(candidate)
            val status = transport.request(asset, "HEAD", null).status
            currentCoroutineContext().ensureActive()
            if (status == HttpURLConnection.HTTP_OK) {
                val text = if (entryNotes.html) atomHtmlToNotes(entryNotes.text) else entryNotes.text.trim()
                return AvailableRelease(candidate, text, asset, null)
            }
        }
        return null
    }

    private fun atomHtmlToNotes(html: String): String {
        // Keep heading and list structure for the native renderer; discard HTML spans and images.
        val withHeadings = atomHeading.replace(html) { tag ->
            if (tag.groupValues[1] == "/") "</p>" else "<p>${"#".repeat(tag.groupValues[2].toInt())} "
        }
        val flags = HtmlCompat.FROM_HTML_MODE_COMPACT and HtmlCompat.FROM_HTML_SEPARATOR_LINE_BREAK_PARAGRAPH.inv()
        val parsed = HtmlCompat.fromHtml(withHeadings, flags)
        val text = StringBuilder(parsed)
        parsed.getSpans(0, parsed.length, BulletSpan::class.java)
            .map { parsed.getSpanStart(it) }.distinct().sortedDescending()
            .forEach { text.insert(it, "- ") }
        return text.take(ReleaseNotes.MAX_RAW_CHARS).toString().replace("\uFFFC", "").trim()
    }
}
