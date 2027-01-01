@file:androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)

package com.kinofin.tv

import android.content.Context
import android.media.MediaCodecInfo
import android.media.MediaCodecList
import android.net.Uri
import android.os.Build
import android.os.SystemClock
import android.util.TypedValue
import android.view.SurfaceView
import androidx.activity.compose.BackHandler
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEvent
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.compose.LifecycleStartEffect
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player as Media
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.Tracks
import androidx.media3.common.VideoSize
import androidx.media3.common.text.CueGroup
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.audio.AudioCapabilities
import androidx.media3.ui.CaptionStyleCompat
import androidx.media3.ui.SubtitleView
import kotlin.math.abs
import kotlin.math.roundToInt
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.withLock

/** How long Up Next counts before it plays the next episode, as on the other apps (Preferences.Default.countdown). */
private const val COUNTDOWN = 8_000L
/** Paused for longer, the title may have gone on elsewhere (PlaybackReporter.longPause). */
private const val LONG_PAUSE = 180_000L

/** What this TV's decoders and its sound output take, asked of the system. */
fun abilities(context: Context): Abilities {
    val decoders = MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos.filter { !it.isEncoder }
    fun software(codec: MediaCodecInfo) =
        if (Build.VERSION.SDK_INT >= 29) codec.isSoftwareOnly else codec.name.startsWith("OMX.google.") || codec.name.startsWith("c2.android.")
    /** The widest picture a decoder in the chip does. One in software stutters on anything large, so it doesn't count. */
    fun width(mime: String): Int? = decoders.filterNot(::software).mapNotNull { codec ->
        codec.supportedTypes.firstOrNull { it.equals(mime, ignoreCase = true) }?.let { codec.getCapabilitiesForType(it).videoCapabilities?.supportedWidths?.upper }
    }.maxOrNull()
    val widths = buildMap {
        put("h264", width("video/avc") ?: 1920)
        for ((codec, mime) in listOf("hevc" to "video/hevc", "av1" to "video/av01", "vp9" to "video/x-vnd.on2.vp9", "mpeg2video" to "video/mpeg2", "vc1" to "video/wvc1"))
            width(mime)?.let { put(codec, it) }
    }
    val sound = AudioCapabilities.getCapabilities(context, AudioAttributes.DEFAULT, null)
    fun decodes(mime: String) = decoders.any { codec -> codec.supportedTypes.any { it.equals(mime, ignoreCase = true) } }
    val audio = listOf("aac", "mp3", "flac", "opus", "vorbis", "pcm_s16le", "pcm_s24le") +
        // Dolby and DTS go to the TV or receiver as they are when it takes them.
        listOf(Triple("ac3", "audio/ac3", C.ENCODING_AC3), Triple("eac3", "audio/eac3", C.ENCODING_E_AC3), Triple("dts", "audio/vnd.dts", C.ENCODING_DTS),
            Triple("truehd", "audio/true-hd", C.ENCODING_DOLBY_TRUEHD)).filter { (_, mime, encoding) -> decodes(mime) || sound.supportsEncoding(encoding) }.map { it.first }
    return Abilities(widths, audio, dolbyVision = decoders.any { codec -> codec.supportedTypes.any { it.equals("video/dolby-vision", ignoreCase = true) } })
}

/** One sitting in front of the TV: a title, then maybe the next episode. Tells the server where it is as it goes. */
class Playing(context: Context, private val app: App, private val client: Jellyfin, private val onEnd: () -> Unit) : Media.Listener {
    val player: ExoPlayer = ExoPlayer.Builder(context, DefaultRenderersFactory(context).setEnableDecoderFallback(true))
        // It would load 138 MB of a heavy film ahead, more than some sticks let an app have: a third of what this one does.
        .setLoadControl(DefaultLoadControl.Builder().setTargetBufferBytes(minOf(Runtime.getRuntime().maxMemory() / 3, DefaultLoadControl.DEFAULT_MUXED_BUFFER_SIZE.toLong()).toInt()).build())
        .setAudioAttributes(AudioAttributes.Builder().setUsage(C.USAGE_MEDIA).setContentType(C.AUDIO_CONTENT_TYPE_MOVIE).build(), true).build()
    private val can = abilities(context)
    private val profile = profile(can)

    var item by mutableStateOf<Item?>(null)
        private set
    var next by mutableStateOf<Item?>(null)
        private set
    var source by mutableStateOf<MediaSource?>(null)
        private set
    var segments by mutableStateOf<List<Segment>>(emptyList())
        private set
    var position by mutableLongStateOf(0)
        private set
    var length by mutableLongStateOf(0)
        private set
    var paused by mutableStateOf(false)
        private set
    /** No picture yet, or none for a moment. */
    var waiting by mutableStateOf(true)
        private set
    var failed by mutableStateOf(false)
        private set
    var ratio by mutableFloatStateOf(16 / 9f)
        private set
    var cues by mutableStateOf(CueGroup.EMPTY_TIME_ZERO)
        private set
    /** The server's numbers for the tracks chosen; no subtitles is null. */
    var audio by mutableStateOf<Int?>(null)
        private set
    var subtitle by mutableStateOf<Int?>(null)
        private set
    /** The most to send in a second, chosen in the Quality menu; null is the original. */
    var limit by mutableStateOf<Int?>(null)
        private set
    /** This TV couldn't play the title as it is: from then on the server converts it. */
    private var converts = false
    /** The connection went, and the same was asked for once more; forgotten once it has played on for a while. */
    private var retried: Long? = null
    private var mending: Job? = null

    /** One answer of the server's: the file, or the stream it makes. */
    private class Session(val id: String, val item: String, val source: String?, val method: String) {
        var started = false
        /** The place told last, and the last one the server took, in its ticks. */
        var told = 0L
        var landed: Long? = null
    }
    private var session: Session? = null
    private val direct get() = session?.method == "DirectPlay"
    private var stoodSince = 0L
    private var newest = 0

    init { player.addListener(this) }

    suspend fun open(title: Item, fromStart: Boolean) {
        leave()
        waiting = true
        failed = false
        converts = false
        retried = null
        item = null
        next = null
        segments = emptyList()
        position = 0
        length = 0
        try {
            val aim = if (title.type == "Series") nextEpisode(client.episodes(title.id)) ?: return fail() else title
            // Where it was left, as the server has it now: another device may have gone on with it.
            val full = client.item(aim.id)
            item = full
            length = (full.runTimeTicks ?: 0) / TICKS_PER_MS
            ask(if (fromStart || !full.started) 0 else full.userData.playbackPositionTicks / TICKS_PER_MS)
            // Only wanted once it plays, and it plays without them.
            segments = runCatching { client.segments(full.id) }.getOrDefault(emptyList()).ifEmpty { named(full.chapters, length) }
            next = full.seriesId?.let { show -> runCatching { rightAfter(full, client.episodes(show, from = full.id)) ?: episodeAfter(full, client.episodes(show)) }.getOrNull() }
        } catch (e: Failure) {
            fail()
        }
    }

    /** Asks how the server will serve the title, and plays it from `at`. Its own choice of tracks unless they are named. */
    private suspend fun ask(at: Long, audio: Int? = null, subtitle: Int? = null) {
        val id = item?.id ?: return
        position = at
        var version = source?.id.takeIf { audio != null }
        var sound = audio
        suspend fun answer(most: Int?) = client.playbackInfo(id, PlaybackAsk(client.userId, if (most == null) profile else profile.copy(maxStreamingBitrate = most),
            at * TICKS_PER_MS, version, sound, subtitle, !converts, !converts))
        val most = limit ?: CONVERTED.takeIf { converts }
        var info = answer(most)
        if (sound == null) info.mediaSources.firstOrNull()?.let { first ->
            sound = soundToName(first, can.audio) ?: return@let
            version = first.id
            info = answer(most)
        }
        if (limit == null && !converts && info.mediaSources.firstOrNull()?.run { !supportsDirectPlay && convertsVideo() } == true) info = answer(CONVERTED)
        val served = info.mediaSources.firstOrNull() ?: return fail()
        val made = stream(served, id, client.base, client.token.orEmpty(), original = limit == null && !converts) ?: return fail()
        source = served
        session = Session(info.playSessionId, id, served.id, made.method)
        this.audio = sound ?: served.defaultAudioStreamIndex ?: served.mediaStreams.firstOrNull { it.type == "Audio" }?.index
        this.subtitle = (subtitle ?: served.defaultSubtitleStreamIndex)?.takeIf { it >= 0 }
        // The remote may have moved on while the server thought.
        player.setMediaItem(MediaItem.Builder().setUri(made.url).apply { if (!direct) setMimeType(MimeTypes.APPLICATION_M3U8) }
            .setSubtitleConfigurations(served.mediaStreams.filter(::beside).mapNotNull(::file)).build(), position)
        player.prepare()
        player.play()
    }

    /** Subtitles fetched beside the film: a file of their own next to it, or, from a stream the server makes, only the one chosen. */
    private fun beside(track: MediaStream): Boolean = track.type == "Subtitle" && track.deliveryUrl != null && track.isTextSubtitleStream &&
        if (direct) track.isExternal else track.index == subtitle

    private fun file(track: MediaStream): MediaItem.SubtitleConfiguration? {
        val url = track.deliveryUrl?.let { served(it, client.base) } ?: return null
        val type = when (url.substringBefore('?').substringAfterLast('.').lowercase()) {
            "vtt", "webvtt" -> MimeTypes.TEXT_VTT
            "ass", "ssa" -> MimeTypes.TEXT_SSA
            else -> MimeTypes.APPLICATION_SUBRIP
        }
        return MediaItem.SubtitleConfiguration.Builder(Uri.parse(url)).setMimeType(type).setLanguage(track.language).setId("beside ${track.index}").build()
    }

    /** `index` null turns subtitles off. */
    fun chooseSubtitle(index: Int?) {
        if (index == subtitle) return
        subtitle = index
        if (plays(index)) choose(player.currentTracks) else again()
    }

    fun chooseAudio(index: Int) {
        if (index == audio) return
        audio = index
        if (plays(index)) choose(player.currentTracks) else again()
    }

    fun chooseQuality(most: Int?) {
        if (most == limit) return
        limit = most
        again()
    }

    /** Whether what plays now goes on with this track. The file as it is was let through for the tracks it began with, and a stream the server makes has only those. */
    private fun plays(index: Int?): Boolean {
        val track = source?.mediaStreams?.firstOrNull { it.index == index }
        return direct && when (track?.type) {
            "Audio" -> track.codec in can.audio
            "Subtitle" -> profile.subtitleProfiles.any { it.format.equals(track.codec, ignoreCase = true) && it.method == if (track.isExternal) "External" else "Embed" }
            else -> true
        }
    }

    /** The same title from the same place, served another way. */
    private fun again() {
        stop()
        waiting = true
        mending?.cancel()
        mending = app.work.launch {
            try {
                ask(position, audio, subtitle ?: -1)
            } catch (e: Failure) {
                fail()
            }
        }
    }

    /** Has the player use the tracks chosen: the server and the player list a file's in the same order. */
    private fun choose(tracks: Tracks) {
        val streams = source?.mediaStreams ?: return
        val choice = player.trackSelectionParameters.buildUpon().setTrackTypeDisabled(C.TRACK_TYPE_TEXT, subtitle == null)
        fun use(type: Int, name: String, index: Int?) {
            val inside = streams.filter { it.type == name && !it.isExternal }
            val groups = tracks.groups.filter { it.type == type }
            val group = groups.firstOrNull { it.getTrackFormat(0).id.orEmpty().endsWith("beside $index") }
                ?: groups.filterNot { "beside " in it.getTrackFormat(0).id.orEmpty() }.getOrNull(inside.indexOfFirst { it.index == index })
            if (group != null) choice.setOverrideForType(TrackSelectionOverride(group.mediaTrackGroup, 0))
        }
        if (direct) use(C.TRACK_TYPE_AUDIO, "Audio", audio)
        if (subtitle != null) use(C.TRACK_TYPE_TEXT, "Subtitle", subtitle)
        val parameters = choice.build()
        if (parameters != player.trackSelectionParameters) player.trackSelectionParameters = parameters
    }

    fun pause(pause: Boolean = !paused) { if (pause) player.pause() else player.play() }

    fun seek(to: Long) {
        position = to
        player.seekTo(to)
        tell("Progress")
    }

    /** Four times a second while the film is on the screen. */
    fun tick() {
        val now = session?.takeIf { it.started } ?: return
        here()
        if (retried?.let { position > it + 30_000 } == true) retried = null
        if (abs(position - now.told) >= 10_000 && !paused) tell("Progress")
    }

    /** Where the film is: while it plays, as the player has it. */
    private fun here(): Long {
        if (session?.started == true) position = player.currentPosition
        return position
    }

    private fun report(session: Session, failed: Boolean? = null) =
        Report(session.item, session.source, session.id, here() * TICKS_PER_MS, paused, session.method, audio, subtitle ?: -1, failed = failed)

    private fun tell(event: String) {
        val now = session?.takeIf { it.started } ?: return
        now.told = position
        val (report, number) = report(now) to ++newest
        app.work.launch {
            client.reports.withLock {
                // Overtaken while it waited: only the newest place counts.
                if (event == "Progress" && number != newest) return@withLock
                if (runCatching { client.report(event, report) }.isSuccess) now.landed = report.positionTicks
            }
        }
    }

    /** The last word on what was on: the server keeps the place, and ends what it was converting. */
    private fun stop(then: suspend () -> Unit = {}) {
        val old = session
        // One that never began says nothing of the title, only that its conversion can end.
        val report = old?.takeIf { it.started || !direct }?.let { report(it, failed = true.takeIf { !old.started }) }
        val stood = if (paused) SystemClock.elapsedRealtime() - stoodSince else 0L
        session = null
        newest++
        player.stop()
        app.work.launch {
            if (old != null && report != null) client.reports.withLock { close(old, report, stood) }
            then()
        }
    }

    /** Says it until the server has heard it, but never over a place from another device that is newer. */
    private suspend fun close(session: Session, report: Report, stood: Long) {
        val since = System.currentTimeMillis() - stood
        repeat(100) {
            try {
                val late = report.failed == null && (it > 0 || stood > LONG_PAUSE)
                return client.report("Stopped", if (late && movedOn(session, report, since)) report.copy(failed = true) else report)
            } catch (e: Failure) {
                if (report.failed != null || e is Failure.SignedOut || e is Failure.Server && e.status < 500) return
                delay(10_000)
            }
        }
    }

    /** Whether the title has gone on somewhere else since it stood still here, by the iPhone's rule (PlaybackReporter.movedOn). */
    private suspend fun movedOn(session: Session, report: Report, since: Long): Boolean {
        val now = client.item(report.itemId).userData
        fun same(ticks: Long) = abs(ticks - report.positionTicks) < 1_000 * TICKS_PER_MS
        if (same(now.playbackPositionTicks)) return false
        // Past 90% the server keeps only that it was watched: its answer to this place, not news.
        if (now.played && report.positionTicks >= length * TICKS_PER_MS / 10 * 9 && System.currentTimeMillis() - since < LONG_PAUSE + 600_000) return false
        // The server took this place and has another now, whatever its clock says. One it never took goes by when the title last began.
        return session.landed?.let(::same) == true || now.lastPlayedDate.orEmpty() > utc(since)
    }

    /** Done with the title: the pages ask where it is now. */
    private fun leave() {
        mending?.cancel()
        val id = item?.id ?: return
        // Jellyfin calls a title watched from 90%. Left in credits that begin earlier it is watched too, but not marked
        // again when the server did: its Trakt plugin counts each mark [PlaybackReporter].
        val over = creditsAt(length, segments)?.let { here() >= it } == true
        stop {
            if (over) runCatching { if (!client.item(id).userData.played) client.markWatched(id, true) }
            app.changed()
        }
    }

    fun release() {
        leave()
        player.release()
    }

    private fun fail() {
        waiting = false
        failed = true
    }

    override fun onPlaybackStateChanged(state: Int) {
        waiting = state == Media.STATE_BUFFERING || state == Media.STATE_IDLE && !failed
        if (state == Media.STATE_READY) {
            if (player.duration > 0) length = player.duration
            session?.takeIf { !it.started }?.let {
                it.started = true
                tell("")
            }
        }
        if (state == Media.STATE_ENDED) {
            position = length
            onEnd()
        }
    }

    override fun onPlayWhenReadyChanged(play: Boolean, reason: Int) {
        paused = !play
        stoodSince = SystemClock.elapsedRealtime()
        tell("Progress")
    }

    override fun onTracksChanged(tracks: Tracks) = choose(tracks)
    override fun onVideoSizeChanged(size: VideoSize) { if (size.height > 0) ratio = size.width * size.pixelWidthHeightRatio / size.height }
    override fun onCues(group: CueGroup) { cues = group }

    override fun onPlayerError(error: PlaybackException) {
        waiting = true
        mending?.cancel()
        mending = app.work.launch {
            // The Wi-Fi gone, or the server starting again, is no fault of the film's: it goes on once the server answers.
            val connection = error.errorCode in 2000..2999
            while (connection && runCatching { client.publicInfo() }.isFailure) delay(3_000)
            if (connection && retried == null) retried = position
            // What this TV can't play after all, the server converts, once.
            else if (!converts) converts = true else return@launch fail()
            again()
        }
    }
}

@Composable
fun Player(app: App, client: Jellyfin, title: Item, fromStart: Boolean) {
    val context = LocalContext.current
    var ended by remember { mutableIntStateOf(0) }
    val playing = remember { Playing(context.applicationContext, app, client) { ended++ } }
    var declined by remember { mutableStateOf(false) }
    var visible by remember { mutableStateOf(false) }
    var touched by remember { mutableIntStateOf(0) }
    // Where the remote is moving to; the film goes there once it stops.
    var aim by remember { mutableStateOf<Long?>(null) }
    val (timeline, prompt) = remember { FocusRequester() to FocusRequester() }
    var asked by remember { mutableStateOf(title to fromStart) }

    fun playNext() {
        val next = playing.next ?: return app.back()
        declined = false
        // Meant for this one, not for the next.
        aim = null
        asked = next to false
    }
    DisposableEffect(Unit) { onDispose(playing::release) }
    // The Home button: the film stops where it is, and its page is there on the way back.
    LifecycleStartEffect(Unit) { onStopOrDispose { app.places.removeAll { it is Place.Player } } }
    LaunchedEffect(asked) { playing.open(asked.first, asked.second) }
    LaunchedEffect(Unit) { while (true) { playing.tick(); delay(250) } }
    // Unless the next one is on its way already.
    LaunchedEffect(ended) { if (ended > 0 && playing.item != null) if (declined) app.back() else playNext() }
    LaunchedEffect(aim) {
        val to = aim ?: return@LaunchedEffect
        delay(450)
        playing.seek(to)
        aim = null
    }

    val at = aim ?: playing.position
    val credits = creditsAt(playing.length, playing.segments) != null
    val upNext = playing.next?.takeIf { !declined && playing.length > 0 && at >= upNextAt(playing.length, playing.segments) }
    val skip = playing.segments.firstOrNull { it.type in listOf("Intro", "Recap") && at * TICKS_PER_MS in it.startTicks..(it.endTicks - 10_000_000) }

    LaunchedEffect(visible, touched, playing.paused, app.menu, aim) {
        if (!visible || playing.paused || app.menu != null || aim != null) return@LaunchedEffect
        delay(4_000)
        visible = false
    }
    // Never over the controls.
    val asks = !visible && (upNext != null || skip != null)
    // The credits count down from when the card comes up, so that nothing goes on unannounced. Without them the episode plays out.
    var cardAt by remember { mutableStateOf<Long?>(null) }
    LaunchedEffect(asks && upNext != null) { cardAt = playing.position.takeIf { asks && upNext != null } }
    val playsAt = if (credits) cardAt?.plus(COUNTDOWN) ?: Long.MAX_VALUE else playing.length
    LaunchedEffect(credits && playing.position >= playsAt) { if (credits && playing.position >= playsAt) playNext() }
    // The remote is on what is asked, else on the timeline, seen or not.
    LaunchedEffect(asks, visible, playing.item != null) { if (playing.item != null && !playing.failed) (if (asks) prompt else timeline).requestFocus() }

    fun move(event: KeyEvent, way: Int) {
        visible = true
        touched++
        // Held, it goes further with every step.
        val step = when (event.nativeKeyEvent.repeatCount) { in 0..5 -> 10_000L; in 6..20 -> 30_000L; else -> 60_000L }
        aim = ((aim ?: playing.position) + way * step).coerceIn(0, (playing.length - 1_000).coerceAtLeast(0))
    }
    var onTimeline by remember { mutableStateOf(true) }
    fun key(event: KeyEvent): Boolean {
        val down = event.type == KeyEventType.KeyDown
        val once = down && event.nativeKeyEvent.repeatCount == 0
        if (down) touched++
        when (event.key) {
            Key.MediaPlayPause -> if (once) { playing.pause(); visible = true }
            Key.MediaPlay -> if (once) playing.pause(false)
            Key.MediaPause, Key.MediaStop -> if (once) { playing.pause(true); visible = true }
            Key.MediaRewind, Key.MediaSkipBackward -> if (down) move(event, -1)
            Key.MediaFastForward, Key.MediaSkipForward -> if (down) move(event, 1)
            Key.MediaNext -> if (once && playing.next != null) playNext()
            // Between two buttons they go from one to the other; anywhere else they move the film.
            Key.DirectionLeft, Key.DirectionRight -> if (if (visible) !onTimeline else upNext != null) return false else if (down) move(event, if (event.key == Key.DirectionLeft) -1 else 1)
            Key.DirectionUp, Key.DirectionDown, Key.Menu -> if (visible || asks) return false else if (once) visible = true
            Key.DirectionCenter, Key.Enter, Key.NumPadEnter -> if (visible || asks) return false else if (once) { playing.pause(); visible = true }
            else -> return false
        }
        return true
    }
    BackHandler(visible || upNext != null) { if (visible) visible = false else declined = true }

    if (playing.failed) return Notice("Can’t Play This", "Neither this TV nor the server could play it. Check that the server is on, then try again.", "Go Back") { app.back() }
    Box(Modifier.fillMaxSize().background(Color.Black).onPreviewKeyEvent(::key)) {
        AndroidView({ SurfaceView(it).also(playing.player::setVideoSurfaceView) }, Modifier.align(Alignment.Center).aspectRatio(playing.ratio, matchHeightConstraintsFirst = playing.ratio < 16 / 9f)) { it.keepScreenOn = !playing.paused }
        AndroidView({ SubtitleView(it).apply {
            // White on half black, as the other apps have it before anyone changes a setting.
            setStyle(CaptionStyleCompat(android.graphics.Color.WHITE, 0x80000000.toInt(), 0, CaptionStyleCompat.EDGE_TYPE_NONE, 0, resources.getFont26(R.font.inter_regular)))
            setFixedTextSize(TypedValue.COMPLEX_UNIT_SP, Type.Title3.size / 2f)
            setBottomPaddingFraction(0.08f)
        } }, Modifier.fillMaxSize()) {
            it.setCues(playing.cues.cues)
            // Above the timeline while it shows.
            it.setBottomPaddingFraction(if (visible) 0.29f else 0.08f)
        }
        // The last picture of the one before.
        if (playing.item == null) Box(Modifier.fillMaxSize().background(Color.Black))
        if (asks && upNext != null) Box(Modifier.fillMaxSize().background(Color.Black.copy(alpha = 0.4f)))
        if (playing.waiting) LateSpinner(Modifier.align(Alignment.Center))
        Controls(app, playing, at, aim != null, visible, timeline) { onTimeline = it }
        if (asks && upNext != null) UpNextCard(client, upNext, minOf(playsAt, playing.length) - at, Modifier.align(Alignment.BottomEnd), prompt, ::playNext) { declined = true }
        else if (asks && skip != null) Button("Skip ${skip.type}", Modifier.align(Alignment.BottomEnd).padding(end = Edge.SIDE.px, bottom = 60.px).focusRequester(prompt), main = true) { playing.seek(skip.endTicks / TICKS_PER_MS) }
    }
}

/** Only for a wait someone would notice. */
@Composable
private fun LateSpinner(modifier: Modifier) {
    var late by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) { delay(400); late = true }
    if (late) Spinner(modifier)
}

/** A font as the subtitles' view takes it; the system's own before Android 8. */
private fun android.content.res.Resources.getFont26(id: Int): android.graphics.Typeface? = if (Build.VERSION.SDK_INT >= 26) getFont(id) else null

@Composable
private fun Controls(app: App, playing: Playing, at: Long, moving: Boolean, visible: Boolean, timeline: FocusRequester, onTimeline: (Boolean) -> Unit) {
    val shown by animateFloatAsState(if (visible) 1f else 0f, settle(), label = "controls")
    val item = playing.item ?: return
    val (tracks, more) = rememberSpot() to rememberSpot()
    Box(Modifier.fillMaxSize().graphicsLayer { alpha = shown }.drawBehind {
        // Dark only where words stand.
        drawRect(Brush.verticalGradient(0.5f to Color.Transparent, 1f to Color.Black.copy(alpha = 0.8f)))
    }) {
        Column(Modifier.align(Alignment.BottomCenter).fillMaxWidth().padding(horizontal = Edge.SIDE.px).padding(bottom = 60.px)) {
            Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(24.px), Alignment.Bottom) {
                Column(Modifier.weight(1f)) {
                    if (item.type == "Episode") Words(item.seriesName.orEmpty(), Type.Body, color = Ink.onArt)
                    Words(listOf(item.number.takeIf { item.type == "Episode" }.orEmpty(), item.name).filter { it.isNotEmpty() }.joinToString(", "), Type.Title2, weight = FontWeight.Bold, color = Color.White)
                }
                val streams = playing.source?.mediaStreams.orEmpty()
                if (streams.count { it.type == "Audio" } > 1 || streams.any { it.type == "Subtitle" }) {
                    RoundButton(R.drawable.subtitles, "Subtitles and Audio", Modifier.marks(tracks)) { app.menu = tracksMenu(playing, streams, tracks) }
                }
                val qualities = qualities(playing.source?.bitrate, hdr = playing.source?.mediaStreams.orEmpty().any { it.videoRange == "HDR" })
                if (qualities.size > 1) RoundButton(R.drawable.more, "More", Modifier.marks(more)) { app.menu = qualityMenu(playing, qualities, more) }
            }
            Timeline(playing, at, moving, Modifier.padding(top = 24.px), timeline, onTimeline)
        }
    }
}

private fun qualityMenu(playing: Playing, qualities: List<Pair<Int?, String>>, spot: Spot) =
    Menu(listOf(MenuGroup(qualities.map { (most, name) -> MenuRow(name, checked = most == playing.limit) { playing.chooseQuality(most) } }, "Quality")),
        spot.bounds.right.toInt(), spot.bounds.top.toInt() - 16, width = 360, fromRight = true, upward = true)

private fun tracksMenu(playing: Playing, streams: List<MediaStream>, spot: Spot): Menu {
    val (subtitles, sounds) = streams.filter { it.type == "Subtitle" } to streams.filter { it.type == "Audio" }
    return Menu(listOfNotNull(
        MenuGroup(listOf(MenuRow("Off", checked = playing.subtitle == null) { playing.chooseSubtitle(null) }) +
            subtitles.map { MenuRow(label(it), checked = it.index == playing.subtitle) { playing.chooseSubtitle(it.index) } }, "Subtitles").takeIf { subtitles.isNotEmpty() },
        MenuGroup(sounds.map { MenuRow(label(it), checked = it.index == playing.audio) { playing.chooseAudio(it.index) } }, "Audio").takeIf { sounds.size > 1 },
    ), spot.bounds.right.toInt(), spot.bounds.top.toInt() - 16, width = 480, fromRight = true, upward = true)
}

/** The time gone under the playhead, the time left at the end. Left and right move ten seconds, and more when held. */
@Composable
private fun Timeline(playing: Playing, at: Long, moving: Boolean, modifier: Modifier, requester: FocusRequester, onFocus: (Boolean) -> Unit) {
    var focused by remember { mutableStateOf(false) }
    val lift = lifted(focused)
    val part = if (playing.length > 0) (at.toFloat() / playing.length).coerceIn(0f, 1f) else 0f
    Column(modifier.focusRequester(requester).press({ focused = it; onFocus(it) }) { playing.pause() }
        .semantics { contentDescription = "${clock(at)} of ${clock(playing.length)}" + if (playing.paused) ", paused" else "" }) {
        Box(Modifier.fillMaxWidth().height(32.px).drawWithContent {
            drawContent()
            if (lift.value > 0) drawCircle(Ink.focus, 16.px.toPx() * lift.value, Offset(size.width * part, center.y))
        }, Alignment.Center) { ProgressBar(part, Modifier.fillMaxWidth(), height = if (moving) 18 else 14) }
        Box(Modifier.fillMaxWidth().height(34.px)) {
            Layout({
                Words(clock(at), Type.Caption, weight = FontWeight.SemiBold, color = Color.White, even = true)
                Icon(R.drawable.back_10, 34, if (focused) Color.White else Color.Transparent)
                Icon(R.drawable.forward_10, 34, if (focused) Color.White else Color.Transparent)
                Icon(R.drawable.pause, 34, if (playing.paused) Color.White else Color.Transparent)
            }, Modifier.fillMaxSize()) { parts, constraints ->
                val (time, back, forward, paused) = parts.map { it.measure(constraints.copy(minWidth = 0, minHeight = 0)) }
                val (width, height, gap) = Triple(constraints.maxWidth, constraints.maxHeight, 10.px.roundToPx())
                // The time stays under the playhead, but never off the line's ends; its signs may stand in the margin there.
                val x = (width * part - time.width / 2f).roundToInt().coerceIn(0, width - time.width)
                layout(width, height) {
                    var end = x
                    for (piece in listOf(time, forward, paused)) {
                        piece.place(end, (height - piece.height) / 2)
                        end += piece.width + gap
                    }
                    back.place(x - gap - back.width, (height - back.height) / 2)
                }
            }
            // Gone when the playhead's own time reaches it.
            if (part < 0.88f) Words("\u2212" + clock(playing.length - at), Type.Caption, Modifier.align(Alignment.CenterEnd), weight = FontWeight.SemiBold, color = Color.White, even = true)
        }
    }
}

/** The next episode, at the side so that the credits stay free. Doing nothing plays it when the count ends. */
@Composable
private fun UpNextCard(client: Jellyfin, next: Item, left: Long, modifier: Modifier, play: FocusRequester, onPlay: () -> Unit, onCancel: () -> Unit) {
    Column(modifier.padding(end = Edge.SIDE.px, bottom = 60.px).width(472.px).background(Ink.control, RoundedCornerShape(36.px)).padding(28.px)) {
        Words(if (left <= COUNTDOWN) "Up Next in ${(left + 999) / 1000}" else "Up Next", Type.Body, weight = FontWeight.SemiBold, color = Color.White, even = true)
        // The show's picture: the episode's own could spoil it.
        Picture(client.backdrop(next, 416, 234), Modifier.padding(top = 18.px).size(416.px, 234.px).clip(RoundedCornerShape(16.px)).background(Ink.main))
        Words(next.indexNumber?.let { "$it. ${next.name}" } ?: next.name, Type.Body, Modifier.padding(top = 16.px), weight = FontWeight.SemiBold, color = Color.White)
        Words(next.runTimeTicks?.let(::length).orEmpty(), Type.Caption, Modifier.padding(top = 4.px), color = Ink.onArt)
        Row(Modifier.padding(top = 24.px).keepsFocus(sideways), Arrangement.spacedBy(20.px)) {
            Button("Play", Modifier.focusRequester(play), icon = R.drawable.play, main = true, onPress = onPlay)
            Button("Cancel", main = true, onPress = onCancel)
        }
    }
}
