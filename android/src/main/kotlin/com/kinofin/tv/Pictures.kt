package com.kinofin.tv

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.Shader
import android.net.http.HttpResponseCache
import android.util.LruCache
import androidx.compose.foundation.layout.Box
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.LayoutDirection
import java.io.File
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import kotlin.math.max
import kotlin.math.roundToInt
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** Pictures from the server: in memory for the screens you go back and forth between, on disk through the system's own HTTP cache. */
object Pictures {
    private val memory = object : LruCache<String, ImageBitmap>((Runtime.getRuntime().maxMemory() / 5).toInt()) {
        override fun sizeOf(key: String, value: ImageBitmap) = value.width * value.height * 4
    }
    // A row asks for its pictures at once; more than this and a stick spends its time switching between them.
    private val io = Dispatchers.IO.limitedParallelism(6)

    /** The system's cache takes everything the app loads, films and the sign-in in their addresses too: only pictures ask for it. */
    fun keepOnDisk(folder: File) {
        runCatching { HttpResponseCache.install(File(folder, "pictures"), 100L * 1024 * 1024) }
        URL("http://localhost").openConnection().defaultUseCaches = false
    }

    fun ready(key: String): ImageBitmap? = memory[key]

    /** `made`: what to make of the picture once, away from the screen, kept in its place. */
    suspend fun load(url: String, key: String = url, made: (Bitmap) -> Bitmap = { it }): ImageBitmap? = memory[key] ?: withContext(io) {
        val bitmap = try {
            val connection = URL(url).openConnection() as HttpURLConnection
            connection.useCaches = true
            connection.connectTimeout = 10_000
            connection.readTimeout = 20_000
            connection.inputStream.use(BitmapFactory::decodeStream)
        } catch (e: IOException) {
            null
        } ?: return@withContext null
        val kept = made(bitmap)
        if (kept !== bitmap) bitmap.recycle()
        kept.asImageBitmap().also {
            it.prepareToDraw()
            memory.put(key, it)
        }
    }
}

/** A picture that fills its place, cut at the sides or the foot. It fades in unless it was already here. */
@Composable
fun Picture(url: String?, modifier: Modifier = Modifier, alignment: Alignment = Alignment.Center, soft: Boolean = false) {
    val here = url?.let(Pictures::ready)
    val image by produceState(here, url) { value = here ?: url?.let { Pictures.load(it, made = if (soft) ::softened else { picture -> picture }) } }
    val shown = lifted(image != null)
    Box(modifier.drawBehind {
        val picture = image ?: return@drawBehind
        val scale = max(size.width / picture.width, size.height / picture.height)
        val cut = IntSize((size.width / scale).roundToInt().coerceAtMost(picture.width), (size.height / scale).roundToInt().coerceAtMost(picture.height))
        drawImage(picture, alignment.align(cut, IntSize(picture.width, picture.height), LayoutDirection.Ltr), cut,
            dstSize = IntSize(size.width.roundToInt(), size.height.roundToInt()), alpha = if (here != null) 1f else shown.value, filterQuality = FilterQuality.Low)
    })
}

/** A picture a few pixels wide, doubled until its pixels no longer show: a blur that costs nothing while it is drawn. */
private fun softened(small: Bitmap): Bitmap = (1..4).fold(small) { it, _ -> Bitmap.createScaledBitmap(it, it.width * 2, it.height * 2, true) }

/**
 * A title's large picture with the page's shade already on it: dark under the words at the left, and running back into the page at the
 * foot. Made once per picture, so that a stick draws one picture a frame and not one with three gradients over it.
 */
object Shade {
    const val WIDTH = 1920
    const val HEIGHT = 780
    /** Every picture starts here: one with its subject in the middle then stands clear of the words. */
    private const val EDGE = 300f
    private const val PAGE = 0xFF0F0F10.toInt()

    fun over(picture: Bitmap): Bitmap {
        val made = Bitmap.createBitmap(WIDTH, HEIGHT, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(made)
        canvas.drawColor(PAGE)
        // 2112 wide at 16:9 and cut to 884 high, its middle kept; the right edge and the foot run off.
        val scale = max(2112f / picture.width, 884f / picture.height)
        val (w, h) = 2112 / scale to 884 / scale
        val (x, y) = (picture.width - w) / 2 to (picture.height - h) / 2
        canvas.drawBitmap(picture, Rect(x.toInt(), y.toInt(), (x + w).toInt(), (y + h).toInt()), RectF(EDGE, 0f, EDGE + 2112, 884f), Paint(Paint.FILTER_BITMAP_FLAG))
        val bright = bright(picture)
        fun shade(fromX: Float, fromY: Float, toX: Float, toY: Float, strength: Float = 1f) {
            val steps = 17
            val colors = IntArray(steps) { step ->
                val t = step / (steps - 1f)
                // Eased at both ends, so that neither shows as a line.
                val alpha = strength * (1 - t * t * (3 - 2 * t))
                (alpha * 255).roundToInt() shl 24 or (PAGE and 0xFFFFFF)
            }
            canvas.drawRect(0f, 0f, WIDTH.toFloat(), HEIGHT.toFloat(), Paint().apply {
                shader = LinearGradient(fromX, fromY, toX, toY, colors, null, Shader.TileMode.CLAMP)
                isDither = true
            })
        }
        shade(0f, 0f, WIDTH * 0.58f, 0f, 0.72f)
        shade(EDGE, 0f, EDGE + WIDTH * if (bright) 0.58f else 0.24f, 0f)
        shade(0f, HEIGHT.toFloat(), 0f, HEIGHT * if (bright) 0.2f else 0.5f)
        return made
    }

    /** Bright behind the words: the page then reaches further into the picture, so that the longest line can still be read. */
    private fun bright(picture: Bitmap): Boolean {
        val small = Bitmap.createScaledBitmap(picture, 32, 18, true)
        var light = 0f
        for (x in 0 until 14) for (y in 4 until 16) {
            val c = small.getPixel(x, y)
            light += 0.299f * (c shr 16 and 255) + 0.587f * (c shr 8 and 255) + 0.114f * (c and 255)
        }
        return light / (14 * 12) > 110
    }
}
