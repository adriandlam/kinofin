package com.kinofin.tv

import java.io.File
import java.net.URI
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import kotlin.math.max
import kotlin.math.roundToInt
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

// The app's rules, as KinofinModels has them for the Mac, iPhone and iPad: change one there, check it here.
// No Android in this file, so RulesTest runs them without a TV.

/** Jellyfin counts in ten-millionths of a second. */
const val TICKS_PER_MS = 10_000L

// Words

/** "2 hr 53 min", "47 min". */
fun length(ticks: Long): String {
    val minutes = max(1, (ticks / 600_000_000.0).roundToInt())
    val (hours, rest) = minutes / 60 to minutes % 60
    return when {
        hours == 0 -> "$rest min"
        rest == 0 -> "$hours hr"
        else -> "$hours hr $rest min"
    }
}

/** "4:27", "1:04:27". */
fun clock(ms: Long): String {
    val seconds = max(0, ms) / 1000
    val (h, m, s) = Triple(seconds / 3600, seconds / 60 % 60, seconds % 60)
    return if (h > 0) "%d:%02d:%02d".format(Locale.ROOT, h, m, s) else "%d:%02d".format(Locale.ROOT, m, s)
}

/** A moment as Jellyfin writes it, so that the two compare as they are. */
fun utc(ms: Long): String = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss", Locale.ROOT).apply { timeZone = TimeZone.getTimeZone("UTC") }.format(Date(ms))

/** "S4, E7", or "Special 1". */
val Item.number: String
    get() = when {
        indexNumber == null -> ""
        parentIndexNumber == null -> "E$indexNumber"
        parentIndexNumber == 0 -> "Special $indexNumber"
        else -> "S$parentIndexNumber, E$indexNumber"
    }

val Item.started: Boolean get() = userData.playbackPositionTicks > 0

/** How far a started title is, nothing for one that isn't. */
val Item.progress: Float?
    get() = runTimeTicks?.takeIf { started && it > 0 }?.let { (userData.playbackPositionTicks.toFloat() / it).coerceIn(0f, 1f) }

/** "12 min left". No length, no time left. */
val Item.timeLeft: String?
    get() = runTimeTicks?.takeIf { started && it > userData.playbackPositionTicks }?.let { length(it - userData.playbackPositionTicks) + " left" }

/**
 * Genre, year and length, or a show's seasons, with commas between them (owner, 2026-12-22: never dots). `seasons` is counted from the
 * episodes: Jellyfin's ChildCount counts Specials too, and among the newest titles it can be the number of new episodes.
 */
fun facts(item: Item, seasons: Int? = null): String = listOfNotNull(
    item.genres.firstOrNull(),
    item.productionYear?.toString(),
    if (item.type == "Series") seasons?.takeIf { it > 0 }?.let { if (it == 1) "1 Season" else "$it Seasons" } else item.runTimeTicks?.let(::length),
).joinToString(", ")

// Home and a show's page

/** What is under way, newest first, then each other show's next episode: one row, and a show in it once. */
fun continueWatching(resume: List<Item>, next: List<Item>): List<Item> = (resume + next).distinctBy { it.seriesId ?: it.id }

/** Whether what the server said at `answered` is a minute old: back in the app it is asked again [HomeSnapshotBuilder.freshFor]. Not while it never answered. */
fun stale(answered: Long?, now: Long): Boolean = answered != null && now - answered >= 60_000

/** Home's spotlight: the five newest titles nobody has watched, those with a picture first. */
fun spotlight(recent: List<Item>): List<Item> {
    val unwatched = recent.filter { !it.userData.played }.sortedByDescending { it.dateCreated.orEmpty() }
    return unwatched.filter { it.backdropImageTags.isNotEmpty() }.ifEmpty { unwatched }.take(5)
}

/** Specials come after every season, as the show's page lists them. */
private val Item.place: Pair<Int, Int> get() = (parentIndexNumber?.takeIf { it > 0 } ?: Int.MAX_VALUE) to (indexNumber ?: 0)
private val order = compareBy<Item>({ it.place.first }, { it.place.second })

/**
 * The episode Play aims at: the one part way through and played last; else the first unwatched after the last one
 * watched; else the first. A half-watched episode left before the last one finished doesn't hold Play back.
 */
fun nextEpisode(episodes: List<Item>): Item? {
    val resuming = episodes.filter { it.started }.maxByOrNull { it.userData.lastPlayedDate.orEmpty() }
    val finished = episodes.filter { it.userData.played }.maxOfOrNull { it.userData.lastPlayedDate.orEmpty() }.orEmpty()
    if (resuming != null && resuming.userData.lastPlayedDate.orEmpty() >= finished) return resuming
    val sorted = episodes.sortedWith(order)
    val regular = sorted.filter { it.parentIndexNumber != 0 }.ifEmpty { sorted }
    val last = regular.indexOfLast { it.userData.played }
    return regular.drop(last + 1).firstOrNull { !it.userData.played } ?: regular.firstOrNull { !it.userData.played } ?: regular.firstOrNull()
}

/** What plays after an episode. A special only leads to the next special. */
fun episodeAfter(current: Item, episodes: List<Item>): Item? {
    val run = episodes.filter { (it.parentIndexNumber == 0) == (current.parentIndexNumber == 0) }.sortedWith(order)
    val at = run.indexOfFirst { it.id == current.id }
    return if (at < 0) null else run.getOrNull(at + 1)
}

/**
 * The same from the few episodes the server lists from this one on, when it can only be that: the next number, or the next season's first. A long
 * show's whole list is 2.8 MB, and was asked for at every start. Null where the whole list has to say, as after the last one or without numbers.
 */
fun rightAfter(current: Item, few: List<Item>): Item? {
    val (season, number) = (current.parentIndexNumber ?: return null) to (current.indexNumber ?: return null)
    return episodeAfter(current, few)?.takeIf {
        it.parentIndexNumber == season && it.indexNumber == number + 1 || season > 0 && it.parentIndexNumber == season + 1 && it.indexNumber == 1
    }
}

/** Hide Spoilers: an episode after the one you're on, not yet begun, keeps its picture and words back. */
fun hidden(episode: Item, next: Item?): Boolean =
    next != null && !episode.userData.played && !episode.started && order.compare(episode, next) > 0

/** Search puts names that start with the words first, then those with a word that does, then the rest. */
fun ranked(found: List<Item>, words: String): List<Item> = found.sortedBy { item ->
    when {
        item.name.startsWith(words, ignoreCase = true) -> 0
        item.name.contains(" $words", ignoreCase = true) -> 1
        else -> 2
    }
}

enum class Sort(val title: String, val field: String, val ascending: Boolean = false) {
    Added("Date Added", "DateCreated"), Title("Title", "SortName", ascending = true), Year("Year", "ProductionYear"),
    Rating("Rating", "CommunityRating"), Runtime("Runtime", "Runtime")
}

enum class Filter(val title: String, val field: String?) { All("All", null), Unwatched("Unwatched", "IsUnplayed"), Favorites("Favorites", "IsFavorite") }

// Addresses

/**
 * The addresses to ask, in order, for the one typed. A scheme or a port typed is meant; only what was left out is guessed:
 * https first, then http where it doesn't cross the internet, on Jellyfin's port before the web's.
 */
fun addresses(typed: String): List<String> {
    val text = typed.trim().trimEnd('/')
    if (text.isEmpty()) return emptyList()
    val said = if ("://" in text) text else "https://$text"
    val uri = runCatching { URI(said) }.getOrNull() ?: return emptyList()
    val host = uri.host ?: return emptyList()
    if (uri.scheme.lowercase() !in listOf("http", "https") || uri.userInfo != null || uri.query != null || uri.fragment != null) return emptyList()
    val path = uri.rawPath.orEmpty()
    fun at(scheme: String, port: Int) = "$scheme://$host" + (if (port > 0) ":$port" else "") + path
    if ("://" in text) return listOf(at(uri.scheme.lowercase(), uri.port))
    val secure = at("https", uri.port)
    return when {
        !staysHome(host) -> listOf(secure)
        uri.port > 0 -> listOf(secure, at("http", uri.port))
        else -> listOf(secure, at("http", 8096), at("http", -1))
    }
}

/** Where a proxy sends plain http on to https, on the same host; nothing for any other answer [RedirectPolicy]. */
fun secured(base: String, to: String?): String? {
    val (from, target) = runCatching { URI(base) to URI(to.orEmpty()) }.getOrNull() ?: return null
    if (from.scheme != "http" || !target.scheme.equals("https", ignoreCase = true) || !target.host.equals(from.host, ignoreCase = true)) return null
    return "https://${from.host}" + (if (target.port > 0) ":${target.port}" else "") + from.rawPath.orEmpty()
}

/** Plain http to somewhere else than home: what is typed can be read on the way. */
fun exposed(base: String): Boolean = base.startsWith("http:") && !staysHome(URI(base).host.orEmpty())

/** A private IP or ".local" name on this network, or the tailnet, whose traffic is already encrypted. */
fun staysHome(host: String): Boolean {
    val name = host.lowercase()
    if (name.endsWith(".local") || name.endsWith(".ts.net")) return true
    val parts = name.split(".").map { it.toIntOrNull() ?: return false }
    if (parts.size != 4) return false
    val (a, b) = parts
    return a == 10 || a == 127 || a == 192 && b == 168 || a == 169 && b == 254 || a == 172 && b in 16..31 || a == 100 && b in 64..127
}

// Playing

/** What this TV's decoders and its sound output take. `widths`: each video codec with the widest picture it does. */
data class Abilities(val widths: Map<String, Int>, val audio: List<String>, val dolbyVision: Boolean)

fun profile(can: Abilities): DeviceProfile {
    val ranges = listOf("SDR", "HDR10", "HDR10Plus", "HLG", "DOVIWithHDR10", "DOVIWithHDR10Plus", "DOVIWithHLG", "DOVIWithSDR", "DOVIWithEL", "DOVIWithELHDR10Plus") +
        // Dolby Vision with nothing beneath it is green and purple without its own decoder.
        if (can.dolbyVision) listOf("DOVI") else emptyList()
    return DeviceProfile(
        directPlayProfiles = listOf(DeviceProfile.DirectPlay("mkv,webm,mp4,m4v,mov,ts,mpegts,m2ts,avi", can.widths.keys.joinToString(","), can.audio.joinToString(","))),
        // H.264 first: the server converts to the first it can, and one with no hardware encoder can't make HEVC in time. HEVC
        // stays listed, so an HEVC film with sound this TV can't play still goes through untouched.
        transcodingProfiles = listOf(DeviceProfile.Transcoding(
            audioCodec = listOf("eac3", "ac3", "aac").filter { it in can.audio }.joinToString(","),
            videoCodec = listOf("h264", "hevc").filter { it in can.widths }.joinToString(","))),
        codecProfiles = can.widths.map { (codec, width) ->
            DeviceProfile.Codec(codec, listOfNotNull(
                DeviceProfile.Condition("LessThanEqual", "Width", "$width"),
                DeviceProfile.Condition("EqualsAny", "VideoRangeType", ranges.joinToString("|")).takeIf { codec != "h264" },
                // No TV decodes 10-bit H.264: the picture breaks up instead of failing.
                DeviceProfile.Condition("LessThanEqual", "VideoBitDepth", "8").takeIf { codec == "h264" }))
        },
        subtitleProfiles = listOf("subrip", "srt", "ass", "ssa", "webvtt", "vtt", "mov_text", "pgssub", "dvbsub").map { DeviceProfile.Subtitle(it, "Embed") } +
            listOf("vtt", "srt", "subrip", "ass", "ssa").map { DeviceProfile.Subtitle(it, "External") },
    )
}

/**
 * The sound to name where the server picked one this TV can't play: one in the same language that it can, as full (up to 5.1) and
 * no commentary, so that the file comes as it is; else the picked one, which the server then converts. Two that don't say their
 * language may be in two. Not named, a sound without a default mark isn't looked at, and the film plays without any
 * [PlaybackDecision.preferredAudioIndex].
 */
fun soundToName(source: MediaSource, plays: List<String>): Int? {
    val sounds = source.mediaStreams.filter { it.type == "Audio" }
    val picked = sounds.firstOrNull { it.index == source.defaultAudioStreamIndex } ?: sounds.firstOrNull() ?: return null
    if (picked.codec in plays) return null
    val language = picked.language?.takeIf { it.isNotEmpty() && it != "und" } ?: return picked.index
    return (sounds.filter {
        it.codec in plays && it.language == language && (it.channels ?: 0) >= minOf(picked.channels ?: 0, 6) && "commentary" !in it.title.orEmpty().lowercase()
    }.maxByOrNull { it.channels ?: 0 } ?: picked).index
}

/** What the player opens, and how the server serves it. */
data class Stream(val url: String, val method: String)

/** What a film the server has to encode again is asked for at: a good 1080p. Left open, it takes the most a player says it takes. */
const val CONVERTED = 20_000_000

/** Why the server won't send the file as it is, but for the account's internet limit: Jellyfin weighs that one when it decides, never when it streams [PlaybackDecision]. */
private fun MediaSource.reasons(limits: Boolean): Set<String> {
    val url = transcodingUrl ?: return emptySet()
    // Subtitles sent beside the picture still count as not supported; only those burned in touch it.
    val burned = "SubtitleMethod=Encode" in url
    return Regex("[?&]TranscodeReasons=([^&]*)").find(url)?.groupValues?.get(1).orEmpty().split(",", "%2C").filter {
        it.isNotEmpty() && (burned || !it.startsWith("Subtitle")) && (limits || it != "ContainerBitrateExceedsLimit" && it != "VideoBitrateNotSupported")
    }.toSet()
}

/** Whether the picture has to be encoded again. All reasons about it mean that but two, for which the server only repackages. */
fun MediaSource.convertsVideo(): Boolean = (reasons(limits = false) - setOf("VideoCodecTagNotSupported", "VideoRangeTypeNotSupported")).any { reason ->
    listOf("Video", "Subtitle", "RefFrames", "Anamorphic", "Interlaced").any(reason::startsWith)
}

/**
 * The file as it is where that can be; else the server's own stream. Nothing when it offers neither, or points elsewhere.
 * `original`: nobody asked for less, so an internet limit alone doesn't keep the file back, nor its picture.
 */
fun stream(source: MediaSource, item: String, base: String, token: String, original: Boolean = true): Stream? {
    val held = source.reasons(limits = true).isNotEmpty()
    if (source.id != null && (source.supportsDirectPlay || original && held && source.reasons(limits = false).isEmpty())) {
        return Stream("$base/Videos/$item/stream?static=true&mediaSourceId=${source.id}&ApiKey=$token", "DirectPlay")
    }
    var path = source.transcodingUrl?.let { served(it, base) } ?: return null
    if (original && held && !source.convertsVideo()) {
        // The server copies a picture only within the bitrate asked for, and encodes one again whose file doesn't say what it weighs.
        val asked = setOf("videobitrate", "maxstreamingbitrate", "allowvideostreamcopy")
        path = path.substringBefore('?') + "?" + path.substringAfter('?').split('&').filterNot { it.substringBefore('=').lowercase() in asked }.joinToString("&") + "&AllowVideoStreamCopy=true"
    }
    val keyed = if (Regex("[?&](ApiKey|api_key)=", RegexOption.IGNORE_CASE) in path) path else "$path${if ('?' in path) '&' else '?'}ApiKey=$token"
    return Stream(keyed, "Transcode")
}

/** A path on this server only: never "//host" or another scheme. */
fun served(path: String, base: String): String? = if (path.startsWith("/") && !path.startsWith("//")) base + path else null

/** Files carry a language's three letters, in either of its two spellings ("fra" and "fre"); Java only names it from its two. */
private val twoLetters: Map<String, String> = Locale.getISOLanguages().associateBy { Locale.forLanguageTag(it).isO3Language } + mapOf(
    "alb" to "sq", "arm" to "hy", "baq" to "eu", "bur" to "my", "chi" to "zh", "cze" to "cs", "dut" to "nl", "fre" to "fr", "geo" to "ka", "ger" to "de",
    "gre" to "el", "ice" to "is", "mac" to "mk", "mao" to "mi", "may" to "ms", "per" to "fa", "rum" to "ro", "slo" to "sk", "tib" to "bo", "wel" to "cy")

/** Original, and the limits under what the file weighs: one over it sends the same as Original. A limit on HDR means a conversion, to SDR [QualityRow]. */
fun qualities(bitrate: Int?, hdr: Boolean): List<Pair<Int?, String>> = listOf<Pair<Int?, String>>(null to "Original") +
    listOf(40, 20, 12, 8, 4, 2).filter { bitrate == null || it * 1_000_000 < bitrate }.map { it * 1_000_000 to "$it Mbps" + if (hdr) ", SDR" else "" }

/** "English 5.1", "English, Commentary", "French, Forced". */
fun label(track: MediaStream): String {
    val language = track.language?.lowercase()?.takeIf { it.isNotEmpty() && it != "und" }?.let { Locale.forLanguageTag(twoLetters[it] ?: it).getDisplayLanguage(Locale.ENGLISH) }
    val name = listOfNotNull(language?.takeIf { it.isNotEmpty() } ?: track.title ?: "Unknown", when (track.channels) {
        null, 0 -> null
        1 -> "Mono"
        2 -> "Stereo"
        6 -> "5.1"
        8 -> "7.1"
        else -> "${track.channels} channels"
    }).joinToString(" ")
    // "Français" says no more than French does.
    val own = track.language?.lowercase()?.let { Locale.forLanguageTag(twoLetters[it] ?: it) }?.let { it.getDisplayLanguage(it) }
    val more = track.title?.takeIf { it != name && !it.equals(language, ignoreCase = true) && !it.equals(own, ignoreCase = true) && it.length <= 24 }
    return listOfNotNull(name, more, "Forced".takeIf { track.isForced && more?.contains("forced", true) != true },
        "SDH".takeIf { track.isHearingImpaired && more?.contains("SDH", true) != true }).joinToString(", ")
}

/** Where the closing credits begin. Credits that end well before the episode does (a false find, or a scene after them) aren't the end of it. */
fun creditsAt(length: Long, segments: List<Segment>): Long? =
    segments.firstOrNull { it.type == "Outro" && it.endTicks / TICKS_PER_MS >= length - 30_000 }?.let { it.startTicks / TICKS_PER_MS }

/** When Up Next shows: with the credits, or 30 seconds before the end when nobody knows them. */
fun upNextAt(length: Long, segments: List<Segment>): Long = creditsAt(length, segments) ?: max(0, length - 30_000)

private val chapterNames = listOf(
    "Intro" to setOf("intro", "opening", "op", "opening credits", "opening theme", "theme song", "title sequence"),
    "Outro" to setOf("credits", "end credits", "closing credits", "ending", "ed", "ending theme", "outro"),
    "Recap" to setOf("recap", "previously", "previously on"),
)

/**
 * Intros and credits read from chapter names, for a server that has found none itself: only a name that says it outright, and
 * only at a length such a thing has. A first chapter called "Opening" is often the first scene [MediaSegment.named].
 */
fun named(chapters: List<Chapter>, length: Long): List<Segment> = chapters.mapIndexedNotNull { index, chapter ->
    val type = chapterNames.firstOrNull { chapter.name.orEmpty().trim().lowercase() in it.second }?.first ?: return@mapIndexedNotNull null
    val end = chapters.getOrNull(index + 1)?.startPositionTicks ?: (length * TICKS_PER_MS)
    val seconds = (end - chapter.startPositionTicks) / 10_000_000
    if (seconds in 10..(if (type == "Outro") 600 else 200)) Segment(type, chapter.startPositionTicks, end) else null
}

// Kept on this TV

/**
 * Home as each person last had it here [HomeCache]: shown as Kinofin opens, where it was empty until the slowest of its questions had an answer.
 * `here`: who is signed in. What is still on its way to the disk as somebody signs out goes with them.
 */
class LastHome(private val folder: File, private val here: (String) -> Boolean) {
    private val turn = Mutex()
    private fun file(person: String) = File(folder, person.filter(Char::isLetterOrDigit) + ".json")

    /** None from a file that was cut short, or that another Kinofin wrote. */
    suspend fun read(person: String): HomePage? = withContext(Dispatchers.IO) {
        runCatching { json.decodeFromString<HomePage>(file(person).readText()) }.getOrNull()
    }

    /** One after another: an older one never lands on a newer. */
    suspend fun keep(page: HomePage, person: String) = withContext(Dispatchers.IO) {
        turn.withLock {
            if (here(person)) runCatching {
                folder.mkdirs()
                val part = File(folder, "part")
                part.writeText(json.encodeToString(page))
                part.renameTo(file(person))
            }
        }
    }

    suspend fun forget(person: String) = withContext(Dispatchers.IO) { turn.withLock { file(person).delete() } }
}
