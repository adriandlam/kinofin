package com.kinofin.tv

import android.content.Context
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.compose.foundation.background
import androidx.compose.foundation.focusGroup
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.State
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.InputMode
import androidx.compose.ui.platform.LocalInputModeManager
import java.io.File
import java.security.KeyStore
import java.util.UUID
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.serialization.Serializable

/** The first person signed in on this TV: their face is the blue one. */
val LocalOwner = staticCompositionLocalOf<String?> { null }

/** A person on a server. */
@Serializable data class Account(val base: String, val server: String, val serverName: String, val user: String, val name: String, val token: String) {
    val id get() = "$server/$user"
}

/**
 * The people signed in on this TV, sealed with a key that never leaves the Android Keystore: tokens are kept nowhere else (AGENTS.md).
 * A box whose keystore is broken keeps nobody, and asks again at the next launch.
 */
private class Accounts(context: Context) {
    private val store = context.getSharedPreferences("accounts", Context.MODE_PRIVATE)

    fun load(): List<Account> = runCatching {
        val sealed = Base64.decode(store.getString(KEY, null) ?: return emptyList(), Base64.NO_WRAP)
        val cipher = Cipher.getInstance(CIPHER).apply { init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, sealed, 0, IV)) }
        json.decodeFromString<List<Account>>(String(cipher.doFinal(sealed, IV, sealed.size - IV)))
    }.getOrDefault(emptyList())

    fun save(accounts: List<Account>) {
        runCatching {
            val cipher = Cipher.getInstance(CIPHER).apply { init(Cipher.ENCRYPT_MODE, key()) }
            val sealed = cipher.iv + cipher.doFinal(json.encodeToString(accounts).toByteArray())
            store.edit().putString(KEY, Base64.encodeToString(sealed, Base64.NO_WRAP)).apply()
        }.onFailure { store.edit().remove(KEY).apply() }
    }

    private fun key(): SecretKey {
        val keys = KeyStore.getInstance(STORE).apply { load(null) }
        (keys.getKey(KEY, null) as? SecretKey)?.let { return it }
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, STORE).apply {
            init(KeyGenParameterSpec.Builder(KEY, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build())
        }.generateKey()
    }

    private companion object {
        const val STORE = "AndroidKeyStore"
        const val CIPHER = "AES/GCM/NoPadding"
        const val KEY = "accounts"
        /** Android's GCM always starts with 12 bytes of its own choosing. */
        const val IV = 12
    }
}

/** A screen over the tabs. */
sealed interface Place {
    val id: String

    data class Title(val item: Item) : Place { override val id get() = "title ${item.id}" }
    data class Player(val item: Item, val fromStart: Boolean) : Place { override val id get() = "player ${item.id}" }
}

class App(context: Context) {
    private val settings = context.getSharedPreferences("settings", Context.MODE_PRIVATE)
    private val accounts = Accounts(context)
    val homes = LastHome(File(context.cacheDir, "home")) { id -> people.any { it.id == id } }
    val device = Device(
        id = settings.getString("device", null) ?: UUID.randomUUID().toString().also { settings.edit().putString("device", it).apply() },
        name = Settings.Global.getString(context.contentResolver, "device_name") ?: Build.MODEL ?: "TV",
        pixels = context.resources.displayMetrics.density / 2)

    var people by mutableStateOf(accounts.load())
        private set
    var current by mutableStateOf(people.firstOrNull { it.id == settings.getString("person", null) } ?: people.firstOrNull())
        private set
    /** Signing someone in over whoever is here. */
    var adding by mutableStateOf(false)
    var menu by mutableStateOf<Menu?>(null)
    val places = mutableStateListOf<Place>()
    /** Episodes taken out of Continue Watching: with its place forgotten, the server offers one again as the show's next. */
    var removed: Set<String> = settings.getStringSet("removed", null).orEmpty()
        private set
    /** Goes up when something was watched or marked, and the pages ask the server again. */
    var changes by mutableIntStateOf(0)
        private set
    /** Outlives any screen: the last word on where a film was left is sent after its player is gone. */
    val work = CoroutineScope(SupervisorJob() + Dispatchers.Main)

    fun client(person: Account) = Jellyfin(person.base, device, person.token, person.user, person.server)

    fun signedIn(person: Account) {
        people = people.filter { it.id != person.id } + person
        accounts.save(people)
        adding = false
        change(person)
    }

    fun change(person: Account?) {
        places.clear()
        current = person
        settings.edit().putString("person", person?.id).apply()
    }

    fun signOut(person: Account) {
        work.launch { runCatching { client(person).signOut() } }
        people = people.filter { it.id != person.id }
        accounts.save(people)
        work.launch { homes.forget(person.id) }
        if (current?.id == person.id) change(people.firstOrNull())
    }

    /** The server ended this sign-in: whoever pressed Sign In is asked who they are, and not shown the next person's Home. */
    fun signInAgain() {
        signOut(current ?: return)
        adding = current != null
    }

    fun open(place: Place) { if (places.lastOrNull() != place) places.add(place) }
    fun back() { places.removeLastOrNull() }
    fun changed() { changes++ }

    fun remove(item: Item, client: Jellyfin) {
        removed = removed + item.id
        settings.edit().putStringSet("removed", removed).apply()
        mark { client.forgetPlace(item.id) }
    }

    /** Sends what was marked, then has the pages ask again, whether or not it arrived: they show what the server has. */
    fun mark(send: suspend () -> Unit) {
        work.launch {
            runCatching { send() }
            changed()
        }
    }
}

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        Pictures.keepOnDisk(cacheDir)
        val app = App(applicationContext)
        setContent { Root(app) }
    }
}

@Composable
fun Root(app: App) {
    // A pointer, or a box that starts as if it had a touchscreen, would leave nothing for the remote to be on.
    val input = LocalInputModeManager.current
    LaunchedEffect(input.inputMode) { input.requestInputMode(InputMode.Keyboard) }
    CompositionLocalProvider(LocalOwner provides app.people.firstOrNull()?.name) {
        Box(Modifier.fillMaxSize().background(Ink.page)) {
            val person = app.current
            if (person == null || app.adding) {
                SignIn(app)
            } else key(person.id) {
                val client = remember { app.client(person) }
                // A page fades in over the one before it, which is drawn until then.
                var opened by remember { mutableIntStateOf(0) }
                Layer(top = app.places.isEmpty() && app.menu == null, seen = opened == 0 || app.places.isEmpty()) { Main(app, client, person) }
                for ((index, place) in app.places.withIndex()) key(place.id) {
                    val last = index == app.places.lastIndex
                    val shown = appears(200)
                    LaunchedEffect(shown.value == 1f, app.places.size) { opened = if (shown.value == 1f) app.places.size else index }
                    Layer(top = last && app.menu == null, seen = last || opened <= index + 1, shown) {
                        BackHandler(onBack = app::back)
                        when (place) {
                            is Place.Title -> TitlePage(app, client, place.item)
                            is Place.Player -> Player(app, client, place.item, place.fromStart)
                        }
                    }
                }
                app.menu?.let { ShortMenu(it) { app.menu = null } }
            }
        }
    }
}

/**
 * One screen of several. Under another it keeps its place, isn't drawn unless a menu lies over it, and once it is on top again the
 * remote is where it was.
 */
@Composable
private fun Layer(top: Boolean, seen: Boolean, shown: State<Float>? = null, content: @Composable () -> Unit) {
    val (inside, last) = remember { FocusRequester() to Last() }
    var here by remember { mutableStateOf(false) }
    LaunchedEffect(top) {
        // A menu that closes leaves nothing with the focus, and Android gives it to the first thing it finds: that doesn't count.
        val uncovered = top && !last.counts
        last.counts = top
        if (uncovered) last.requester?.requestFocus()
    }
    LaunchedEffect(top, here) {
        if (!top || here) return@LaunchedEffect
        // What the remote was on is gone, or the page has only just come: the page itself chooses first.
        delay(60)
        if (!here) inside.requestFocus()
    }
    Box(Modifier.fillMaxSize().graphicsLayer { alpha = shown?.value ?: 1f }.then(if (seen) Modifier else Modifier.drawWithContent {}).background(Ink.page).keepsFocus()) {
        Box(Modifier.fillMaxSize().onFocusChanged { here = it.hasFocus }.focusRequester(inside).focusGroup()) {
            CompositionLocalProvider(LocalLast provides last, content = content)
        }
    }
}
