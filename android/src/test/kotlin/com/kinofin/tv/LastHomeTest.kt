package com.kinofin.tv

import java.io.File
import kotlin.io.path.createTempDirectory
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.yield
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class LastHomeTest {
    private val folder: File = createTempDirectory("home").toFile()
    private val film = Item("film", name = "The Long Voyage", type = "Movie", productionYear = 2024, imageTags = mapOf("Primary" to "tag"), userData = UserData(600_000_000, true, isFavorite = true))
    private val page = HomePage(listOf(film), listOf(HomeRow("Continue Watching", listOf(film), stills = true)))

    @After fun clean() { folder.deleteRecursively() }

    @Test fun homeIsKeptForWhoeverSawIt() = runBlocking {
        val homes = LastHome(folder) { true }
        assertNull(homes.read("bristol/alex"))
        homes.keep(page, "bristol/alex")
        assertEquals(page, LastHome(folder) { true }.read("bristol/alex"))
        assertNull(homes.read("bristol/robin"))
        // Cut short, or another Kinofin's: as if there were none.
        folder.listFiles()!!.single().writeText("{\"Spotlight\":[")
        assertNull(homes.read("bristol/alex"))
    }

    /** A Home still on its way to the disk as somebody signs out is gone too, whichever of the two comes first. */
    @Test fun whoSignsOutTakesItAlong() = runBlocking {
        var signedIn = true
        val homes = LastHome(folder) { signedIn }
        homes.keep(page, "bristol/alex")
        signedIn = false
        homes.forget("bristol/alex")
        homes.keep(page, "bristol/alex")
        assertNull(homes.read("bristol/alex"))
        assertTrue(folder.listFiles()!!.isEmpty())
    }

    @Test fun theLastOneIsShownUntilTheServerAnswers() = runBlocking {
        val answer = CompletableDeferred<String>()
        val home = Loaded({ "last" }) { answer.await() }
        val loading = launch { home.load() }
        while (home.value == null) yield()
        assertEquals("last", home.value)
        answer.complete("now")
        loading.join()
        assertEquals("now", home.value)
    }

    /** Signed out over there, or not to be reached: the page says so as before, and not a Home from yesterday over it. */
    @Test fun aServerThatRefusesIsStillSaid() = runBlocking {
        val refused = CompletableDeferred<String>()
        val home = Loaded({ "last" }) { refused.await() }
        val loading = launch { home.load() }
        while (home.value == null) yield()
        refused.completeExceptionally(Failure.SignedOut())
        loading.join()
        assertNull(home.value)
        assertTrue(home.failure is Failure.SignedOut)

        // What the server did send stays, as ever.
        var there = true
        val page = Loaded({ "last" }) { if (there) "now" else throw Failure.Unreachable() }
        page.load()
        there = false
        page.load()
        assertEquals("now", page.value)
    }

    /** Under a title's page, or with Kinofin left, a list that got no answer asked again every three seconds for as long as that took. */
    @Test fun theNextTryWaitsUntilThePageIsSeen() = runBlocking {
        var asked = 0
        val page = Loaded { if (++asked < 3) throw Failure.Unreachable() else "now" }
        val seen = CompletableDeferred<Unit>()
        val loading = async { page.insist(seen::await, pause = 1) {} }
        delay(50)
        assertEquals(1, asked)
        seen.complete(Unit)
        assertEquals("now", loading.await())
        assertEquals(3, asked)
    }
}
