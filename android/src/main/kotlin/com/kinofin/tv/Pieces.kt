package com.kinofin.tv

import androidx.activity.compose.BackHandler
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.focusGroup
import androidx.compose.foundation.gestures.LocalBringIntoViewSpec
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.wrapContentWidth
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.State
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.focus.FocusDirection
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.focusRestorer
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.ClipOp
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Matrix
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.layout
import androidx.compose.ui.layout.onPlaced
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

// The pieces every screen is built from.

// Focus that stays where it belongs

private val arrows = setOf(FocusDirection.Up, FocusDirection.Down, FocusDirection.Left, FocusDirection.Right)

/** The arrows can't leave this: a page for what lies under it, or a line by its ends, where the nearest thing is in another line. */
fun Modifier.keepsFocus(from: Set<FocusDirection> = arrows): Modifier = focusProperties { onExit = { if (requestedFocusDirection in from) cancelFocusChange() } }.focusGroup()
val sideways = setOf(FocusDirection.Left, FocusDirection.Right)

/** Asks for focus as soon as there is something to have it. */
@Composable
fun FocusOn(requester: FocusRequester, vararg when_: Any?) = LaunchedEffect(*when_) { runCatching { requester.requestFocus() } }

// Buttons

/** How far a picture grows under the remote: by a twentieth, a wide one by less. */
private fun grown(width: Float): Float = min(1.05f, 1 + 26 / max(width, 1f))

/** The button the remote is on takes the room it grows into: its left edge stays on the margin, and the next one stays 20 away. */
private fun Modifier.grows(lift: State<Float>): Modifier = layout { measurable, constraints ->
    val placed = measurable.measure(constraints)
    val scale = 1 + lift.value * (min(1.05f, 1 + 16.px.toPx() / max(placed.width, 1)) - 1)
    val width = (placed.width * scale).roundToInt()
    layout(width, placed.height) {
        placed.placeWithLayer((width - placed.width) / 2, 0) {
            scaleX = scale
            scaleY = scale
        }
    }
}

/** Anything pressed: white with dark words while the remote is on it. */
@Composable
fun Control(
    onPress: () -> Unit, modifier: Modifier = Modifier, rest: Color = Ink.control, shape: Shape = CircleShape, onFocus: (Boolean) -> Unit = {},
    content: @Composable RowScope.(Color) -> Unit,
) {
    var focused by remember { mutableStateOf(false) }
    Row(
        modifier.grows(lifted(focused)).press({ focused = it; onFocus(it) }, onPress = onPress).background(if (focused) Ink.focus else rest, shape),
        verticalAlignment = Alignment.CenterVertically,
    ) { content(if (focused) Ink.onFocus else Color.White) }
}

/** Words, with an icon before them. `main` is for Play, Resume or Continue: one a screen, a step brighter. */
@Composable
fun Button(title: String, modifier: Modifier = Modifier, icon: Int? = null, main: Boolean = false, onPress: () -> Unit) {
    Control(onPress, modifier, rest = if (main) Ink.main else Ink.control) { ink ->
        // An icon has air of its own round it.
        Row(Modifier.height(72.px).padding(start = (if (icon == null) 42 else 34).px, end = 42.px), Arrangement.spacedBy(6.px), Alignment.CenterVertically) {
            if (icon != null) Icon(icon, 44, ink)
            Words(title, Type.Callout, weight = if (main) FontWeight.SemiBold else FontWeight.Medium, color = ink)
        }
    }
}

@Composable
fun RoundButton(icon: Int, says: String, modifier: Modifier = Modifier, tint: Color? = null, onPress: () -> Unit) {
    Control(onPress, modifier) { ink -> Box(Modifier.size(72.px), Alignment.Center) { Icon(icon, 38, tint ?: ink, says = says) } }
}

/** What is chosen, and two small arrows: a press opens a short menu. One sign for a library, a filter, a sort and a season. */
@Composable
fun Choice(chosen: String, type: Type, modifier: Modifier = Modifier, quiet: Boolean = false, onPress: () -> Unit) {
    val button = type == Type.Callout
    Control(onPress, modifier, rest = if (button) Ink.control else Color.Transparent, shape = if (button) CircleShape else RoundedCornerShape(16.px)) { ink ->
        // Words with no button round them start on the margin. The plate under the remote reaches out past it.
        Row(
            Modifier.height((if (button) 72 else type.size + 23).px).padding(horizontal = (if (button) 36 else 12).px),
            Arrangement.spacedBy(10.px), Alignment.CenterVertically,
        ) {
            val color = if (ink == Color.White) if (quiet) Ink.secondary else if (button) ink else Ink.text else ink
            Words(chosen, type, color = color, weight = when (type) { Type.Callout -> FontWeight.Medium; Type.Title2 -> FontWeight.Bold; else -> FontWeight.SemiBold })
            Icon(R.drawable.choose, max(26, (type.size * 0.72f).toInt()), color.copy(alpha = if (ink == Color.White) 0.62f else 1f))
        }
    }
}

// Menus

data class MenuRow(val title: String, val checked: Boolean = false, val face: String? = null, val icon: Int? = null, val onPress: () -> Unit)
data class MenuGroup(val rows: List<MenuRow>, val title: String? = null)

/**
 * A short menu over the dimmed page. `x` and `y`: its left end and its top, or its right end and its foot when `fromRight` and `upward`.
 * `lit`: the picture it is about, which stays as bright as it was.
 */
data class Menu(val groups: List<MenuGroup>, val x: Int, val y: Int, val width: Int = 400, val fromRight: Boolean = false, val upward: Boolean = false, val lit: Rect? = null)

/** The remote starts on what is chosen. Back closes it, and `onClose` puts the remote back where it was. */
@Composable
fun ShortMenu(menu: Menu, onClose: () -> Unit) {
    val start = remember(menu) { FocusRequester() }
    val rows = menu.groups.flatMap { it.rows }
    val first = rows.firstOrNull { it.checked } ?: rows.first()
    BackHandler(onBack = onClose)
    val shown = appears(160)
    // Opened by holding Select, it hears the rest of that press too: only one that begins here chooses.
    var pressed by remember(menu) { mutableStateOf(false) }
    Box(Modifier.fillMaxSize().onPreviewKeyEvent {
        if (it.key !in listOf(Key.DirectionCenter, Key.Enter, Key.NumPadEnter)) return@onPreviewKeyEvent false
        if (it.type == KeyEventType.KeyDown && it.nativeKeyEvent.repeatCount == 0) pressed = true
        !pressed
    }.graphicsLayer { alpha = shown.value }.drawBehind {
        // A film goes on behind the player's.
        if (menu.upward) return@drawBehind
        val lit = Path().apply { menu.lit?.let { addRoundRect(RoundRect(it.topLeft.x, it.top, it.right, it.bottom, CornerRadius(26f))) } }
        lit.transform(Matrix().apply { scale(density / 2, density / 2) })
        clipPath(lit, ClipOp.Difference) { drawRect(Ink.page, alpha = 0.6f) }
    }) {
        Column(
            // As tall as it needs, but never past the foot of the screen: a film can have forty subtitles.
            Modifier.offset(x = (if (menu.fromRight) menu.x - menu.width else menu.x).px).fit(menu).width(menu.width.px)
                .background(Ink.control, RoundedCornerShape(28.px)).padding(12.px).keepsFocus().verticalScroll(rememberScrollState()),
            Arrangement.spacedBy(20.px),
        ) {
            for (group in menu.groups) Column {
                group.title?.let {
                    Box(Modifier.height(48.px).padding(horizontal = 24.px), Alignment.CenterStart) { Words(it, Type.Caption, weight = FontWeight.SemiBold, color = Ink.onArt) }
                }
                for (row in group.rows) {
                    var focused by remember { mutableStateOf(false) }
                    val ink = if (focused) Ink.onFocus else Color.White
                    Row(
                        (if (row === first) Modifier.focusRequester(start) else Modifier).press({ focused = it }) { onClose(); row.onPress() }
                            .background(if (focused) Ink.focus else Color.Transparent, RoundedCornerShape(16.px)).fillMaxWidth().height(62.px).padding(horizontal = 24.px),
                        Arrangement.spacedBy(16.px), Alignment.CenterVertically,
                    ) {
                        row.face?.let { Face(it, 40) }
                        row.icon?.let { Icon(it, 34, ink) }
                        Words(row.title, Type.Body, Modifier.weight(1f), color = ink)
                        if (row.checked) Icon(R.drawable.check, 32, ink, says = "Chosen")
                    }
                }
            }
        }
    }
    FocusOn(start, menu)
}

/** Where a button or a picture stands, in the design's pixels, for the menu it opens beside itself. */
class Spot(private val density: Float) {
    var place: LayoutCoordinates? = null
    val bounds: Rect get() = place?.takeIf { it.isAttached }?.boundsInRoot()?.let { Rect(it.topLeft / density * 2f, it.size / density * 2f) } ?: Rect.Zero
}

@Composable
fun rememberSpot(): Spot = LocalDensity.current.density.let { remember(it) { Spot(it) } }
fun Modifier.marks(spot: Spot): Modifier = onPlaced { spot.place = it }

/** Where the menu says, or as far from there as it takes to stay 60 clear of the screen's top and foot. */
private fun Modifier.fit(menu: Menu): Modifier = layout { measurable, constraints ->
    val (top, foot) = 60.px.roundToPx() to constraints.maxHeight - 60.px.roundToPx()
    val placed = measurable.measure(constraints.copy(minHeight = 0, maxHeight = foot - top))
    val wanted = menu.y.px.roundToPx() - if (menu.upward) placed.height else 0
    layout(placed.width, constraints.maxHeight) { placed.place(0, wanted.coerceIn(top, foot - placed.height)) }
}

// People

/** The faces' colours and which name gets which, as on the iPhone (TouchProfileFace): blue for the first person signed in here. */
private val faces = listOf(
    0xFF0091FF, 0xFFDB34F2, 0xFFFF375F, 0xFFFF4245, 0xFFFF9230, 0xFFFFD600, 0xFF30D158, 0xFF00DAC3, 0xFFFF9230, 0xFFB78A66, 0xFFDB34F2)

fun faceColor(name: String, owner: String?): Color {
    val key = name.trim().lowercase()
    val index = if (owner == null || owner.trim().lowercase() == key) 0 else {
        var hash = 2_166_136_261u
        for (byte in key.toByteArray()) hash = (hash xor byte.toUByte().toUInt()) * 16_777_619u
        1 + (hash % (faces.size - 1).toUInt()).toInt()
    }
    val hue = Color(faces[index])
    return Color(hue.red * 0.6f, hue.green * 0.6f, hue.blue * 0.6f)
}

/** A person: a colour of their own and two white eyes, never initials. */
@Composable
fun Face(name: String, size: Int, modifier: Modifier = Modifier, color: Color = faceColor(name, LocalOwner.current)) {
    Box(modifier.size(size.px).drawBehind {
        drawCircle(color)
        val (w, h, gap) = Triple(this.size.width * 0.12f, this.size.height * 0.275f, this.size.width * 0.1f)
        for (x in listOf(center.x - gap / 2 - w, center.x + gap / 2)) drawRoundRect(Color.White, Offset(x, center.y - h / 2), Size(w, h), CornerRadius(w / 2))
    })
}

// Pictures in a row

/** What a picture in a row shows. */
data class Tile(
    val key: String, val picture: String?, val name: String, val detail: String = "",
    /** At the line's other end: the time left, or Search's "Movie". */
    val trailing: String = "",
    val progress: Float? = null, val watched: Boolean = false,
    /** An episode after the one you're on. */
    val hidden: Boolean = false,
    /** Shown under the picture the remote is on. */
    val about: String? = null,
)

/** What is watched, white on a see-through track, never a colour. The black beneath keeps it on a bright picture. */
@Composable
fun ProgressBar(value: Float, modifier: Modifier = Modifier, height: Int = 6) {
    Box(modifier.height(height.px).drawBehind {
        val round = CornerRadius(size.height / 2)
        drawRoundRect(Color.Black.copy(alpha = 0.45f), cornerRadius = round)
        drawRoundRect(Color.White.copy(alpha = 0.3f), cornerRadius = round)
        drawRoundRect(Color.White, size = Size(max(size.height, size.width * value.coerceIn(0f, 1f)), size.height), cornerRadius = round)
    })
}

/** Watched: a white disc with a dark check. The app's one mark on a picture. */
@Composable
private fun WatchedMark(modifier: Modifier) {
    Box(modifier.drawBehind { drawCircle(Ink.onFocus, size.minDimension * 0.4f) }) { Icon(R.drawable.watched, 34, Color.White, says = "Watched") }
}

/** How far a lifted picture reaches past its place, its outline with it: the words above and below step aside by it. */
private fun reach(width: Int, height: Int): Float = height * (grown(width.toFloat()) - 1) / 2 + 8

/** A picture that can be opened, and two lines of words. `aside`: the remote is on another picture of the page, and this one steps back. */
@Composable
fun Card(tile: Tile, width: Int, height: Int, aside: Boolean, modifier: Modifier = Modifier, onFocus: () -> Unit = {}, onHold: ((Spot) -> Unit)? = null, onPress: () -> Unit) {
    var focused by remember { mutableStateOf(false) }
    // Its menu is open beside it, and has the remote.
    var held by remember { mutableStateOf(false) }
    val spot = rememberSpot()
    val lift = lifted(focused || held)
    val back = animateFloatAsState(if (aside) 0.5f else 0.2f, settle(), label = "aside")
    val wide = width > height
    Column(Modifier.width(width.px)) {
        Box(
            modifier.size(width.px, height.px).marks(spot)
                .graphicsLayer {
                    val scale = 1 + lift.value * (grown(width.toFloat()) - 1)
                    scaleX = scale
                    scaleY = scale
                }
                .drawWithContent {
                    drawContent()
                    // 6 thick and 4 away from the picture.
                    if (lift.value > 0) {
                        val out = 7.px.toPx()
                        drawRoundRect(Ink.focus, Offset(-out, -out), Size(size.width + 2 * out, size.height + 2 * out), CornerRadius(23.px.toPx()), Stroke(6.px.toPx()), alpha = lift.value)
                    }
                }
                .press({
                    focused = it
                    if (it) {
                        held = false
                        onFocus()
                    }
                }, onHold?.let { { held = true; it(spot) } }, onPress)
                .semantics { contentDescription = listOf(tile.name, tile.detail, tile.trailing).filter { it.isNotEmpty() }.joinToString(", ") }
                .clip(RoundedCornerShape(16.px))
                .background(Ink.control)
                .drawWithContent {
                    drawContent()
                    drawRect(Ink.page, alpha = back.value * (1 - lift.value))
                },
        ) {
            Picture(tile.picture, Modifier.fillMaxSize(), soft = tile.hidden)
            if (tile.hidden) Box(Modifier.fillMaxSize().background(Color.Black.copy(alpha = 0.3f)), Alignment.Center) { Icon(R.drawable.hidden, 48, Color.White, says = "Hidden until you get there") }
            tile.progress?.let { ProgressBar(it, Modifier.align(Alignment.BottomCenter).fillMaxWidth().padding(14.px)) }
            if (tile.watched) WatchedMark(Modifier.align(Alignment.TopEnd).padding(10.px))
        }
        Column(Modifier.padding(top = 16.px).graphicsLayer { translationY = lift.value * reach(width, height).px.toPx() }) {
            val quiet = aside && !focused && !held
            // The name the remote is on may run past its picture: it is the one being read.
            Words(tile.name, if (wide) Type.Body else Type.Caption, if (focused) Modifier.wrapContentWidth(Alignment.Start, unbounded = true) else Modifier,
                weight = FontWeight.SemiBold, color = if (focused) Color.White else if (quiet) Color(0xFFA3A3A3) else Ink.text)
            Row(Modifier.padding(top = 4.px), Arrangement.spacedBy(12.px)) {
                val color = if (focused) Color(0xFFC2C2C2) else if (quiet) Color(0xFF8A8A8A) else Ink.secondary
                Words(tile.detail, Type.Caption, Modifier.weight(1f), color = color)
                Words(tile.trailing, Type.Caption, color = color)
            }
            if (focused && tile.about != null) Words(tile.about, Type.Caption, Modifier.padding(top = 6.px), color = Color(0xFFC2C2C2), lines = 3)
        }
    }
}

/** The picture that has the remote next when the one it is on leaves the page, as something marked as watched does. */
class Heir(var on: Int) {
    val requester = FocusRequester()
    /** The one that takes its place. Told apart only when the pictures change, so that a move composes nothing. */
    var index = on
    var held = false
}

@Composable
fun heir(tiles: List<*>, start: Int = 0, inside: () -> Boolean): Heir {
    val heir = remember { Heir(start) }
    remember(tiles) {
        heir.index = heir.on.coerceIn(0, max(0, tiles.lastIndex))
        heir.held = inside()
    }
    LaunchedEffect(tiles) {
        if (!heir.held) return@LaunchedEffect
        withFrameNanos {}
        if (!inside() && tiles.isNotEmpty()) heir.requester.requestFocus()
    }
    return heir
}

/**
 * A row that runs off the right edge. Coming back to it, the remote is on the picture it left; the first time, on `start`. Other `contents`,
 * as another season's, begin anew.
 */
@Composable
fun Shelf(
    tiles: List<Tile>, width: Int, height: Int, aside: Boolean, modifier: Modifier = Modifier, start: Int = 0, contents: Any? = null, requester: FocusRequester? = null,
    heading: @Composable (away: Boolean) -> Unit, onFocus: () -> Unit = {}, onHold: ((Int, Spot) -> Unit)? = null, onPress: (Int) -> Unit,
) {
    var inside by remember { mutableStateOf(false) }
    val lift = lifted(inside)
    val density = LocalDensity.current
    val clear = remember(density) { with(density) { Clear(Edge.SIDE.px.toPx(), Edge.SIDE.px.toPx()) } }
    Column(modifier) {
        Box(Modifier.padding(start = Edge.SIDE.px, bottom = 24.px).height(45.px).graphicsLayer { translationY = -lift.value * reach(width, height).px.toPx() }, Alignment.CenterStart) {
            heading(aside && !inside)
        }
        key(contents) {
            val heir = heir(tiles, start) { inside }
            CompositionLocalProvider(LocalBringIntoViewSpec provides clear) {
                LazyRow(
                    Modifier.fillMaxWidth().keepsFocus(sideways).then(if (requester != null) Modifier.focusRequester(requester) else Modifier)
                        .onFocusChanged { inside = it.hasFocus }.focusRestorer(heir.requester),
                    rememberLazyListState(start), PaddingValues(horizontal = Edge.SIDE.px), horizontalArrangement = Arrangement.spacedBy(Edge.GAP.px),
                ) {
                    itemsIndexed(tiles, key = { _, tile -> tile.key }) { index, tile ->
                        Card(tile, width, height, aside, if (index == heir.index) Modifier.focusRequester(heir.requester) else Modifier, { heir.on = index; onFocus() }, onHold?.let { { spot -> it(index, spot) } }) { onPress(index) }
                    }
                }
            }
        }
    }
}

@Composable
fun Heading(name: String, away: Boolean) = Words(name, Type.Headline, weight = FontWeight.SemiBold, color = if (away) Ink.secondary else Ink.text)

/** A still's row is this tall with its name and two lines of words, a poster's by its own height. */
fun shelfHeight(height: Int): Int = 45 + 24 + height + 16 + 68

// The top of Home, of a film's page and of a show's

/**
 * One picture and the words in one place, so that opening a film moves nothing. `aside`: the remote is in the rows below.
 * `onName`: Home only. The remote can stand on the name, and a press opens the title's page. `below`: where Down goes from the buttons.
 */
@Composable
fun Hero(
    name: String, facts: String, about: String, picture: String?, aside: Boolean, onFocus: () -> Unit, rating: String? = null, score: Double? = null,
    onName: (() -> Unit)? = null, dots: Pair<Int, Int>? = null, below: FocusRequester? = null, bar: @Composable () -> Unit = {}, buttons: @Composable RowScope.() -> Unit,
) {
    val away = lifted(aside)
    Box(Modifier.fillMaxWidth().height(780.px)) {
        ShadedPicture(picture, Modifier.size(Shade.WIDTH.px, Shade.HEIGHT.px).graphicsLayer { alpha = 1 - away.value * 0.5f })
        Box(Modifier.fillMaxSize().graphicsLayer { alpha = 1 - away.value * 0.55f }) {
            Column(Modifier.height(596.px).padding(start = Edge.SIDE.px).onFocusChanged { if (it.hasFocus) onFocus() }, Arrangement.Bottom) {
                var lit by remember { mutableStateOf(false) }
                val lift = lifted(lit)
                Row(
                    Modifier.graphicsLayer {
                        val scale = 1 + lift.value * 0.06f
                        scaleX = scale
                        scaleY = scale
                        transformOrigin = TransformOrigin(0f, 0.5f)
                    }.then(if (onName != null) Modifier.press({ lit = it }, onPress = onName) else Modifier),
                    Arrangement.spacedBy(24.px), Alignment.CenterVertically,
                ) {
                    Words(name, Type.Title1, Modifier.widthIn(max = 760.px), weight = FontWeight.Bold, color = Color.White, lines = 2)
                    if (lit) Box(Modifier.size(60.px).background(Ink.focus, CircleShape), Alignment.Center) { Icon(R.drawable.chevron, 44, Ink.onFocus) }
                }
                Row(Modifier.padding(top = 14.px).graphicsLayer { alpha = 1 - lift.value * 0.25f }, Arrangement.spacedBy(22.px), Alignment.CenterVertically) {
                    Words(facts, Type.Body, color = Color.White, weight = FontWeight.SemiBold)
                    if (rating != null) Words(rating, Type.Small, Modifier.border(2.px, Ink.onArt, RoundedCornerShape(9.px)).padding(horizontal = 9.px, vertical = 3.px), weight = FontWeight.SemiBold, color = Ink.onArt)
                    if (score != null) Row(horizontalArrangement = Arrangement.spacedBy(6.px), verticalAlignment = Alignment.CenterVertically) {
                        Icon(R.drawable.star, 30, Ink.onArt, says = "Rated")
                        Words("%.1f".format(score), Type.Body, color = Ink.onArt)
                    }
                }
                if (about.isNotEmpty()) Words(about, Type.Body, Modifier.padding(top = 16.px).width(720.px).graphicsLayer { alpha = 1 - lift.value * 0.25f }, color = Ink.onArt, lines = 2)
                Row(Modifier.padding(top = 36.px).keepsFocus(sideways).then(if (below != null) Modifier.focusProperties { down = below } else Modifier), Arrangement.spacedBy(20.px), content = buttons)
            }
            Box(Modifier.offset(Edge.SIDE.px, 622.px)) { bar() }
            if (dots != null && dots.first > 1) Row(Modifier.fillMaxWidth().padding(end = Edge.SIDE.px).offset(y = 555.px), Arrangement.spacedBy(10.px, Alignment.End)) {
                repeat(dots.first) { Box(Modifier.size((if (it == dots.second) 40 else 10).px, 10.px).background(Color.White.copy(alpha = if (it == dots.second) 0.9f else 0.4f), CircleShape)) }
            }
        }
    }
}

/** One title's picture gives way to the next's. */
@Composable
private fun ShadedPicture(url: String?, modifier: Modifier) {
    androidx.compose.animation.Crossfade(url, modifier, tween(400), label = "spotlight") { shown ->
        val key = "shaded $shown"
        var image by remember(shown) { mutableStateOf(Pictures.ready(key)) }
        LaunchedEffect(shown) { if (image == null && shown != null) image = Pictures.load(shown, key, Shade::over) }
        val here = lifted(image != null)
        Box(Modifier.fillMaxSize().drawBehind {
            image?.let { drawImage(it, dstSize = androidx.compose.ui.unit.IntSize(size.width.roundToInt(), size.height.roundToInt()), alpha = here.value) }
        })
    }
}

/** A started title's bar under its buttons, as wide as a still. A show gives the episode's name. */
@Composable
fun WatchBar(value: Float, left: String?, episode: String? = null) {
    Row(Modifier.height(35.px), Arrangement.spacedBy(24.px), Alignment.CenterVertically) {
        ProgressBar(value, Modifier.width(392.px))
        if (episode != null) Words(episode, Type.Body, weight = FontWeight.SemiBold, color = Color.White)
        if (left != null) Words(left, Type.Body, color = Ink.onArt)
    }
}

// The line at the top

enum class Tab(val title: String) { Home("Home"), Library("Library"), Search("Search") }

/**
 * The tabs, and who is watching at the top right (owner, 2026-12-23). A tab opens on a press, not as the remote passes it: else going to
 * the face would open Library and Search on the way.
 */
@Composable
fun TopLine(selected: Tab, chosen: FocusRequester, person: String, face: FocusRequester, onTab: (Tab) -> Unit, onFace: () -> Unit, onFocus: (Boolean) -> Unit) {
    Box(Modifier.fillMaxWidth().padding(top = 46.px).height(68.px).keepsFocus(sideways).onFocusChanged { onFocus(it.hasFocus) }.focusRestorer(chosen).focusGroup()) {
        Row(Modifier.align(Alignment.Center).height(68.px).background(Color(0xFF212121), CircleShape).padding(6.px), Arrangement.spacedBy(4.px)) {
            for (tab in Tab.entries) {
                val on = tab == selected
                Control({ onTab(tab) }, if (on) Modifier.focusRequester(chosen) else Modifier, rest = Color.White.copy(alpha = if (on) 0.16f else 0f)) { ink ->
                    Box(Modifier.height(56.px).padding(horizontal = 32.px), Alignment.Center) {
                        val color = if (ink == Color.White && !on) Ink.onArt else ink
                        if (tab == Tab.Search) Icon(R.drawable.search, 36, color, says = tab.title) else Words(tab.title, Type.Body, color = color)
                    }
                }
            }
        }
        var focused by remember { mutableStateOf(false) }
        val lift = lifted(focused)
        Face(person, 64, Modifier.align(Alignment.CenterEnd).padding(end = Edge.SIDE.px).focusRequester(face)
            .drawBehind { if (lift.value > 0) drawCircle(Ink.focus, size.minDimension / 2 + 7.px.toPx(), style = Stroke(6.px.toPx()), alpha = lift.value) }
            .press({ focused = it }, onPress = onFace).semantics { contentDescription = person })
    }
}

// Waiting, and nothing to show

/** The app waits with this and no words (owner, 2026-12-23). */
@Composable
fun Spinner(modifier: Modifier = Modifier, size: Int = 56) {
    val turn by rememberInfiniteTransition(label = "waiting").animateFloat(0f, 360f, infiniteRepeatable(tween(900, easing = androidx.compose.animation.core.LinearEasing)), label = "turn")
    Box(modifier.size(size.px).drawBehind {
        val line = Stroke(this.size.width * 0.11f, cap = StrokeCap.Round)
        val inset = line.width / 2
        drawArc(Color.White.copy(alpha = 0.75f), turn, 260f, false, Offset(inset, inset), Size(this.size.width - line.width, this.size.height - line.width), style = line)
    })
}

/** What is wrong and what to do about it, in the middle of the page. */
@Composable
fun Notice(title: String, words: String, action: String? = null, requester: FocusRequester = remember { FocusRequester() }, onAction: () -> Unit = {}) {
    Column(Modifier.fillMaxSize(), Arrangement.Center, Alignment.CenterHorizontally) {
        Words(title, Type.Title3, weight = FontWeight.Bold)
        Words(words, Type.Callout, Modifier.padding(top = 14.px).width(900.px), color = Ink.onArt, lines = 3, align = androidx.compose.ui.text.style.TextAlign.Center)
        if (action != null) {
            Spacer(Modifier.height(40.px))
            Button(action, Modifier.focusRequester(requester), main = true, onPress = onAction)
            FocusOn(requester, action)
        }
    }
}
