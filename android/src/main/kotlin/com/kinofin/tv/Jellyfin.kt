package com.kinofin.tv

import android.os.SystemClock
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import kotlin.math.roundToInt
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.ExperimentalSerializationApi
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonNamingStrategy

/** Who this TV is to Jellyfin: one ID for the life of the install, and the TV's name. `pixels`: how many its screen has for one of the design's [px]. */
data class Device(val id: String, val name: String, val pixels: Float)

sealed class Failure : IOException() {
    class Unreachable : Failure()
    class NotJellyfin : Failure()
    class SignedOut : Failure()
    /** Not what was asked for. Without the words that came: a token can be among them. */
    class Garbled : Failure()
    class Moved(val to: String?) : Failure()
    class Server(val status: Int) : Failure()
}

@OptIn(ExperimentalSerializationApi::class)
val json = Json {
    ignoreUnknownKeys = true
    coerceInputValues = true
    explicitNulls = false
    encodeDefaults = true
    // Its messages quote what came, and a crash report would keep that.
    exceptionsWithDebugInfo = false
    // Jellyfin's names are these with a capital: "runTimeTicks" is "RunTimeTicks".
    namingStrategy = JsonNamingStrategy { _, _, name -> name.replaceFirstChar(Char::uppercaseChar) }
}

/** One server and the person signed in there, or nobody yet. The calls and their fields are KinofinKit's (JellyfinClient). `server`: the ID it had then. */
class Jellyfin(val base: String, private val device: Device, val token: String? = null, val userId: String? = null, private val server: String? = null) {
    private val unnamed = """MediaBrowser Client="Kinofin TV", Device="${headerSafe(device.name)}", DeviceId="${device.id}", Version="$VERSION""""
    private val authorization = if (token == null) unnamed else """$unnamed, Token="$token""""

    // Signing in

    /** Asked without the sign-in, so it may be asked of anything at the address. Another server there is not the one it was. */
    suspend fun publicInfo(): PublicInfo = try {
        get<PublicInfo>(PUBLIC_INFO).also { if (server != null && it.id != server) throw Failure.Unreachable() }
    } catch (e: Failure.Server) {
        throw if (e.status == 404) Failure.NotJellyfin() else e
    } catch (e: Failure.Garbled) {
        // A router's page or another app answered.
        throw Failure.NotJellyfin()
    }

    private val meeting = Mutex()
    @Volatile private var met: Long? = null

    /**
     * Over https the certificate says whose server it is. Over plain http another machine may have the address by now, so it says who it
     * is before it is sent the sign-in, and again after a minute without a word from it.
     */
    private suspend fun meet() {
        if (token == null || !base.startsWith("http:")) return
        meeting.withLock {
            if (met?.let { SystemClock.elapsedRealtime() - it < 60_000 } == true) return
            publicInfo()
            met = SystemClock.elapsedRealtime()
        }
    }

    suspend fun quickConnectEnabled(): Boolean = get("/QuickConnect/Enabled")
    suspend fun quickConnect(): QuickConnect = read(exchange("POST", "/QuickConnect/Initiate"))
    suspend fun quickConnectApproved(secret: String): Boolean = get<QuickConnect>("/QuickConnect/Connect", "secret" to secret).authenticated
    suspend fun signIn(quickConnectSecret: String): SignedIn = post("/Users/AuthenticateWithQuickConnect", QuickConnectSignIn(quickConnectSecret))
    suspend fun signIn(name: String, password: String): SignedIn = post("/Users/AuthenticateByName", PasswordSignIn(name, password))
    suspend fun signOut() { exchange("POST", "/Sessions/Logout") }

    // Browsing

    private val list = arrayOf(
        "userId" to userId, "enableUserData" to "true", "fields" to "Overview,Genres,DateCreated",
        // Logo, though none is drawn: without it Jellyfin sends an episode that has a Thumb of its own without its show's backdrop.
        "enableImageTypes" to "Primary,Backdrop,Logo,Thumb",
    )

    /** Of the whole server. One set to group films into collections lists each collection in place of its films, and a collection has no page here. */
    private val titles = arrayOf(*list, "recursive" to "true", "collapseBoxSetItems" to "false")

    suspend fun views(): List<Item> = get<Page>("/UserViews", "userId" to userId).items
    suspend fun resume(): List<Item> =
        get<Page>("/UserItems/Resume", *list, "mediaTypes" to "Video", "limit" to "20", "enableTotalRecordCount" to "false").items
    /** Asks for no total, which nobody reads: for that Jellyfin 10 looks up the next episode of every show ever watched, not only of these. */
    suspend fun nextUp(): List<Item> = get<Page>("/Shows/NextUp", *list, "limit" to "20", "enableTotalRecordCount" to "false", patient = true).items

    /** The newest in a library, watched ones too: asked for neither, the server leaves the watched out. */
    suspend fun latest(library: String, type: String? = null): List<Item> = coroutineScope {
        fun ask(played: Boolean) = async {
            get<List<Item>>("/Items/Latest", *list, "parentId" to library, "limit" to "20", "isPlayed" to "$played", "includeItemTypes" to type, patient = true)
        }
        val (watched, unwatched) = ask(true) to ask(false)
        (unwatched.await() + watched.await()).distinctBy { it.id }.sortedByDescending { it.dateCreated.orEmpty() }.take(20)
    }

    /** The total comes with the first page alone, where it is read: the server goes through the library once more to count. */
    suspend fun items(type: String, sort: Sort, filter: Filter, start: Int, count: Int = PAGE): Page = get(
        "/Items", *titles, "includeItemTypes" to type, "sortBy" to sort.field,
        "sortOrder" to if (sort.ascending) "Ascending" else "Descending", "startIndex" to "$start", "limit" to "$count",
        "filters" to filter.field, "enableTotalRecordCount" to if (start > 0) "false" else null, patient = true)

    suspend fun items(ids: List<String>): List<Item> =
        if (ids.isEmpty()) emptyList() else get<Page>("/Items", *titles, "ids" to ids.joinToString(",")).items

    suspend fun search(words: String): List<Item> = get<Page>(
        "/Items", *titles, "includeItemTypes" to "Movie,Series", "searchTerm" to words, "limit" to "24").items

    suspend fun item(id: String): Item = get("/Items/${encoded(id)}", "userId" to userId)
    suspend fun seasons(show: String): List<Item> = get<Page>("/Shows/${encoded(show)}/Seasons", *list).items
    /** Every episode of a show, but for those the server only knows of and has no file for. `from`: that one and the few after it alone. */
    suspend fun episodes(show: String, from: String? = null): List<Item> =
        get<Page>("/Shows/${encoded(show)}/Episodes", *list, "isMissing" to "false", "startItemId" to from, "limit" to from?.let { "10" }, patient = true).items
    suspend fun segments(id: String): List<Segment> = get<Segments>("/MediaSegments/${encoded(id)}").items

    suspend fun markWatched(id: String, watched: Boolean) {
        exchange(if (watched) "POST" else "DELETE", "/UserPlayedItems/${encoded(id)}", listOf("userId" to userId))
    }

    suspend fun markFavorite(id: String, favorite: Boolean) {
        exchange(if (favorite) "POST" else "DELETE", "/UserFavoriteItems/${encoded(id)}", listOf("userId" to userId))
    }

    /** Takes a title out of Continue Watching: it was never begun. */
    suspend fun forgetPlace(id: String) {
        exchange("POST", "/UserItems/${encoded(id)}/UserData", listOf("userId" to userId), """{"PlaybackPositionTicks":0}""")
    }

    // Playing

    /** Reports go out one after another: one that overtook the next would leave an older place behind. */
    val reports = Mutex()

    suspend fun playbackInfo(id: String, ask: PlaybackAsk): PlaybackInfo = post("/Items/${encoded(id)}/PlaybackInfo", ask, patient = true)

    /** `event`: nothing for the start, then "Progress" and "Stopped". */
    suspend fun report(event: String, report: Report) {
        exchange("POST", "/Sessions/Playing" + if (event.isEmpty()) "" else "/$event", body = json.encodeToString(report))
    }

    /**
     * One of an item's pictures, `width` pixels wide at most. With a `height`, the two are its place in the design: it comes just large enough to fill that on this
     * screen, whatever its shape, with an eighth to spare, because it grows under the remote. The `maxWidth` beside it leaves room for a still 2.39 to 1 and is there
     * for two others: a picture whose size Jellyfin doesn't know, which it would send whole, and a film's own frame where a poster should be, of which only a strip
     * shows. Menus in 720p keep 1080p's `maxWidth`, because that strip is enlarged even then. The tag changes when the picture does.
     */
    fun picture(item: String, kind: String, tag: String, width: Int, height: Int? = null): String {
        fun here(side: Float) = (side * device.pixels).roundToInt()
        val most = (width * 1.6f * maxOf(device.pixels, 1f)).roundToInt()
        val size = if (height == null) "maxWidth=$width" else "maxWidth=$most&fillWidth=${here(width * 1.125f)}&fillHeight=${here(height * 1.125f)}"
        return "$base/Items/${encoded(item)}/Images/$kind?tag=${encoded(tag)}&$size&quality=90"
    }

    // Plumbing

    private suspend inline fun <reified T> get(path: String, vararg query: Pair<String, String?>, patient: Boolean = false): T =
        read(exchange("GET", path, query.toList(), patient = patient))

    private suspend inline fun <reified B, reified T> post(path: String, body: B, patient: Boolean = false): T =
        read(exchange("POST", path, body = json.encodeToString(body), patient = patient))

    /** Off the screen's thread: a page of ninety titles takes a stick a while. */
    private suspend inline fun <reified T> read(text: String): T = withContext(Dispatchers.Default) {
        try {
            json.decodeFromString<T>(text)
        } catch (e: IllegalArgumentException) {
            throw Failure.Garbled()
        }
    }

    /** `patient`: a minute rather than ten seconds, for what a busy server takes longer over. */
    private suspend fun exchange(
        method: String, path: String, query: List<Pair<String, String?>> = emptyList(), body: String? = null, patient: Boolean = false,
    ): String = withContext(Dispatchers.IO) {
        if (path != PUBLIC_INFO) meet()
        val asked = query.mapNotNull { (name, value) -> value?.let { "$name=${encoded(it)}" } }.joinToString("&")
        try {
            val connection = URL(base + path + if (asked.isEmpty()) "" else "?$asked").openConnection() as HttpURLConnection
            connection.requestMethod = method
            connection.connectTimeout = 10_000
            connection.readTimeout = if (patient) 60_000 else 10_000
            // Followed nowhere: the sign-in stays with its server.
            connection.instanceFollowRedirects = false
            connection.setRequestProperty("Authorization", if (path == PUBLIC_INFO) unnamed else authorization)
            connection.setRequestProperty("Accept", "application/json")
            if (method == "POST") {
                connection.doOutput = true
                if (body != null) connection.setRequestProperty("Content-Type", "application/json")
                val bytes = body.orEmpty().toByteArray()
                connection.setFixedLengthStreamingMode(bytes.size)
                connection.outputStream.use { it.write(bytes) }
            }
            val status = connection.responseCode
            // Read to the end either way: only then is the connection used again.
            val answer = (if (status < 400) connection.inputStream else connection.errorStream)?.bufferedReader()?.use { it.readText() }.orEmpty()
            when {
                status == 401 -> throw Failure.SignedOut()
                status in 300..399 -> throw Failure.Moved(connection.getHeaderField("Location"))
                status !in 200..299 -> throw Failure.Server(status)
                // Hotel Wi-Fi's sign-in page, or a proxy's.
                connection.contentType.orEmpty().startsWith("text/html") -> throw if (path == PUBLIC_INFO) Failure.NotJellyfin() else Failure.Unreachable()
            }
            if (met != null) met = SystemClock.elapsedRealtime()
            answer
        } catch (e: Failure) {
            throw e
        } catch (e: IOException) {
            throw Failure.Unreachable()
        }
    }

    companion object {
        const val VERSION = "0.1.0"
        const val PAGE = 90
        private const val PUBLIC_INFO = "/System/Info/Public"

        private fun encoded(text: String): String = URLEncoder.encode(text, "UTF-8")

        /** A header is ASCII, and a quote would end the field. Jellyfin drops a session with no device name. */
        fun headerSafe(name: String): String =
            name.replace('’', '\'').filter { it.code in 32..126 && it != '"' }.trim().ifEmpty { "TV" }
    }
}

// What Jellyfin sends

@Serializable data class PublicInfo(val id: String, val serverName: String = "Jellyfin", val version: String = "")
@Serializable data class QuickConnect(val secret: String = "", val code: String = "", val authenticated: Boolean = false)
@Serializable data class SignedIn(val user: User, val accessToken: String)
@Serializable data class User(val id: String, val name: String)
@Serializable data class Page(val items: List<Item> = emptyList(), val totalRecordCount: Int = 0)
@Serializable data class Segments(val items: List<Segment> = emptyList())
@Serializable data class Segment(val type: String = "", val startTicks: Long = 0, val endTicks: Long = 0)
@Serializable data class Chapter(val name: String? = null, val startPositionTicks: Long = 0)

@Serializable data class Item(
    val id: String,
    val name: String = "",
    val type: String = "",
    val productionYear: Int? = null,
    val runTimeTicks: Long? = null,
    val officialRating: String? = null,
    val communityRating: Double? = null,
    val genres: List<String> = emptyList(),
    val overview: String? = null,
    val dateCreated: String? = null,
    val imageTags: Map<String, String> = emptyMap(),
    val backdropImageTags: List<String> = emptyList(),
    val parentBackdropItemId: String? = null,
    val parentBackdropImageTags: List<String> = emptyList(),
    val seriesId: String? = null,
    val seriesName: String? = null,
    val seriesPrimaryImageTag: String? = null,
    val seasonId: String? = null,
    val indexNumber: Int? = null,
    val parentIndexNumber: Int? = null,
    val collectionType: String? = null,
    val userData: UserData = UserData(),
    val people: List<Person> = emptyList(),
    val chapters: List<Chapter> = emptyList(),
)

@Serializable data class UserData(
    val playbackPositionTicks: Long = 0,
    /** As the server says it. Jellyfin 12 leaves this on while a watched title is seen again. */
    @SerialName("played") private val marked: Boolean = false,
    val isFavorite: Boolean = false, val lastPlayedDate: String? = null,
) {
    /** Watched, and not started again since. */
    val played: Boolean get() = marked && playbackPositionTicks <= 0
}

@Serializable data class Person(
    val id: String = "", val name: String = "", val role: String? = null, val type: String = "", val primaryImageTag: String? = null,
)

@Serializable data class PlaybackInfo(val mediaSources: List<MediaSource> = emptyList(), val playSessionId: String = "")

@Serializable data class MediaSource(
    val id: String? = null,
    val container: String? = null,
    val runTimeTicks: Long? = null,
    val supportsDirectPlay: Boolean = false,
    val transcodingUrl: String? = null,
    val bitrate: Int? = null,
    val defaultAudioStreamIndex: Int? = null,
    val defaultSubtitleStreamIndex: Int? = null,
    val mediaStreams: List<MediaStream> = emptyList(),
)

@Serializable data class MediaStream(
    val index: Int = 0,
    val type: String = "",
    val codec: String? = null,
    val language: String? = null,
    val title: String? = null,
    val displayTitle: String? = null,
    val channels: Int? = null,
    val isExternal: Boolean = false,
    val isForced: Boolean = false,
    val isHearingImpaired: Boolean = false,
    val isTextSubtitleStream: Boolean = false,
    /** "SDR" or "HDR". */
    val videoRange: String? = null,
    val deliveryUrl: String? = null,
)

// What it is sent

@Serializable private data class QuickConnectSignIn(val secret: String)
@Serializable private data class PasswordSignIn(val username: String, val pw: String)

@Serializable data class PlaybackAsk(
    val userId: String?,
    val deviceProfile: DeviceProfile,
    val startTimeTicks: Long,
    val mediaSourceId: String? = null,
    /** Left out, the server picks the tracks from the person's settings there. -1 is no subtitles. */
    val audioStreamIndex: Int? = null,
    val subtitleStreamIndex: Int? = null,
    val enableDirectPlay: Boolean = true,
    val enableDirectStream: Boolean = true,
    val enableTranscoding: Boolean = true,
    val autoOpenLiveStream: Boolean = false,
)

@Serializable data class Report(
    val itemId: String,
    val mediaSourceId: String?,
    val playSessionId: String,
    val positionTicks: Long,
    val isPaused: Boolean,
    val playMethod: String,
    val audioStreamIndex: Int?,
    val subtitleStreamIndex: Int?,
    val canSeek: Boolean = true,
    /** Stopped only: the session ends, and the server keeps the place it has. */
    val failed: Boolean? = null,
)

/** What this TV plays itself, as Jellyfin asks for it. */
@Serializable data class DeviceProfile(
    val directPlayProfiles: List<DirectPlay>,
    val transcodingProfiles: List<Transcoding>,
    val codecProfiles: List<Codec>,
    val subtitleProfiles: List<Subtitle>,
    val name: String = "Kinofin TV",
    val maxStreamingBitrate: Int = 120_000_000,
    val maxStaticBitrate: Int = 120_000_000,
) {
    @Serializable data class DirectPlay(val container: String, val videoCodec: String, val audioCodec: String, val type: String = "Video")
    @Serializable data class Transcoding(
        val audioCodec: String,
        val videoCodec: String,
        /** Not MP4 pieces: a film's first ones begin a moment before zero there, and ExoPlayer refuses them ("Top bit not zero"). */
        val container: String = "ts",
        val protocol: String = "hls",
        val type: String = "Video",
        val context: String = "Streaming",
        val maxAudioChannels: String = "6",
    )
    @Serializable data class Codec(val codec: String, val conditions: List<Condition>, val type: String = "Video")
    @Serializable data class Condition(val condition: String, val property: String, val value: String, val isRequired: Boolean = false)
    @Serializable data class Subtitle(val format: String, val method: String)
}
