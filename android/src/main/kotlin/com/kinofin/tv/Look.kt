package com.kinofin.tv

import androidx.annotation.DrawableRes
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.TweenSpec
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Image
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.gestures.BringIntoViewSpec
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.text.BasicText
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.State
import androidx.compose.runtime.remember
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

// Kinofin on TV: colour, type, icons and what the remote does to them. The design was drawn at 1920 by 1080, and every number here is
// one of its pixels. A TV's screen is 960 dp wide whatever it shows, so two of them are one dp.

val Number.px: Dp get() = (toFloat() / 2).dp

object Ink {
    /** Behind everything: near-black, so the pictures carry the colour. */
    val page = Color(0xFF0F0F10)
    val text = Color(0xFFE0E0E0)
    val secondary = Color(0xFF999999)
    val onArt = Color(0xB8FFFFFF)
    /** White means one thing here: the remote is on it. */
    val focus = Color(0xFFF5F5F7)
    val onFocus = Color(0xFF1D1D1F)
    /** A button at rest, and the one main action, a step brighter. Solid: nothing blurs on a stick, so see-through ones are a mess. */
    val control = Color(0xFF2B2B2B)
    val main = Color(0xFF4F4F4F)
    val heart = Color(0xFFFF375F)
}

object Edge {
    /** From the sides at rest, so a lifted picture still ends 96 from the edge: a TV can cut its edges off. */
    const val SIDE = 116
    const val GAP = 40
    const val WIDTH = 1920 - 2 * SIDE
}

// Type

/** SF Pro may not leave Apple's platforms. Four fixed weights, not one variable file: Android 7, on older sticks, can't vary one. */
private val inter = FontFamily(
    Font(R.font.inter_regular, FontWeight.Normal), Font(R.font.inter_medium, FontWeight.Medium),
    Font(R.font.inter_semibold, FontWeight.SemiBold), Font(R.font.inter_bold, FontWeight.Bold))

/** tvOS's text styles. Nothing on a TV is smaller than 23. */
enum class Type(val size: Int) { Title1(76), Title2(57), Title3(48), Headline(38), Callout(31), Body(29), Caption(25), Small(23) }

@Composable
fun Words(
    text: String, type: Type, modifier: Modifier = Modifier, weight: FontWeight = FontWeight.Medium, color: Color = Ink.text,
    lines: Int = 1, align: TextAlign = TextAlign.Start, even: Boolean = false,
) {
    BasicText(text, modifier, maxLines = lines, overflow = TextOverflow.Ellipsis, style = TextStyle(
        color = color, fontFamily = inter, fontWeight = weight, fontSize = (type.size / 2f).sp, textAlign = align,
        lineHeight = (type.size * (if (lines > 1) 1.4f else 1.2f) / 2).sp,
        // Digits of one width, for a time that counts.
        fontFeatureSettings = if (even) "tnum" else null))
}

/** A Material symbol. `size` is the type it stands beside, or its own height alone in a circle. */
@Composable
fun Icon(@DrawableRes icon: Int, size: Int, color: Color, modifier: Modifier = Modifier, says: String? = null) {
    Image(painterResource(icon), says, modifier.size(size.px), colorFilter = ColorFilter.tint(color))
}

// Focus

/** The app's ease-out (MotionTiming): quick to answer, then it settles. */
val easeOut = CubicBezierEasing(0.23f, 1f, 0.32f, 1f)
fun <T> settle(ms: Int = 200): TweenSpec<T> = tween(ms, easing = easeOut)

/** 0 at rest, 1 with the remote on it. Read it while drawing, so that a move composes nothing. */
@Composable
fun lifted(focused: Boolean): State<Float> = animateFloatAsState(if (focused) 1f else 0f, settle(), label = "lift")

/** 0 when it first comes, then 1: a page or a menu fades in over what was there. */
@Composable
fun appears(ms: Int): State<Float> {
    val shown = remember { Animatable(0f) }
    LaunchedEffect(Unit) { shown.animateTo(1f, settle(ms)) }
    return shown.asState()
}

/** What the remote was on last, of all there is on one screen. The screen gives it back once nothing lies over it. */
class Last {
    var requester: FocusRequester? = null
    var counts = true
}
val LocalLast = staticCompositionLocalOf { Last() }

/** Pressed with Select, and held for its menu. */
@Composable
fun Modifier.press(onFocus: (Boolean) -> Unit, onHold: (() -> Unit)? = null, onPress: () -> Unit): Modifier {
    val (own, last) = remember { FocusRequester() } to LocalLast.current
    return focusRequester(own).onFocusChanged {
        if (it.isFocused && last.counts) last.requester = own
        onFocus(it.isFocused)
    }.combinedClickable(interactionSource = null, indication = null, onLongClick = onHold, onClick = onPress)
}

/** A row or a grid moves only as far as it must for the picture the remote is on to stand `before` and `after` clear of its ends. */
class Clear(private val before: Float, private val after: Float) : BringIntoViewSpec {
    override fun calculateScrollDistance(offset: Float, size: Float, containerSize: Float): Float = when {
        offset < before -> offset - before
        offset + size > containerSize - after -> offset + size - (containerSize - after)
        else -> 0f
    }
}
