package com.kinofin.tv

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.layout.layout
import androidx.compose.ui.text.font.FontWeight
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope

class Details(val item: Item, val episodes: List<Item>) {
    val next = nextEpisode(episodes)
    /** By number, specials last. */
    val seasons = episodes.groupBy { it.parentIndexNumber ?: 0 }.toSortedMap(compareBy { if (it == 0) Int.MAX_VALUE else it })
}

suspend fun detailsOf(client: Jellyfin, item: Item): Details = coroutineScope {
    val episodes = async { if (item.type == "Series") client.episodes(item.id) else emptyList() }
    Details(client.item(item.id), episodes.await())
}

/** A film's page or a show's. What the tile knew is there at once, in its place; the rest joins it. */
@Composable
fun TitlePage(app: App, client: Jellyfin, known: Item) {
    val loaded = remember { Loaded { detailsOf(client, known) } }
    LaunchedEffect(app.changes) { loaded.load() }
    val details = loaded.value
    val item = details?.item ?: known
    val show = item.type == "Series"
    val next = details?.next
    // What Play is about: a film, or the episode it goes on with.
    val aim = if (show) next else item
    val (play, episodes) = remember { FocusRequester() to FocusRequester() }
    var inRow by rememberSaveable { mutableStateOf(false) }
    val more = rememberSpot()

    if (details == null && loaded.failure != null) return Loading(loaded, app) {}
    Steps(if (inRow) STEP else 0) {
        Hero(item.name, facts(item, details?.seasons?.keys?.count { it != 0 }), item.overview.orEmpty(), client.backdrop(item), aside = inRow, onFocus = { inRow = false },
            rating = item.officialRating, score = item.communityRating, below = episodes.takeIf { !details?.episodes.isNullOrEmpty() },
            bar = { aim?.progress?.let { WatchBar(it, aim.timeLeft, episode = aim.name.takeIf { show }) } }) {
            val word = if (aim?.started == true) "Resume" else "Play"
            Button(if (show && next != null) "$word ${next.number}".trim() else word, Modifier.focusRequester(play), icon = R.drawable.play, main = true) {
                app.open(Place.Player(aim ?: item, fromStart = false))
            }
            val favorite = item.userData.isFavorite
            RoundButton(if (favorite) R.drawable.heart_filled else R.drawable.heart, if (favorite) "Remove from Favorites" else "Add to Favorites",
                tint = Ink.heart.takeIf { favorite }) { app.mark { client.markFavorite(item.id, !favorite) } }
            RoundButton(R.drawable.more, "More", Modifier.marks(more)) {
                val watched = item.userData.played
                val first = details?.seasons?.values?.firstOrNull()?.minByOrNull { it.indexNumber ?: 0 }
                app.menu = Menu(listOf(MenuGroup(listOfNotNull(
                    MenuRow("Play from Beginning") { app.open(Place.Player(if (show) first ?: item else item, fromStart = true)) }.takeIf { show || item.started },
                    MenuRow(if (watched) "Mark as Unwatched" else "Mark as Watched") { app.mark { client.markWatched(item.id, !watched) } },
                ))), more.bounds.left.toInt(), more.bounds.bottom.toInt() + 16, width = 440)
            }
        }
        if (details != null) {
            if (show) Episodes(app, client, details, episodes, aside = inRow) { inRow = true } else Cast(client, item.people.filter { it.type == "Actor" }.take(6))
        }
    }
    LaunchedEffect(Unit) { play.requestFocus() }
}

/** One season's episodes, opening at the one Play goes on with. */
@Composable
private fun Episodes(app: App, client: Jellyfin, details: Details, requester: FocusRequester, aside: Boolean, onFocus: () -> Unit) {
    if (details.episodes.isEmpty()) return
    var chosen by rememberSaveable { mutableStateOf<Int?>(null) }
    val season = chosen?.takeIf { it in details.seasons } ?: details.next?.parentIndexNumber ?: details.seasons.firstKey()
    val episodes = details.seasons.getValue(season)
    val spot = rememberSpot()
    fun name(number: Int) = if (number == 0) "Specials" else "Season $number"
    Shelf(remember(details, season) { episodes.map { client.episodeTile(it, hidden(it, details.next)) } }, STILL_WIDTH, STILL_HEIGHT, aside,
        Modifier.offset(y = 703.px), start = episodes.indexOfFirst { it.id == details.next?.id }.coerceAtLeast(0), contents = season, requester = requester, onFocus = onFocus,
        heading = { away ->
            if (details.seasons.size < 2) Heading(name(season), away) else {
                Choice(name(season), Type.Headline, Modifier.offset(x = (-12).px).marks(spot).onFocusChanged { if (it.isFocused) onFocus() }, quiet = away) {
                    app.menu = Menu(listOf(MenuGroup(details.seasons.keys.map { MenuRow(name(it), checked = it == season) { chosen = it } })), Edge.SIDE, spot.bounds.bottom.toInt() + 16)
                }
            }
        },
        onHold = { at, spot -> app.menu = holdMenu(app, client, episodes[at], spot, opens = false) }) { app.open(Place.Player(episodes[it], fromStart = false)) }
}

/** Who is in it. A press would have nowhere to go yet, so the remote passes them by. */
@Composable
private fun Cast(client: Jellyfin, people: List<Person>) {
    if (people.isEmpty()) return
    Column(Modifier.offset(Edge.SIDE.px, 703.px)) {
        Box(Modifier.height(45.px), Alignment.CenterStart) { Heading("Cast", away = false) }
        // The posters' columns, which leave a long name whole.
        Row(Modifier.padding(top = 24.px), Arrangement.spacedBy((POSTER_WIDTH + Edge.GAP - 168).px)) {
            for ((index, person) in people.withIndex()) Column(Modifier.width(168.px)) {
                Box(Modifier.size(168.px).clip(CircleShape).background(Ink.control)) {
                    if (person.primaryImageTag == null) Box(Modifier.fillMaxSize(), Alignment.Center) { Icon(R.drawable.person, 72, Ink.secondary) }
                    Picture(person.primaryImageTag?.let { client.picture(person.id, "Primary", it, 168, 168) }, Modifier.fillMaxSize(), Alignment.TopCenter)
                }
                // Under their face, up to the next one's; the first one's never past the margin.
                val words = Modifier.layout { measurable, constraints ->
                    val placed = measurable.measure(constraints.copy(minWidth = 0, maxWidth = (if (index == 0) 216 else 272).px.roundToPx()))
                    val x = (constraints.maxWidth - placed.width) / 2
                    layout(constraints.maxWidth, placed.height) { placed.place(if (index == 0) x.coerceAtLeast(0) else x, 0) }
                }
                Words(person.name, Type.Caption, Modifier.padding(top = 16.px).then(words), weight = FontWeight.SemiBold)
                Words(person.role.orEmpty(), Type.Caption, Modifier.padding(top = 4.px).then(words), color = Ink.secondary)
            }
        }
    }
}
