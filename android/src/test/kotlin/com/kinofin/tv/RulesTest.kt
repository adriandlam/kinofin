package com.kinofin.tv

import java.net.InetAddress
import java.net.ServerSocket
import kotlin.concurrent.thread
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class RulesTest {
    private fun episode(season: Int, number: Int, played: Boolean = false, at: Long = 0, date: String? = null) = Item(
        id = "s${season}e$number", name = "Episode $number", type = "Episode", seriesId = "show", runTimeTicks = 30_000_000_000,
        parentIndexNumber = season, indexNumber = number, userData = UserData(at, played, lastPlayedDate = date))

    @Test fun lengthsReadAsInTheOtherApps() {
        assertEquals("47 min", length(47 * 600_000_000L))
        assertEquals("2 hr", length(120 * 600_000_000L))
        assertEquals("2 hr 53 min", length(173 * 600_000_000L))
        assertEquals("1 min", length(1))
        assertEquals("4:27", clock(267_000))
        assertEquals("1:04:27", clock(3_867_000))
    }

    @Test fun factsHaveCommasAndNoDots() {
        val film = Item("1", type = "Movie", productionYear = 2022, genres = listOf("Science Fiction", "Drama"), runTimeTicks = 4 * 600_000_000L)
        assertEquals("Science Fiction, 2022, 4 min", facts(film))
        // As Jellyfin lists a show among the newest: ChildCount is its new episodes, not its seasons.
        val show = json.decodeFromString<Item>("""{"Id":"2","Type":"Series","ProductionYear":2013,"Genres":["Animation"],"ChildCount":8}""")
        assertEquals("Animation, 2013", facts(show))
        assertEquals("Animation, 2013, 2 Seasons", facts(show, seasons = 2))
        assertEquals("Animation, 2013, 1 Season", facts(show, seasons = 1))
    }

    @Test fun aShowIsInContinueWatchingOnce() {
        val film = Item("film", type = "Movie")
        val row = continueWatching(listOf(episode(1, 2, at = 1), film), listOf(episode(1, 3), Item("other", seriesId = "b")))
        assertEquals(listOf("s1e2", "film", "other"), row.map { it.id })
    }

    @Test fun playGoesOnWhereYouAre() {
        val fresh = listOf(episode(0, 1), episode(1, 1), episode(1, 2))
        assertEquals("s1e1", nextEpisode(fresh)?.id)
        // The first unwatched after the last watched, not the one missed before it.
        val gap = listOf(episode(1, 1), episode(1, 2, played = true, date = "2026-01-02"), episode(1, 3), episode(2, 1))
        assertEquals("s1e3", nextEpisode(gap)?.id)
        val begun = listOf(episode(1, 1, played = true, date = "2026-01-01"), episode(1, 2, at = 5, date = "2026-01-02"), episode(1, 3))
        assertEquals("s1e2", nextEpisode(begun)?.id)
        // Left half-watched before the last one finished: it doesn't hold Play back.
        val left = listOf(episode(1, 1, at = 5, date = "2026-01-01"), episode(1, 2, played = true, date = "2026-01-02"), episode(1, 3))
        assertEquals("s1e3", nextEpisode(left)?.id)
        val all = listOf(episode(1, 1, played = true), episode(1, 2, played = true))
        assertEquals("s1e1", nextEpisode(all)?.id)
    }

    @Test fun aSeasonLeadsToTheNextAndASpecialOnlyToASpecial() {
        val all = listOf(episode(0, 1), episode(0, 2), episode(1, 1), episode(1, 2), episode(2, 1))
        assertEquals("s2e1", episodeAfter(episode(1, 2), all)?.id)
        assertEquals("s0e2", episodeAfter(episode(0, 1), all)?.id)
        assertNull(episodeAfter(episode(2, 1), all))
        assertNull(episodeAfter(episode(0, 2), all))
    }

    @Test fun theNextOneNeedsNoWholeListUnlessInDoubt() {
        // As Jellyfin lists them from that episode on, a special between two seasons.
        assertEquals("s1e3", rightAfter(episode(1, 2), listOf(episode(1, 2), episode(1, 3), episode(1, 4)))?.id)
        assertEquals("s2e1", rightAfter(episode(1, 9), listOf(episode(1, 9), episode(0, 4), episode(2, 1)))?.id)
        assertEquals("s0e5", rightAfter(episode(0, 4), listOf(episode(0, 4), episode(1, 1), episode(0, 5)))?.id)
        // A number is left out, the last one, no numbers, two files of one episode: the whole list is asked, as ever.
        assertNull(rightAfter(episode(1, 2), listOf(episode(1, 2), episode(1, 4))))
        assertNull(rightAfter(episode(1, 2), listOf(episode(1, 2), episode(0, 1))))
        assertNull(rightAfter(episode(0, 2), listOf(episode(0, 2), episode(1, 1))))
        val bare = episode(1, 2).copy(indexNumber = null)
        assertNull(rightAfter(bare, listOf(bare, episode(1, 3))))
        assertNull(rightAfter(episode(1, 2), listOf(episode(1, 2), episode(1, 2).copy(id = "again"), episode(1, 3))))
        // A server that sends all it has, or doesn't know the episode any more.
        assertEquals("s1e3", rightAfter(episode(1, 2), listOf(episode(0, 1), episode(1, 1), episode(1, 2), episode(1, 3)))?.id)
        assertNull(rightAfter(episode(1, 2), emptyList()))
    }

    @Test fun laterEpisodesStayHidden() {
        val next = episode(1, 2)
        assertTrue(hidden(episode(1, 3), next))
        assertFalse(hidden(next, next))
        assertFalse(hidden(episode(1, 1), next))
        assertFalse(hidden(episode(1, 3, played = true), next))
        assertFalse(hidden(episode(1, 3, at = 9), next))
    }

    @Test fun onlyWhatWasLeftOutOfAnAddressIsGuessed() {
        assertEquals(listOf("https://films.example.com"), addresses(" films.example.com/ "))
        assertEquals(listOf("https://films.example.com/jellyfin"), addresses("films.example.com/jellyfin"))
        assertEquals(listOf("http://films.example.com:8096"), addresses("http://films.example.com:8096"))
        assertEquals(listOf("https://192.168.1.4", "http://192.168.1.4:8096", "http://192.168.1.4"), addresses("192.168.1.4"))
        assertEquals(listOf("https://nas.local:8920", "http://nas.local:8920"), addresses("nas.local:8920"))
        assertEquals(emptyList<String>(), addresses("ftp://films.example.com"))
        assertEquals(emptyList<String>(), addresses("not an address"))
        // A public address never falls back to plain http, which would send the password in the open.
        assertEquals(listOf("https://8.8.8.8"), addresses("8.8.8.8"))
    }

    @Test fun aFilePlaysAsItIsOnlyWhereTheServerAllowsIt() {
        val direct = MediaSource(id = "a", supportsDirectPlay = true)
        assertEquals(Stream("https://s/Videos/i/stream?static=true&mediaSourceId=a&ApiKey=k", "DirectPlay"), stream(direct, "i", "https://s", "k"))
        val converted = MediaSource(id = "a", transcodingUrl = "/videos/i/master.m3u8?ApiKey=k")
        assertEquals(Stream("https://s/videos/i/master.m3u8?ApiKey=k", "Transcode"), stream(converted, "i", "https://s", "k"))
        assertEquals("https://s/v.m3u8?ApiKey=k", stream(MediaSource(transcodingUrl = "/v.m3u8"), "i", "https://s", "k")?.url)
        assertNull(stream(MediaSource(transcodingUrl = "//elsewhere/v.m3u8"), "i", "https://s", "k"))
        assertNull(stream(MediaSource(transcodingUrl = "https://elsewhere/v.m3u8"), "i", "https://s", "k"))
        assertNull(stream(MediaSource(), "i", "https://s", "k"))
    }

    @Test fun theProfileListsOnlyWhatTheTVPlays() {
        val stick = profile(Abilities(mapOf("h264" to 1920, "hevc" to 3840), listOf("aac", "ac3"), dolbyVision = false))
        assertEquals("h264,hevc", stick.directPlayProfiles.single().videoCodec)
        assertEquals("ac3,aac", stick.transcodingProfiles.single().audioCodec)
        val hevc = stick.codecProfiles.single { it.codec == "hevc" }.conditions
        assertFalse("DOVI" in hevc.single { it.property == "VideoRangeType" }.value.split("|"))
        assertEquals("3840", hevc.single { it.property == "Width" }.value)
        val sent = json.encodeToString(stick)
        assertTrue(sent, """"DirectPlayProfiles":[{"Container":"mkv""" in sent && """"MaxStreamingBitrate":120000000""" in sent)
    }

    @Test fun jellyfinsAnswerIsRead() {
        val text = """{"Items":[{"Id":"a","Name":"Silo","Type":"Series","Genres":null,"ImageTags":{"Primary":"p"},"UserData":{"Played":true,"PlaybackPositionTicks":7},"New":1}],"TotalRecordCount":3}"""
        val page = json.decodeFromString<Page>(text)
        assertEquals(3, page.totalRecordCount)
        assertEquals(Item("a", "Silo", "Series", imageTags = mapOf("Primary" to "p"), userData = UserData(7, true)), page.items.single())
    }

    /** A server set to group films into collections would send each collection in their place. */
    @Test fun filmsAreAskedForAndNotTheirCollections() = runBlocking {
        val asked = mutableListOf<String>()
        ServerSocket(0, 0, InetAddress.getLoopbackAddress()).use { server ->
            val answers = thread {
                repeat(4) {
                    server.accept().use { call ->
                        val lines = call.getInputStream().bufferedReader()
                        asked += lines.readLine()
                        while (lines.readLine().isNotEmpty()) Unit
                        call.getOutputStream().write("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}".toByteArray())
                    }
                }
            }
            val client = Jellyfin("http://127.0.0.1:${server.localPort}", Device("d", "TV", 1f), userId = "alex")
            client.items("Movie", Sort.Added, Filter.All, 0)
            client.items("Movie", Sort.Added, Filter.All, 90)
            client.items(listOf("a"))
            client.search("silo")
            answers.join()
        }
        for (one in asked) assertTrue(one, one.startsWith("GET /Items?") && "&recursive=true&collapseBoxSetItems=false&" in one)
        assertEquals("the second page needs no total", listOf(false, true, false, false), asked.map { "&enableTotalRecordCount=false" in it })
    }

    @Test fun backAfterAMinuteThePagesAskAgain() {
        assertFalse(stale(1_000, now = 60_999))
        assertTrue(stale(1_000, now = 61_000))
        assertFalse("still asking for the first time", stale(null, now = 900_000))
    }

    @Test fun picturesAreAskedForAtTheSizeOfTheirPlace() {
        fun asked(pixels: Float, tile: Jellyfin.(Item) -> Tile) = Jellyfin("http://h", Device("d", "TV", pixels))
            .tile(Item("i", type = "Episode", imageTags = mapOf("Primary" to "p"))).picture?.removePrefix("http://h/Items/i/Images/Primary?tag=p&")
        fun poster(pixels: Float) = asked(pixels) { posterTile(it) }
        assertEquals("maxWidth=397&fillWidth=279&fillHeight=419&quality=90", poster(1f))
        assertEquals("menus in 4K", "maxWidth=794&fillWidth=558&fillHeight=837&quality=90", poster(2f))
        assertEquals("menus in 720p keep 1080p's largest width", "maxWidth=397&fillWidth=186&fillHeight=279&quality=90", poster(213 / 320f))
        for (still in listOf(asked(1f) { stillTile(it) }, asked(1f) { episodeTile(it, hidden = false) })) assertEquals("maxWidth=627&fillWidth=441&fillHeight=248&quality=90", still)
        assertEquals("only colours, on any screen", "maxWidth=16&quality=90", asked(2f) { episodeTile(it, hidden = true) })
    }

    @Test fun tracksAreNamedByLanguageAndChannels() {
        assertEquals("English 5.1", label(MediaStream(language = "eng", channels = 6)))
        assertEquals("English Stereo, Commentary", label(MediaStream(language = "eng", channels = 2, title = "Commentary")))
        assertEquals("French, Forced", label(MediaStream(language = "fra", isForced = true)))
        assertEquals("German", label(MediaStream(language = "ger")))
        assertEquals("French", label(MediaStream(language = "fre", title = "Français")))
        assertEquals("Unknown", label(MediaStream(language = "und")))
    }

    @Test fun onlyTheInternetLimitLetsTheFileThrough() {
        fun source(why: String) = MediaSource("s", transcodingUrl = "/videos/i/master.m3u8?ApiKey=t&TranscodeReasons=$why")
        fun method(why: String, original: Boolean = true) = stream(source(why), "i", "http://h", "t", original)?.method
        assertEquals("DirectPlay", method("ContainerBitrateExceedsLimit"))
        assertEquals("a lighter stream was asked for", "Transcode", method("ContainerBitrateExceedsLimit", original = false))
        assertEquals("Transcode", method("ContainerBitrateExceedsLimit,AudioCodecNotSupported"))
        assertEquals("Transcode", method(""))
    }

    @Test fun onlyTheSoundIsConvertedWhenOnlyTheSoundMustBe() {
        val url = "/videos/i/master.m3u8?ApiKey=t&VideoBitrate=119360000&AudioBitrate=640000&TranscodeReasons="
        assertEquals("http://h/videos/i/master.m3u8?ApiKey=t&AudioBitrate=640000&TranscodeReasons=AudioCodecNotSupported&AllowVideoStreamCopy=true",
            stream(MediaSource("s", transcodingUrl = url + "AudioCodecNotSupported"), "i", "http://h", "t")?.url)
        assertEquals("http://h${url}VideoCodecNotSupported", stream(MediaSource("s", transcodingUrl = url + "VideoCodecNotSupported"), "i", "http://h", "t")?.url)
        assertEquals("a lighter stream was asked for", "http://h${url}AudioCodecNotSupported",
            stream(MediaSource("s", transcodingUrl = url + "AudioCodecNotSupported"), "i", "http://h", "t", original = false)?.url)
    }

    @Test fun aSoundThisTVCantPlayIsNamed() {
        fun sound(index: Int, codec: String, channels: Int = 6, language: String? = "eng", title: String? = null) =
            MediaStream(index, "Audio", codec, language, title, channels = channels)
        fun named(vararg sounds: MediaStream, default: Int? = 1) =
            soundToName(MediaSource("s", mediaStreams = listOf(MediaStream(0, "Video", "hevc")) + sounds, defaultAudioStreamIndex = default), listOf("aac", "ac3"))
        assertNull("the one picked plays", named(sound(1, "ac3"), sound(2, "aac", 8)))
        assertNull(named())
        val disc = sound(1, "truehd", 8)
        assertEquals("the disc's other one", 2, named(disc, sound(2, "ac3"), sound(3, "aac", 2)))
        assertEquals("without a default mark the first is played", 1, named(disc, default = null))
        assertEquals("none as good: the server converts the one picked", 1,
            named(disc, sound(2, "ac3", 2), sound(3, "ac3", language = "fra"), sound(4, "ac3", title = "Director’s Commentary")))
        for (unknown in listOf(null, "und")) assertEquals("two that don’t say their language may be in two", 1,
            named(sound(1, "truehd", 8, unknown), sound(2, "ac3", language = unknown)))
    }

    @Test fun aNewPictureIsToldFromANewSound() {
        fun converts(why: String, more: String = "") = MediaSource("s", transcodingUrl = "/videos/i/master.m3u8?a=b&TranscodeReasons=$why$more").convertsVideo()
        assertTrue(converts("VideoCodecNotSupported") && converts("AudioCodecNotSupported,VideoBitDepthNotSupported"))
        assertTrue(!converts("ContainerBitrateExceedsLimit") && !converts("AudioCodecNotSupported") && !converts("ContainerNotSupported,AudioCodecNotSupported") && !converts("VideoRangeTypeNotSupported"))
        assertTrue(converts("SubtitleCodecNotSupported", "&SubtitleMethod=Encode") && !converts("SubtitleCodecNotSupported", "&SubtitleMethod=External"))
    }

    @Test fun onlyLighterQualitiesAreOffered() {
        assertEquals(listOf("Original", "12 Mbps", "8 Mbps", "4 Mbps", "2 Mbps"), qualities(15_000_000, false).map { it.second })
        assertEquals("40 Mbps, SDR", qualities(60_000_000, true)[1].second)
        assertEquals(listOf("Original"), qualities(1_500_000, false).map { it.second })
    }

    @Test fun upNextComesWithTheCredits() {
        fun credits(end: Long) = listOf(Segment("Intro", 0, 5), Segment("Outro", 1_000_000 * TICKS_PER_MS, end * TICKS_PER_MS))
        assertEquals(1_000_000, upNextAt(1_200_000, credits(1_190_000)))
        assertEquals("a scene comes after them", 1_170_000, upNextAt(1_200_000, credits(1_100_000)))
        assertEquals(1_170_000, upNextAt(1_200_000, emptyList()))
    }

    @Test fun introsAreReadFromChapterNames() {
        fun chapter(name: String, seconds: Long) = Chapter(name, seconds * 10_000_000)
        val chapters = listOf(chapter("Scene 1", 0), chapter(" Intro", 12), chapter("Scene 2", 32), chapter("Credits", 95))
        assertEquals(listOf("Intro" to 12L, "Outro" to 95L), named(chapters, 120_000).map { it.type to it.startTicks / 10_000_000 })
        assertEquals("the last one runs to the end", 120L, named(chapters, 120_000).last().endTicks / 10_000_000)
        assertEquals("five minutes are a first scene", emptyList<Segment>(), named(listOf(chapter("Opening", 0), chapter("Scene 2", 300)), 1_200_000))
    }

    @Test fun aDevicesNameCannotBreakTheHeader() {
        assertEquals("Alex's TV", Jellyfin.headerSafe("Alex’s \"TV\""))
        assertEquals("TV", Jellyfin.headerSafe("客厅"))
    }

    @Test fun aProxyMaySendHttpToHttpsOnTheSameHostOnly() {
        assertEquals("https://films.example.com/jellyfin", secured("http://films.example.com:8096/jellyfin", "https://films.example.com/jellyfin/System/Info/Public"))
        assertEquals("https://films.example.com:8920", secured("http://films.example.com", "https://Films.Example.com:8920/System/Info/Public"))
        for (to in listOf("https://other.example.com/", "http://films.example.com/web/", "/web/", "", null, "::")) assertEquals(null, secured("http://films.example.com", to))
    }

    @Test fun onlyPlainHttpAwayFromHomeIsExposed() {
        assertTrue(exposed("http://films.example.com") && !exposed("https://films.example.com") && !exposed("http://192.168.1.20:8096") && !exposed("http://nas.local"))
    }

    @Test fun aWatchedTitleSeenAgainIsUnderWay() {
        val data = json.decodeFromString<UserData>("""{"Played":true,"PlaybackPositionTicks":600000000}""")
        assertTrue(!data.played && Item("a", userData = data).started)
        assertTrue(json.decodeFromString<UserData>("""{"Played":true}""").played)
    }

    @Test fun aMomentComparesWithTheServers() {
        assertEquals("2026-12-24T01:54:14", utc(1_798_077_254_000))
        assertTrue("2026-12-24T01:54:14.332935Z" > utc(1_798_077_254_000) && "2026-12-24T01:54:13.9Z" < utc(1_798_077_254_000))
    }
}
