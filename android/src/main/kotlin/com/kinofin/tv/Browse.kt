package com.kinofin.tv

import android.os.SystemClock
import androidx.activity.compose.BackHandler
import androidx.compose.animation.core.animateIntAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.LocalBringIntoViewSpec
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.itemsIndexed
import androidx.compose.foundation.lazy.grid.rememberLazyGridState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.layout.layout
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.IntOffset
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.currentStateAsState
import androidx.lifecycle.repeatOnLifecycle
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.serialization.Serializable

// Four stills or six posters across, the next one peeking.
const val STILL_WIDTH = 392
const val STILL_HEIGHT = 220
const val POSTER_WIDTH = 248
const val POSTER_HEIGHT = 372
/** How far a page moves up when the remote goes from its title into the first row: the next row then shows. */
const val STEP = 190
const val BETWEEN = 84

// What a title's tile shows [HomeTile]

private fun Jellyfin.of(item: Item, kind: String, width: Int, height: Int?): String? = item.imageTags[kind]?.let { picture(item.id, kind, it, width, height) }

fun Jellyfin.backdrop(item: Item, width: Int = 1920, height: Int? = null): String? = item.backdropImageTags.firstOrNull()?.let { picture(item.id, "Backdrop", it, width, height) }
    ?: item.parentBackdropImageTags.firstOrNull()?.let { tag -> item.parentBackdropItemId?.let { picture(it, "Backdrop", tag, width, height) } }

/** Continue Watching's still: an episode's own, a film's landscape picture. */
fun Jellyfin.stillTile(item: Item): Tile {
    val episode = item.type == "Episode"
    return Tile(item.id, of(item, if (episode) "Primary" else "Thumb", STILL_WIDTH, STILL_HEIGHT) ?: backdrop(item, STILL_WIDTH, STILL_HEIGHT),
        name = if (episode) item.seriesName ?: item.name else item.name,
        detail = if (episode) item.number else item.productionYear?.toString().orEmpty(),
        trailing = item.timeLeft ?: item.runTimeTicks?.takeIf { it > 0 }?.let(::length).orEmpty(), progress = item.progress)
}

fun Jellyfin.posterTile(item: Item, kind: Boolean = false): Tile = Tile(item.id, of(item, "Primary", POSTER_WIDTH, POSTER_HEIGHT), item.name,
    item.productionYear?.toString().orEmpty(), trailing = if (!kind) "" else if (item.type == "Series") "TV Show" else "Movie", progress = item.progress, watched = item.userData.played)

/** An episode on its show's page. One you haven't got to keeps its picture and words back: asked for 16 pixels wide, a picture is only colours. */
fun Jellyfin.episodeTile(item: Item, hidden: Boolean): Tile {
    val (width, height) = if (hidden) 16 to null else STILL_WIDTH to STILL_HEIGHT
    return Tile(item.id, of(item, "Primary", width, height) ?: backdrop(item, width, height),
        name = item.indexNumber?.let { "$it. ${item.name}" } ?: item.name, detail = item.timeLeft ?: item.runTimeTicks?.let(::length).orEmpty(),
        progress = item.progress, watched = item.userData.played, hidden = hidden, about = item.overview.takeIf { !hidden })
}

/** Select held on a tile. A press does the usual thing, so the first entry is the other one [ItemMenuRule, TouchItemMenu]. */
fun holdMenu(app: App, client: Jellyfin, item: Item, spot: Spot, opens: Boolean = true, resumes: Boolean = false): Menu {
    val (watched, favorite) = item.userData.played to item.userData.isFavorite
    val play = listOfNotNull(
        MenuRow(if (item.type == "Episode") "Go to Show" else "Open") { app.open(Place.Title(showOf(item))) }.takeIf { opens },
        MenuRow("Play from Beginning") { app.open(Place.Player(item, fromStart = true)) }.takeIf { item.started },
        MenuRow("Remove from Continue Watching") { app.remove(item, client) }.takeIf { resumes && item.started })
    val state = listOf(
        MenuRow(if (watched) "Mark as Unwatched" else "Mark as Watched") { app.mark { client.markWatched(item.id, !watched) } },
        MenuRow(if (favorite) "Remove from Favorites" else "Add to Favorites") { app.mark { client.markFavorite(item.id, !favorite) } })
    // Beside the picture, on the side with the room, its top level with the lifted picture's.
    val at = spot.bounds
    val left = at.right + 60 + 528 > 1920 - 60
    return Menu(listOf(MenuGroup(play), MenuGroup(state)).filter { it.rows.isNotEmpty() }, x = (if (left) at.left - 60 else at.right + 60).toInt(), y = at.top.toInt() - 10,
        width = 528, fromRight = left, lit = Rect(at.left - 24, at.top - 24, at.right + 24, at.bottom + 104))
}

/** An episode's show, as far as the episode knows it: its page asks for the rest. */
fun showOf(item: Item): Item = if (item.type != "Episode" || item.seriesId == null) item else Item(item.seriesId, item.seriesName.orEmpty(), "Series",
    backdropImageTags = item.parentBackdropImageTags.takeIf { item.parentBackdropItemId == item.seriesId }.orEmpty(),
    imageTags = item.seriesPrimaryImageTag?.let { mapOf("Primary" to it) }.orEmpty())

// The tabs

@Composable
fun Main(app: App, client: Jellyfin, person: Account) {
    var tab by rememberSaveable { mutableStateOf(Tab.Home) }
    val pages = rememberSaveableStateHolder()
    // When Home last had its answer, by the clock that runs on while the TV sleeps.
    var answered by remember { mutableStateOf<Long?>(null) }
    val home = remember {
        Loaded({ app.homes.read(person.id) }) {
            homeOf(client, app.removed).also {
                answered = SystemClock.elapsedRealtime()
                app.work.launch { app.homes.keep(it, person.id) }
            }
        }
    }
    val (tabs, face) = remember { FocusRequester() to FocusRequester() }
    var onTop by remember { mutableStateOf(false) }
    var switched by remember { mutableStateOf(false) }
    fun show(next: Tab) {
        switched = next != tab
        tab = next
    }
    val line: @Composable () -> Unit = {
        TopLine(tab, tabs, person.name, face, onTab = ::show, onFace = { app.menu = peopleMenu(app, person) }, onFocus = { onTop = it })
    }
    // Back goes to the tabs first, then Home, then out of the app, and never asks [facts: Back].
    BackHandler(tab != Tab.Home && onTop) { show(Tab.Home) }
    // Each tab draws the line anew: the remote stays on it.
    LaunchedEffect(tab) { if (switched) tabs.requestFocus() }
    LaunchedEffect(app.changes) { home.load() }
    // Back in the app, or the TV on again: nobody told Kinofin what was watched elsewhere or added meanwhile. A TV that wakes has no network yet.
    val lifecycle = LocalLifecycleOwner.current
    LaunchedEffect(lifecycle) {
        lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            if (!stale(answered, SystemClock.elapsedRealtime())) return@repeatOnLifecycle
            while (runCatching { client.publicInfo() }.isFailure) delay(3_000)
            app.changed()
        }
    }
    pages.SaveableStateProvider(tab) {
        when (tab) {
            Tab.Home -> Home(app, client, home, starts = !switched, onTop, tabs, line)
            Tab.Library -> Library(app, client, onTop, tabs, line)
            Tab.Search -> Search(app, client, onTop, tabs, line)
        }
    }
}

/** Everyone signed in on this TV. Two servers have the same person twice, so theirs are named too. */
private fun peopleMenu(app: App, person: Account): Menu {
    val servers = app.people.map { it.server }.distinct().size > 1
    return Menu(listOf(
        MenuGroup(app.people.map { MenuRow(if (servers) "${it.name}, ${it.serverName}" else it.name, checked = it.id == person.id, face = it.name) { app.change(it) } } +
            MenuRow("Add User", icon = R.drawable.add) { app.adding = true }, title = "Switch User"),
        MenuGroup(listOf(MenuRow("Sign Out") { app.signOut(person) })),
    ), x = 1920 - Edge.SIDE, y = 128, width = if (servers) 560 else 400, fromRight = true)
}

/**
 * Something a page asks the server for. What it has stays while it asks again, and when that fails. `last`: as this TV kept it, shown until the
 * server has answered. If it doesn't, that is gone again: the page says what is wrong, as it does without it.
 */
class Loaded<T>(private val last: suspend () -> T? = { null }, private val ask: suspend () -> T) {
    var value by mutableStateOf<T?>(null)
        private set
    var failure by mutableStateOf<Failure?>(null)
        private set
    private var answered = false

    suspend fun load() = coroutineScope {
        if (value == null) launch { last()?.let { if (!answered && failure == null) value = it } }
        try {
            value = ask()
            answered = true
            failure = null
        } catch (e: Failure) {
            if (!answered) value = null
            failure = e
        }
    }
}

/**
 * Asks again every few seconds until the server answers: these pages have nothing to press for another try. `seen` returns once the page is in
 * front: the next try waits for that.
 */
suspend fun <T> Loaded<T>.insist(seen: suspend () -> Unit, pause: Long = 3_000, tell: (Failure?) -> Unit): T {
    while (true) {
        load()
        tell(failure)
        value?.let { return it }
        if (failure is Failure.SignedOut) awaitCancellation()
        delay(pause)
        seen()
    }
}

/** No title's page or film over the tabs, and Kinofin not left. */
@Composable
private fun inFront(app: App): suspend () -> Unit {
    val state by LocalLifecycleOwner.current.lifecycle.currentStateAsState()
    return { snapshotFlow { app.places.isEmpty() && state.isAtLeast(Lifecycle.State.STARTED) }.first { it } }
}

@Composable
private fun Trouble(failure: Failure) = Words(if (failure is Failure.SignedOut) "Signed out" else "Can’t reach the server", Type.Title3, weight = FontWeight.Bold)

/** The page once it is there; until then the spinner, or what went wrong. */
@Composable
fun <T> Loading(loaded: Loaded<T>, app: App, content: @Composable (T) -> Unit) {
    val value = loaded.value
    val failure = loaded.failure
    var tries by remember { mutableIntStateOf(0) }
    LaunchedEffect(tries) { if (tries > 0) loaded.load() }
    when {
        value != null -> content(value)
        failure is Failure.SignedOut -> Notice("Signed Out", "The server ended this sign-in. Sign in again to go on.", "Sign In") { app.signInAgain() }
        failure != null -> Notice("Can’t Reach the Server", "Check that it is on and this TV is on the internet.", "Try Again") { tries++ }
        else -> Box(Modifier.fillMaxSize(), Alignment.Center) { Spinner() }
    }
}

// Home

@Serializable data class HomeRow(val name: String, val items: List<Item>, val stills: Boolean = false)
@Serializable data class HomePage(val spotlight: List<Item>, val rows: List<HomeRow>)

suspend fun homeOf(client: Jellyfin, removed: Set<String>): HomePage = coroutineScope {
    val (resume, next) = async { client.resume() } to async { client.nextUp() }
    val libraries = client.views()
    // "Mixed Movies and Shows" comes with no kind: asked for each.
    fun newest(kind: String, type: String) = libraries.filter { it.collectionType == kind || it.collectionType == null && it.type == "CollectionFolder" }
        .map { async { client.latest(it.id, type.takeIf { _ -> it.collectionType == null }) } }
    val (films, added) = newest("movies", "Movie") to newest("tvshows", "Episode")
    fun List<Item>.newestFirst() = distinctBy { it.id }.sortedByDescending { it.dateCreated.orEmpty() }.take(20)
    val movies = films.flatMap { it.await() }.newestFirst()
    // Home recommends shows, never an episode or a season. A show with one new episode is listed by that episode, and asked for.
    val new = added.flatMap { it.await() }
    val shows = (runCatching { client.items(new.filter { it.type != "Series" }.mapNotNull { it.seriesId }.distinct()) }.getOrDefault(emptyList()) + new.filter { it.type == "Series" }).associateBy { it.id }
    val series = new.map { if (it.type == "Series") it else (shows[it.seriesId] ?: showOf(it.copy(type = "Episode"))).copy(dateCreated = it.dateCreated) }.newestFirst()
    HomePage(spotlight(movies + series), listOf(
        HomeRow("Continue Watching", continueWatching(resume.await(), next.await().filter { it.id !in removed }), stills = true),
        HomeRow("Recently Added Movies", movies), HomeRow("Recently Added Shows", series),
    ).filter { it.items.isNotEmpty() })
}

/** `y` measured from the page's top, whatever the screen's height: a page is taller than the screen and moves up by whole steps. */
@Composable
fun Steps(up: Int, content: @Composable () -> Unit) {
    val moved by animateIntAsState(up, settle(320), label = "page")
    Box(Modifier.fillMaxSize().offset { IntOffset(0, -moved.px.roundToPx()) }.layout { measurable, constraints ->
        val placed = measurable.measure(constraints.copy(minHeight = 0, maxHeight = Constraints.Infinity))
        layout(constraints.maxWidth, constraints.maxHeight) { placed.place(0, 0) }
    }) { content() }
}

@Composable
private fun Home(app: App, client: Jellyfin, home: Loaded<HomePage>, starts: Boolean, onTop: Boolean, tabs: FocusRequester, line: @Composable () -> Unit) {
    val play = remember { FocusRequester() }
    // The row the remote is in, by name: Continue Watching can come in above it. None is the spotlight and the tabs.
    var inRow by rememberSaveable { mutableStateOf<String?>(null) }
    Loading(home, app) { page ->
        val row = page.rows.indexOfFirst { it.name == inRow }
        val films = page.spotlight
        val started = page.rows.firstOrNull()?.stills == true
        // Stills share the screen with the spotlight and end 60 above its foot. Posters are too tall for that.
        val tops = page.rows.runningFold(if (started) 1020 - shelfHeight(STILL_HEIGHT) else 703) { top, it ->
            top + shelfHeight(if (it.stills) STILL_HEIGHT else POSTER_HEIGHT) + BETWEEN
        }
        BackHandler(!onTop) {
            inRow = null
            tabs.requestFocus()
        }
        Steps(when (row) { -1 -> 0; 0 -> STEP; else -> tops[row] - BETWEEN }) {
            if (films.isNotEmpty()) {
                var shown by rememberSaveable { mutableIntStateOf(0) }
                var turns by remember { mutableIntStateOf(0) }
                val film = films[shown.coerceAtMost(films.lastIndex)]
                val still = row < 0 && app.places.isEmpty() && app.menu == null
                // Each stays eight seconds, then the next comes by itself, but only while the spotlight is what is being looked at.
                LaunchedEffect(shown, turns, still) {
                    if (!still || films.size < 2) return@LaunchedEffect
                    delay(8_000)
                    shown = (shown + 1) % films.size
                }
                LaunchedEffect(films, shown) { client.backdrop(films[(shown + 1) % films.size])?.let { Pictures.load(it, "shaded $it", Shade::over) } }
                Hero(film.name, facts(film), film.overview.orEmpty(), client.backdrop(film), aside = row >= 0, onFocus = { inRow = null }, rating = film.officialRating, score = film.communityRating,
                    onName = { app.open(Place.Title(film)) }, dots = films.size to shown) {
                    Button("Play", Modifier.focusRequester(play).onPreviewKeyEvent {
                        // Play is alone on its line, so left and right turn the spotlight.
                        val step = when (it.key) { Key.DirectionLeft -> films.size - 1; Key.DirectionRight -> 1; else -> 0 }
                        if (step == 0 || it.type != KeyEventType.KeyDown || films.size < 2) return@onPreviewKeyEvent false
                        shown = (shown + step) % films.size
                        turns++
                        true
                    }, icon = R.drawable.play, main = true) { app.open(if (film.type == "Series") Place.Title(film) else Place.Player(film, fromStart = false)) }
                }
            }
            for ((index, shelf) in page.rows.withIndex()) key(shelf.name) {
                val stills = shelf.stills
                Shelf(remember(shelf) { shelf.items.map { if (stills) client.stillTile(it) else client.posterTile(it) } },
                    if (stills) STILL_WIDTH else POSTER_WIDTH, if (stills) STILL_HEIGHT else POSTER_HEIGHT, aside = row >= 0,
                    Modifier.offset(y = tops[index].px), heading = { Heading(shelf.name, it) }, onFocus = { inRow = shelf.name },
                    onHold = { at, spot -> app.menu = holdMenu(app, client, shelf.items[at], spot, resumes = stills) }) {
                    // Continue Watching goes on at once; a poster opens its page.
                    app.open(if (stills) Place.Player(shelf.items[it], fromStart = false) else Place.Title(shelf.items[it]))
                }
            }
            line()
        }
        if (page.rows.isEmpty()) Notice("Nothing Here Yet", "New titles appear here when your server adds them.")
        if (films.isNotEmpty() && starts) LaunchedEffect(Unit) { play.requestFocus() }
    }
}

// Library

@Composable
private fun Library(app: App, client: Jellyfin, onTop: Boolean, tabs: FocusRequester, line: @Composable () -> Unit) {
    var shows by rememberSaveable { mutableStateOf(false) }
    var sort by rememberSaveable { mutableStateOf(Sort.Added) }
    var filter by rememberSaveable { mutableStateOf(Filter.All) }
    var found by remember(shows, sort, filter) { mutableStateOf<List<Item>?>(null) }
    var total by remember { mutableIntStateOf(0) }
    var failure by remember { mutableStateOf<Failure?>(null) }
    val state = rememberLazyGridState()
    val kind = if (shows) "Series" else "Movie"
    val work = rememberCoroutineScope()
    val inFront = inFront(app)
    // Far down, the tabs aren't there to go to until the page is at its top again.
    BackHandler(!onTop) { work.launch { state.scrollToItem(0); tabs.requestFocus() } }
    LaunchedEffect(shows, sort, filter, app.changes) {
        // As many as are on the page already: what was marked changes in its place.
        val page = Loaded { client.items(kind, sort, filter, 0, maxOf(Jellyfin.PAGE, found.orEmpty().size)) }.insist(inFront) { failure = it }
        found = page.items
        total = page.totalRecordCount
    }
    val items = found
    // The next page, once two rows are left of what is here.
    val near by remember(items) { derivedStateOf { items != null && (state.layoutInfo.visibleItemsInfo.lastOrNull()?.index ?: 0) > items.size - 12 } }
    LaunchedEffect(items, near) {
        if (items == null || !near || items.size >= total) return@LaunchedEffect
        val next = Loaded { client.items(kind, sort, filter, items.size) }.insist(inFront) { failure = it }
        // One the server added since would come twice.
        found = (items + next.items).distinctBy(Item::id)
    }
    val density = LocalDensity.current
    // The row the remote is in stands clear of the top, and its words of the foot.
    val clear = remember(density) { with(density) { Clear(150.px.toPx(), (16 + 68 + 60).px.toPx()) } }
    // The picture the remote is on, or -1 while it is above them.
    var on by remember { mutableIntStateOf(-1) }
    val heir = heir(items.orEmpty()) { on >= 0 }
    CompositionLocalProvider(LocalBringIntoViewSpec provides clear) {
        LazyVerticalGrid(GridCells.Fixed(6), Modifier.fillMaxSize(), state, PaddingValues(start = Edge.SIDE.px, end = Edge.SIDE.px, bottom = 60.px),
            verticalArrangement = Arrangement.spacedBy(Edge.GAP.px), horizontalArrangement = Arrangement.spacedBy(Edge.GAP.px)) {
            item(span = { GridItemSpan(maxLineSpan) }) {
                Column {
                    Box(Modifier.layout { measurable, constraints ->
                        // The line runs from edge to edge, and the grid leaves room at the sides.
                        val side = Edge.SIDE.px.roundToPx()
                        val placed = measurable.measure(constraints.copy(maxWidth = constraints.maxWidth + 2 * side))
                        layout(constraints.maxWidth, placed.height) { placed.place(-side, 0) }
                    }) { line() }
                    Row(Modifier.fillMaxWidth().padding(top = 32.px).height(72.px).keepsFocus(sideways), Arrangement.spacedBy(20.px), Alignment.CenterVertically) {
                        Choice(if (shows) "TV Shows" else "Movies", Type.Title2, Modifier.offset(x = (-12).px)) {
                            app.menu = Menu(listOf(MenuGroup(listOf(false, true).map { MenuRow(if (it) "TV Shows" else "Movies", checked = it == shows) { shows = it } })), Edge.SIDE, 238)
                        }
                        Spacer(Modifier.weight(1f))
                        Choice(filter.title, Type.Callout) {
                            app.menu = Menu(listOf(MenuGroup(Filter.entries.map { MenuRow(it.title, checked = it == filter) { filter = it } })), 1920 - Edge.SIDE - 300, 238, fromRight = true)
                        }
                        Choice(sort.title, Type.Callout) {
                            app.menu = Menu(listOf(MenuGroup(Sort.entries.map { MenuRow(it.title, checked = it == sort) { sort = it } }, "Sort By")), 1920 - Edge.SIDE, 238, fromRight = true)
                        }
                    }
                }
            }
            if (items != null) itemsIndexed(items, key = { _, item -> item.id }) { index, item ->
                Card(remember(item) { client.posterTile(item) }, POSTER_WIDTH, POSTER_HEIGHT, aside = on >= 0,
                    (if (index == heir.index) Modifier.focusRequester(heir.requester) else Modifier).onFocusChanged {
                        if (it.isFocused) { on = index; heir.on = index } else if (on == index) on = -1
                    },
                    onHold = { spot -> app.menu = holdMenu(app, client, item, spot) }) { app.open(Place.Title(item)) }
            }
        }
    }
    if (items == null) Box(Modifier.fillMaxSize(), Alignment.Center) {
        failure?.let { Trouble(it) } ?: Spinner()
    } else if (items.isEmpty()) Box(Modifier.fillMaxSize(), Alignment.Center) {
        Words(if (filter == Filter.All) "Nothing here yet" else "No ${filter.title.lowercase()} ${if (shows) "TV shows" else "movies"}", Type.Title3, weight = FontWeight.Bold)
    }
}

// Search

@Composable
private fun Search(app: App, client: Jellyfin, onTop: Boolean, tabs: FocusRequester, line: @Composable () -> Unit) {
    var typed by rememberSaveable { mutableStateOf("") }
    var digits by rememberSaveable { mutableStateOf(false) }
    var found by remember { mutableStateOf<List<Item>?>(null) }
    var failure by remember { mutableStateOf<Failure?>(null) }
    var inside by remember { mutableStateOf(false) }
    val inFront = inFront(app)
    BackHandler(!onTop) { tabs.requestFocus() }
    LaunchedEffect(typed, app.changes) {
        val words = typed.trim()
        if (words.isEmpty()) { found = null; return@LaunchedEffect }
        // Until the next letter would have come.
        delay(300)
        found = ranked(Loaded { client.search(words) }.insist(inFront) { failure = it }, words)
    }
    Box(Modifier.fillMaxSize()) {
        Row(Modifier.offset(Edge.SIDE.px, 155.px).height(80.px), Arrangement.spacedBy(24.px), Alignment.CenterVertically) {
            Icon(R.drawable.search, 60, Ink.secondary)
            Words(typed.ifEmpty { "Movies and TV shows" }, Type.Title2, weight = FontWeight.SemiBold, color = if (typed.isEmpty()) Ink.secondary else Color.White)
        }
        Row(Modifier.offset(y = 262.px).fillMaxWidth().padding(horizontal = (Edge.SIDE - 8).px).height(84.px).keepsFocus(sideways), Arrangement.SpaceBetween, Alignment.CenterVertically) {
            Key(if (digits) "ABC" else "123", small = true) { digits = !digits }
            Key("SPACE", small = true) { if (typed.isNotEmpty() && !typed.endsWith(" ")) typed += " " }
            for (letter in if (digits) "1234567890" else "abcdefghijklmnopqrstuvwxyz") Key("$letter") { typed += letter }
            Control({ typed = typed.dropLast(1) }, rest = Color.Transparent, shape = RoundedCornerShape(16.px)) { ink ->
                Box(Modifier.size(66.px, 76.px), Alignment.Center) { Icon(R.drawable.backspace, 48, if (ink == Color.White) Ink.secondary else ink, says = "Delete") }
            }
        }
        val items = found
        if (!items.isNullOrEmpty()) {
            Shelf(remember(items) { items.map { client.posterTile(it, kind = true) } }, POSTER_WIDTH, POSTER_HEIGHT, aside = inside, Modifier.offset(y = 404.px).onFocusChanged { inside = it.hasFocus },
                heading = { Heading("Top Results", it) }, onHold = { at, spot -> app.menu = holdMenu(app, client, items[at], spot) }) { app.open(Place.Title(items[it])) }
        } else if (items == null) {
            failure?.let { Box(Modifier.align(Alignment.Center)) { Trouble(it) } }
        } else {
            Words("No results for “${typed.trim()}”", Type.Title3, Modifier.align(Alignment.Center), weight = FontWeight.Bold)
        }
        line()
    }
}

@Composable
private fun Key(name: String, small: Boolean = false, onPress: () -> Unit) {
    Control(onPress, rest = Color.Transparent, shape = RoundedCornerShape(16.px)) { ink ->
        val rests = ink == Color.White
        if (small) Box(Modifier.height(76.px).padding(horizontal = 8.px), Alignment.Center) {
            Box(Modifier.height(44.px).background(if (rests) Ink.secondary else Color.Transparent, CircleShape).padding(horizontal = 12.px), Alignment.Center) {
                Words(name, Type.Small, color = if (rests) Ink.page else ink, weight = FontWeight.SemiBold)
            }
        } else Box(Modifier.size(52.px, 76.px), Alignment.Center) { Words(name, Type.Title3, color = if (rests) Ink.secondary else ink) }
    }
}
