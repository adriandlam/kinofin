package com.kinofin.tv

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.withStarted
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

private class Server(val client: Jellyfin, val info: PublicInfo, val quickConnect: Boolean) {
    /** What the open lock says on the iPhone and the Mac, where it matters: away from home. */
    val warning = "Not encrypted: others can read your sign-in.".takeIf { exposed(client.base) }
}

/** The server's address, then a code to approve on a phone, or a name and password. */
@Composable
fun SignIn(app: App) {
    var server by remember { mutableStateOf<Server?>(null) }
    var typing by remember { mutableStateOf(false) }
    var address by remember { mutableStateOf("") }
    val found = server
    BackHandler(app.adding || found != null) {
        when {
            typing && found?.quickConnect == true -> typing = false
            found != null -> { server = null; typing = false }
            else -> app.adding = false
        }
    }
    fun done(signed: SignedIn) {
        val (client, info) = found?.let { it.client to it.info } ?: return
        app.signedIn(Account(client.base, info.id, info.serverName, signed.user.id, signed.user.name, signed.accessToken))
    }
    when {
        found == null -> Address(app, address, { address = it }) { server = it; typing = !it.quickConnect }
        typing -> Password(found, ::done)
        else -> Code(found, onType = { typing = true }, onOther = { server = null }, ::done)
    }
}

@Composable
private fun Address(app: App, typed: String, onType: (String) -> Unit, onFound: (Server) -> Unit) {
    val work = rememberCoroutineScope()
    var asking by remember { mutableStateOf(false) }
    var problem by remember { mutableStateOf<String?>(null) }
    val field = remember { FocusRequester() }
    fun look() {
        if (asking || typed.isBlank()) return
        problem = null
        asking = true
        work.launch {
            // Said once every address has been asked: each can take ten seconds, and the next one may answer.
            var wrong: String? = "Can’t find a server at “${typed.trim()}”. Check the address."
            val left = addresses(typed).toMutableList()
            while (left.isNotEmpty()) {
                val base = left.removeAt(0)
                val client = Jellyfin(base, app.device)
                try {
                    val info = client.publicInfo()
                    if (old(info.version)) { wrong = "This server runs Jellyfin ${info.version}. Kinofin needs 10.10 or later."; break }
                    onFound(Server(client, info, runCatching { client.quickConnectEnabled() }.getOrDefault(false)))
                    wrong = null
                    break
                } catch (e: Failure.NotJellyfin) {
                    wrong = "There’s no Jellyfin server at “${typed.trim()}”."
                    break
                } catch (e: Failure.Moved) {
                    secured(base, e.to)?.let { left.add(0, it) }
                } catch (e: Failure) {
                    // The next one may answer.
                }
            }
            problem = wrong
            asking = false
        }
    }
    Form("Add Server", "The address of your Jellyfin server.", problem, asking, "Continue", ::look) {
        Field(typed, onType, "jellyfin.example.com", Modifier.focusRequester(field), KeyboardType.Uri, ImeAction.Go, ::look)
    }
    FocusOn(field, Unit)
}

/** Media segments, which the app asks for, came with 10.10. */
private fun old(version: String): Boolean {
    val (major, minor) = version.split(".").map { it.toIntOrNull() ?: 0 }.let { (it.getOrElse(0) { 0 }) to (it.getOrElse(1) { 0 }) }
    return major < 10 || major == 10 && minor < 10
}

@Composable
private fun Password(server: Server, onDone: (SignedIn) -> Unit) {
    val work = rememberCoroutineScope()
    var name by remember { mutableStateOf("") }
    var password by remember { mutableStateOf("") }
    var asking by remember { mutableStateOf(false) }
    var problem by remember { mutableStateOf<String?>(null) }
    val (first, second) = remember { FocusRequester() to FocusRequester() }
    fun signIn() {
        if (asking || name.isBlank()) return
        problem = null
        asking = true
        work.launch {
            try {
                onDone(server.client.signIn(name.trim(), password))
            } catch (e: Failure.SignedOut) {
                problem = "The username or password is wrong."
            } catch (e: Failure) {
                problem = "Can’t reach ${server.info.serverName}. Try again."
            }
            asking = false
        }
    }
    Form("Sign In to ${server.info.serverName}", null, problem ?: server.warning, asking, "Sign In", ::signIn) {
        Field(name, { name = it }, "Username", Modifier.focusRequester(first), KeyboardType.Text, ImeAction.Next) { second.requestFocus() }
        Field(password, { password = it }, "Password", Modifier.focusRequester(second), KeyboardType.Password, ImeAction.Go, ::signIn)
    }
    FocusOn(first, Unit)
}

/** Nothing is typed on the TV: the code is approved on a phone or a computer, and the TV goes on by itself. */
@Composable
private fun Code(server: Server, onType: () -> Unit, onOther: () -> Unit, onDone: (SignedIn) -> Unit) {
    var code by remember { mutableStateOf<String?>(null) }
    val other = remember { FocusRequester() }
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    LaunchedEffect(server) {
        // A code lives ten minutes on the server. The next one is asked for once somebody is there to see it: behind another app the TV
        // went on for as long as it ran. A code that was shown is followed there too, for its approval can come while the TV sleeps.
        onDone(Loaded {
            try {
                val asked = server.client.quickConnect()
                code = asked.code
                while (!server.client.quickConnectApproved(asked.secret)) delay(2_000)
                server.client.signIn(asked.secret)
            } catch (e: Failure.SignedOut) {
                // Quick Connect is switched off: nobody was signed in here. Taken for that, no code came again once it was back on.
                throw Failure.Server(401)
            }
        }.insist({ lifecycle.withStarted {} }) { if (it != null) code = null })
    }
    Column(Modifier.fillMaxSize(), Arrangement.Center, Alignment.CenterHorizontally) {
        Words("Sign In to ${server.info.serverName}", Type.Title2, weight = FontWeight.Bold)
        Words("In Jellyfin on your phone or computer, open your profile, choose Quick Connect and enter this code.", Type.Callout, Modifier.padding(top = 16.px).width(860.px), color = Ink.onArt, lines = 2, align = TextAlign.Center)
        Box(Modifier.padding(top = 44.px).height(112.px), Alignment.Center) {
            val shown = code
            if (shown == null) Spinner() else BasicCode("${shown.take(3)} ${shown.drop(3)}")
        }
        Row(Modifier.padding(top = 28.px).height(40.px), Arrangement.spacedBy(18.px), Alignment.CenterVertically) {
            Spinner(size = 32)
            Words("Waiting for Approval", Type.Body, color = Ink.secondary)
        }
        Row(Modifier.padding(top = 72.px).keepsFocus(sideways), Arrangement.spacedBy(20.px)) {
            Button("Use a Password", onPress = onType)
            Button("Choose Another Server", Modifier.focusRequester(other), onPress = onOther)
        }
        server.warning?.let { Warning(it) }
    }
    FocusOn(other, Unit)
}

@Composable
private fun Warning(words: String) = Words(words, Type.Callout, Modifier.padding(top = 24.px).width(900.px), color = Color(0xFFFFB340), lines = 2, align = TextAlign.Center)

@Composable
private fun BasicCode(code: String) = Words(code, Type.Title1, Modifier.semantics { contentDescription = code.toList().joinToString(" ") }, weight = FontWeight.Bold, color = Color.White, even = true)

@Composable
private fun Form(title: String, words: String?, problem: String?, asking: Boolean, action: String, onAction: () -> Unit, fields: @Composable () -> Unit) {
    // Above the middle: the TV's own keyboard comes up over the lower half.
    Column(Modifier.fillMaxSize().padding(top = 170.px), horizontalAlignment = Alignment.CenterHorizontally) {
        Words(title, Type.Title2, weight = FontWeight.Bold)
        if (words != null) Words(words, Type.Callout, Modifier.padding(top = 14.px), color = Ink.onArt)
        Column(Modifier.padding(top = 44.px), Arrangement.spacedBy(20.px)) { fields() }
        Row(Modifier.padding(top = 32.px).height(72.px), Arrangement.spacedBy(24.px), Alignment.CenterVertically) {
            if (asking) Spinner() else Button(action, main = true, onPress = onAction)
        }
        if (problem != null) Warning(problem)
    }
}

/** One line to type in. The TV's keyboard comes up as soon as the remote is on it. */
@Composable
private fun Field(value: String, onChange: (String) -> Unit, says: String, modifier: Modifier, keyboard: KeyboardType, action: ImeAction, onAction: () -> Unit) {
    var focused by remember { mutableStateOf(false) }
    BasicTextField(value, onChange, modifier.width(760.px).semantics { contentDescription = says }.onFocusChanged { focused = it.isFocused }, singleLine = true,
        textStyle = TextStyle(Color.White, (Type.Callout.size / 2f).sp), cursorBrush = SolidColor(Color.White),
        keyboardOptions = KeyboardOptions(keyboardType = keyboard, imeAction = action, autoCorrectEnabled = false), keyboardActions = KeyboardActions { onAction() },
        visualTransformation = if (keyboard == KeyboardType.Password) PasswordVisualTransformation() else VisualTransformation.None) { inner ->
        Box(Modifier.height(84.px).background(Ink.control, CircleShape).border((if (focused) 6 else 0).px, if (focused) Ink.focus else Color.Transparent, CircleShape).padding(horizontal = 42.px), Alignment.CenterStart) {
            if (value.isEmpty()) Words(says, Type.Callout, Modifier.clearAndSetSemantics {}, color = Ink.secondary)
            inner()
        }
    }
}
