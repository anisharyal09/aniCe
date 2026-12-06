// SPDX-License-Identifier: GPL-3.0-or-later
// Presents phone-side typing with the normal Android keyboard and explicit BLE session controls.
package io.github.anisharyal09.anice.features.phoneinput
import io.github.anisharyal09.anice.infrastructure.connections.displayName

import android.content.Context
import android.content.Context.INPUT_METHOD_SERVICE
import android.graphics.Color
import android.graphics.Typeface
import android.os.SystemClock
import android.text.InputType
import android.view.Gravity
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.changedToUp
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.platform.LocalViewConfiguration
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import io.github.anisharyal09.anice.features.session.SessionViewModel
import io.github.anisharyal09.anice.infrastructure.connections.ConnectionState
import io.github.anisharyal09.anice.infrastructure.identity.DeviceIdentity
import io.github.anisharyal09.anice.infrastructure.pairing.PeerTrustRecord
import kotlinx.coroutines.withTimeoutOrNull
import kotlin.math.roundToInt

@Composable
fun PhoneInputView(
    owner: PhoneInputController,
    session: SessionViewModel,
    peers: List<PeerTrustRecord>,
    onOpenDevice: (DeviceIdentity?) -> Unit,
    modifier: Modifier = Modifier,
) {
    val context = LocalContext.current
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val keyboard = LocalSoftwareKeyboardController.current
    val textSync = remember { PhoneInputTextSync() }
    val inputTextColor = MaterialTheme.colorScheme.onSurface.toArgb()
    val inputHintColor = MaterialTheme.colorScheme.onSurfaceVariant.toArgb()
    var editor by remember { mutableStateOf<PhoneInputEditor?>(null) }
    var fullScreenEditor by remember { mutableStateOf<PhoneInputEditor?>(null) }
    var localStatus by remember { mutableStateOf("") }
    val typingPreferences = remember(context) { context.getSharedPreferences("phone_input", Context.MODE_PRIVATE) }
    var liveTyping by remember(typingPreferences) { mutableStateOf(typingPreferences.getBoolean("live_typing", false)) }
    var fullTrackpad by remember { mutableStateOf(false) }
    var openKeyboardAfterStart by remember { mutableStateOf(false) }
    var previouslyActive by remember { mutableStateOf(false) }
    var hasEditorText by remember { mutableStateOf(false) }

    val connectedPeer = session.selected?.takeIf {
        session.state == ConnectionState.SECURED && it.platform == "macos" && owner.connected(it)
    }
    val pairedMac = connectedPeer ?: session.selected?.takeIf { it.platform == "macos" }
        ?: peers.firstOrNull { it.peer.platform == "macos" }?.peer
    val compatible = connectedPeer?.let(owner::compatible) == true

    fun setEditorTextSilently(field: PhoneInputEditor, value: String, selectionEnd: Boolean = true) {
        field.setTextSilently(value, selectionEnd)
    }

    fun clearTypedBuffer() {
        listOfNotNull(editor, fullScreenEditor).distinct().forEach { field ->
            field.resetForwardedKeys()
            setEditorTextSilently(field, "", selectionEnd = false)
        }
        hasEditorText = false
        textSync.reset()
    }

    fun clearEditor() {
        listOfNotNull(editor, fullScreenEditor).distinct().forEach { field ->
            field.onEditorSnapshot = null
            field.onRawTextChanged = null
            field.onKeyTransition = null
            field.resetForwardedKeys()
            field.text.clear()
            field.clearFocus()
        }
        hasEditorText = false
        textSync.reset()
    }

    LaunchedEffect(owner.state, connectedPeer?.deviceId, connectedPeer?.fingerprint) {
        if (owner.active && connectedPeer != null) {
            localStatus = ""
            clearTypedBuffer()
            (if (fullTrackpad) fullScreenEditor else editor)?.let { field ->
                if (openKeyboardAfterStart) {
                    openKeyboardAfterStart = false
                    field.requestFocus()
                    field.post {
                        (context.getSystemService(INPUT_METHOD_SERVICE) as? InputMethodManager)
                            ?.showSoftInput(field, InputMethodManager.SHOW_IMPLICIT)
                    }
                }
            }
        } else if (owner.active) {
            openKeyboardAfterStart = false
            owner.stop()
        } else if (previouslyActive) {
            keyboard?.hide()
            clearEditor()
        }
        if (owner.state == PhoneInputState.IDLE) openKeyboardAfterStart = false
        previouslyActive = owner.active
    }

    DisposableEffect(lifecycle, owner, textSync) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_PAUSE) {
                owner.stop()
                keyboard?.hide()
                clearEditor()
            }
        }
        lifecycle.addObserver(observer)
        onDispose {
            lifecycle.removeObserver(observer)
            owner.stop()
            clearEditor()
        }
    }

    DisposableEffect(fullTrackpad) {
        onDispose {
            if (fullTrackpad) {
                fullScreenEditor?.let { field ->
                    field.onRawTextChanged = null
                    field.onEditorSnapshot = null
                    field.onKeyTransition = null
                    field.clearFocus()
                }
                fullScreenEditor = null
            }
        }
    }

    fun stopAndClear() {
        openKeyboardAfterStart = false
        owner.stop()
        keyboard?.hide()
        clearEditor()
    }

    fun closeFullTrackpad() {
        keyboard?.hide()
        fullTrackpad = false
    }

    fun syncEditorText(source: PhoneInputEditor, value: String) {
        hasEditorText = value.isNotEmpty()
        // Mirror text while leaving IME composition metadata with the focused editor.
        val target = if (source === editor) fullScreenEditor else editor
        if (target == null || target.text.toString() == value) return
        setEditorTextSilently(target, value)
    }

    fun handleEditorSnapshot(snapshot: String) {
        val commitLimit = connectedPeer?.let(owner::maximumTextBytes)
            ?: PhoneInputTextSync.MAX_COMMIT_BYTES
        when (val result = textSync.plan(snapshot, commitLimit)) {
            is PhoneInputTextResult.Ready -> {
                if (!owner.sendText(result.plan)) localStatus = owner.status
            }
            PhoneInputTextResult.Unchanged -> Unit
            PhoneInputTextResult.TooLarge -> {
                localStatus = "This typing session is limited to 64 KiB. Stop and start a new session."
                stopAndClear()
            }
            PhoneInputTextResult.InvalidUnicode -> {
                localStatus = "This keyboard edit could not be sent safely. Typing stopped."
                stopAndClear()
            }
            PhoneInputTextResult.CorrectionTooLarge -> {
                localStatus = "That edit changed too much sent text. Start a new typing session."
                stopAndClear()
            }
            PhoneInputTextResult.GraphemeTooLarge -> {
                localStatus = "That character sequence is too large to send safely."
                stopAndClear()
            }
        }
    }

    fun configurePhoneEditor(field: PhoneInputEditor, hint: String = "Type here") {
        val isActiveEditor = if (fullTrackpad) field === fullScreenEditor else field === editor
        field.sendComposingText = liveTyping
        configureInput(field, enabled = owner.active, textColor = inputTextColor, hintColor = inputHintColor)
        field.hint = hint
        if (isActiveEditor) {
            field.onRawTextChanged = { value -> syncEditorText(field, value) }
            field.onEditorSnapshot = ::handleEditorSnapshot
            field.onKeyTransition = owner::sendKey
        } else {
            field.onRawTextChanged = null
            field.onEditorSnapshot = null
            field.onKeyTransition = null
        }
    }

    Column(modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        when {
            connectedPeer != null -> {
                Text(connectedPeer.displayName, style = MaterialTheme.typography.titleSmall)
                Text(
                    "Bluetooth · Connected",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            pairedMac != null -> {
                Text("Connect to ${pairedMac.displayName} over Bluetooth to type.",
                    style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                OutlinedButton(
                    onClick = { onOpenDevice(pairedMac) },
                    shape = MaterialTheme.shapes.small,
                    contentPadding = PaddingValues(horizontal = 12.dp, vertical = 2.dp),
                    modifier = Modifier.defaultMinSize(minHeight = 48.dp),
                ) {
                    Text("Open connection")
                }
            }
            else -> {
                Text("Pair a Mac, then connect over Bluetooth to type.",
                    style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                OutlinedButton(
                    onClick = { onOpenDevice(null) },
                    shape = MaterialTheme.shapes.small,
                    contentPadding = PaddingValues(horizontal = 12.dp, vertical = 2.dp),
                    modifier = Modifier.defaultMinSize(minHeight = 48.dp),
                ) {
                    Text("Pair a Mac")
                }
            }
        }

        when {
            owner.state == PhoneInputState.ACTIVE -> OutlinedButton(
                onClick = ::stopAndClear,
                shape = RoundedCornerShape(8.dp),
                modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp),
            ) { Text("Stop control") }
            owner.state == PhoneInputState.STARTING -> Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
                Text("Waiting for Mac…", style = MaterialTheme.typography.bodyMedium)
                Spacer(Modifier.weight(1f))
                TextButton(onClick = ::stopAndClear, modifier = Modifier.heightIn(min = 48.dp)) { Text("Cancel") }
            }
            else -> OutlinedButton(
                onClick = { openKeyboardAfterStart = false; localStatus = ""; connectedPeer?.let(owner::start) },
                shape = RoundedCornerShape(8.dp),
                enabled = connectedPeer != null && compatible && owner.canStart(connectedPeer),
                modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp),
            ) { Text("Start control") }
        }

        if (connectedPeer != null && !compatible) {
            Text(
                "Connect to a Mac running a version with Phone-to-Mac input support.",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        if (connectedPeer != null && owner.macInputSetupNeeded && !owner.active) {
            Surface(shape = MaterialTheme.shapes.small, color = MaterialTheme.colorScheme.surfaceContainerLow) {
                Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text("Allow control on your Mac", style = MaterialTheme.typography.titleSmall)
                    Text("On the Mac: aniCe → Settings → Permissions → Request Events access. Allow this aniCe copy in macOS Privacy & Security, then return and tap Start control.",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant)
                    Text("Already allowed? Restart aniCe on the Mac once. If still blocked, use Show this app in Finder in Mac Permissions and re-add that copy.",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
        }
        val visibleStatus = localStatus.ifEmpty { if (owner.active) "" else owner.status }
        if (visibleStatus.isNotBlank()) {
            Text(visibleStatus, style = MaterialTheme.typography.bodySmall,
                color = if (localStatus.isNotEmpty() || visibleStatus.contains("unavailable", true) || visibleStatus.contains("stopped", true))
                    MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant)
        }

        if (connectedPeer != null) {
            PhoneInputTrackpad(
                owner = owner,
                enabled = owner.active && owner.supportsPointer(connectedPeer),
                pointerUnavailable = owner.active && !owner.supportsPointer(connectedPeer),
                onFullScreen = { keyboard?.hide(); fullTrackpad = true },
                sessionActive = owner.active,
            )
        }

        Surface(
            modifier = Modifier.fillMaxWidth(),
            shape = RoundedCornerShape(12.dp),
            color = MaterialTheme.colorScheme.surfaceContainerLow,
        ) {
            Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Column(Modifier.weight(1f).padding(end = 8.dp)) {
                        Text("Type on Mac", style = MaterialTheme.typography.titleSmall)
                        Text(
                            if (liveTyping) "Live typing on: sends text as it is composed."
                            else "Live typing off: sends text after each word or commit.",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    Row(
                        modifier = Modifier
                            .heightIn(min = 48.dp)
                            .clip(RoundedCornerShape(8.dp))
                            .toggleable(value = liveTyping, role = Role.Checkbox, onValueChange = {
                                liveTyping = it
                                typingPreferences.edit().putBoolean("live_typing", it).apply()
                            })
                            .padding(horizontal = 4.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        Text(
                            "Live typing",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                        Checkbox(checked = liveTyping, onCheckedChange = null)
                    }
                }
                if (connectedPeer != null) {
                    PhoneInputTypingBar(
                        active = owner.active,
                        starting = owner.state == PhoneInputState.STARTING,
                        compatible = compatible,
                        canStart = owner.canStart(connectedPeer),
                        hasEditorText = hasEditorText,
                        onClear = ::clearTypedBuffer,
                        onTapToStart = {
                            localStatus = ""
                            openKeyboardAfterStart = true
                            if (!owner.start(connectedPeer)) openKeyboardAfterStart = false
                        },
                        factory = { viewContext ->
                            PhoneInputEditor(viewContext).apply {
                                configurePhoneEditor(this, "Type here on Mac")
                                editor = this
                            }
                        },
                        update = { field ->
                            editor = field
                            configurePhoneEditor(field, "Type here on Mac")
                        },
                    )
                } else {
                    Text(
                        "Connect a Mac to type.",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                Text(
                    "Encrypted in transit · cleared when control stops.",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
    }
    if (fullTrackpad) Dialog(
        onDismissRequest = ::closeFullTrackpad,
        properties = DialogProperties(usePlatformDefaultWidth = false),
    ) {
        Surface(Modifier.fillMaxSize().safeDrawingPadding().imePadding()) {
            PhoneInputTrackpad(
                owner = owner,
                enabled = owner.active && connectedPeer?.let(owner::supportsPointer) == true,
                pointerUnavailable = owner.active && connectedPeer?.let { !owner.supportsPointer(it) } == true,
                onFullScreen = ::closeFullTrackpad,
                fullScreen = true,
                sessionActive = owner.active,
                onStartControl = connectedPeer?.let { peer ->
                    {
                        openKeyboardAfterStart = false
                        localStatus = ""
                        owner.start(peer)
                    }
                },
                canStartControl = connectedPeer != null && compatible && owner.canStart(connectedPeer),
                onStopControl = ::stopAndClear,
                statusMessage = if (owner.active) null else localStatus.ifEmpty { owner.status },
                typingField = {
                    if (connectedPeer != null) {
                        PhoneInputTypingBar(
                            active = owner.active,
                            starting = owner.state == PhoneInputState.STARTING,
                            compatible = compatible,
                            canStart = owner.canStart(connectedPeer),
                            hasEditorText = hasEditorText,
                            onClear = ::clearTypedBuffer,
                            onTapToStart = {
                                localStatus = ""
                                openKeyboardAfterStart = true
                                if (!owner.start(connectedPeer)) openKeyboardAfterStart = false
                            },
                            factory = { viewContext ->
                                PhoneInputEditor(viewContext).apply {
                                    editor?.let { setTextSilently(it.text.toString()) }
                                    fullScreenEditor = this
                                    configurePhoneEditor(this, "Type here on Mac")
                                }
                            },
                            update = { field ->
                                fullScreenEditor = field
                                configurePhoneEditor(field, "Type here on Mac")
                            },
                        )
                    } else {
                        Text("Reconnect to a Mac to type.", style = MaterialTheme.typography.bodySmall)
                    }
                },
            )
        }
    }
}

@Composable
private fun PhoneInputTypingBar(
    active: Boolean,
    starting: Boolean,
    compatible: Boolean,
    canStart: Boolean,
    hasEditorText: Boolean,
    onClear: () -> Unit,
    onTapToStart: () -> Unit,
    factory: (android.content.Context) -> PhoneInputEditor,
    update: (PhoneInputEditor) -> Unit,
) {
    Box(
        Modifier.fillMaxWidth().heightIn(min = 52.dp)
            .clip(RoundedCornerShape(10.dp))
            .background(MaterialTheme.colorScheme.surface)
            .border(1.dp, MaterialTheme.colorScheme.outlineVariant, RoundedCornerShape(10.dp)),
        contentAlignment = Alignment.CenterStart,
    ) {
        Row(
            Modifier.fillMaxWidth().heightIn(min = 52.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            AndroidView(
                modifier = Modifier.weight(1f).heightIn(min = 52.dp).semantics {
                    contentDescription = "Tap to type on the connected Mac"
                },
                factory = { viewContext ->
                    factory(viewContext).apply {
                        onFocusChangeListener = android.view.View.OnFocusChangeListener { view, focused ->
                            if (focused) view.post {
                                (context.getSystemService(INPUT_METHOD_SERVICE) as? InputMethodManager)
                                    ?.showSoftInput(view, InputMethodManager.SHOW_IMPLICIT)
                            }
                        }
                    }
                },
                update = update,
            )
            if (active && hasEditorText) {
                TextButton(
                    onClick = onClear,
                    contentPadding = PaddingValues(horizontal = 8.dp),
                    modifier = Modifier.heightIn(min = 40.dp),
                ) {
                    Text("Clear", style = MaterialTheme.typography.labelMedium)
                }
            }
        }
        if (!active) {
            Surface(
                modifier = Modifier.fillMaxWidth().heightIn(min = 52.dp).clickable(
                    enabled = !starting && compatible && canStart,
                    role = Role.Button,
                    onClick = onTapToStart,
                ).semantics {
                    contentDescription = when {
                        !compatible -> "Update the Mac app to enable phone typing"
                        starting -> "Connecting to Mac"
                        else -> "Tap to start typing on the connected Mac"
                    }
                },
                color = MaterialTheme.colorScheme.surface,
            ) {
                Box(
                    modifier = Modifier.fillMaxWidth().heightIn(min = 52.dp).padding(horizontal = 12.dp, vertical = 8.dp),
                    contentAlignment = Alignment.CenterStart,
                ) {
                    Text(
                        when {
                            !compatible -> "Update the Mac app to enable typing"
                            starting -> "Connecting to Mac…"
                            else -> "Tap to start typing"
                        },
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
        }
    }
}

@Composable
internal fun PhoneInputScreenshotTrackpadDialog(
    owner: PhoneInputController,
    connectedPeer: DeviceIdentity?,
    onDone: () -> Unit,
    onCancelScreenshot: () -> Unit,
    canCancelScreenshot: Boolean,
    screenshotStatus: String? = null,
) {
    val lifecycle = LocalLifecycleOwner.current.lifecycle

    LaunchedEffect(owner) {
        if (connectedPeer != null && owner.supportsPointer(connectedPeer) &&
            owner.canStart(connectedPeer)
        ) {
            owner.start(connectedPeer)
        }
    }
    LaunchedEffect(connectedPeer) {
        if (connectedPeer == null) owner.stop()
    }

    DisposableEffect(lifecycle, owner) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_PAUSE) owner.stop()
        }
        lifecycle.addObserver(observer)
        onDispose {
            lifecycle.removeObserver(observer)
            owner.stop()
        }
    }

    val compatible = connectedPeer?.let(owner::compatible) == true
    Dialog(
        onDismissRequest = onDone,
        properties = DialogProperties(usePlatformDefaultWidth = false),
    ) {
        Surface(Modifier.fillMaxSize().safeDrawingPadding().imePadding()) {
            PhoneInputTrackpad(
                owner = owner,
                enabled = owner.active && connectedPeer?.let(owner::supportsPointer) == true,
                pointerUnavailable = owner.active && connectedPeer?.let { !owner.supportsPointer(it) } == true,
                onFullScreen = onDone,
                fullScreen = true,
                sessionActive = owner.active,
                onStartControl = connectedPeer?.let { peer -> { owner.start(peer) } },
                canStartControl = connectedPeer != null && compatible && owner.canStart(connectedPeer),
                onStopControl = owner::stop,
                statusMessage = listOfNotNull(
                    screenshotStatus?.takeIf { it.isNotBlank() },
                    owner.status.takeIf { connectedPeer != null && !owner.active },
                ).joinToString("\n"),
                onCancelScreenshot = onCancelScreenshot,
                canCancelScreenshot = canCancelScreenshot,
            )
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun PhoneInputTrackpad(
    owner: PhoneInputController,
    enabled: Boolean,
    pointerUnavailable: Boolean,
    onFullScreen: () -> Unit,
    fullScreen: Boolean = false,
    sessionActive: Boolean = enabled,
    onStartControl: (() -> Unit)? = null,
    canStartControl: Boolean = false,
    onStopControl: (() -> Unit)? = null,
    statusMessage: String? = null,
    onCancelScreenshot: (() -> Unit)? = null,
    canCancelScreenshot: Boolean = true,
    typingField: (@Composable () -> Unit)? = null,
) {
    val colorScheme = MaterialTheme.colorScheme
    val haptics = LocalHapticFeedback.current
    val viewConfiguration = LocalViewConfiguration.current
    val touchSlop = viewConfiguration.touchSlop
    val longPressTimeout = viewConfiguration.longPressTimeoutMillis
    var isDraggingVisual by remember { mutableStateOf(false) }
    fun click(button: Int): Boolean = owner.sendPointerButtons(button) && owner.sendPointerButtons(0)

    Surface(
        modifier = Modifier.fillMaxWidth(),
        shape = RoundedCornerShape(12.dp),
        color = colorScheme.surfaceContainerLow,
    ) {
        Column(Modifier.padding(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            FlowRow(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalArrangement = Arrangement.spacedBy(4.dp, Alignment.CenterVertically),
            ) {
                Text(
                    "Mac trackpad",
                    style = MaterialTheme.typography.titleSmall,
                    modifier = Modifier.align(Alignment.CenterVertically),
                )
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    if (fullScreen && onCancelScreenshot != null) {
                        TextButton(
                            onClick = onCancelScreenshot,
                            enabled = canCancelScreenshot,
                            modifier = Modifier.heightIn(min = 48.dp),
                        ) { Text("Cancel capture") }
                    }
                    if (fullScreen && onCancelScreenshot == null && sessionActive) {
                        TextButton(
                            onClick = { onStopControl?.invoke() ?: owner.stop() },
                            modifier = Modifier.heightIn(min = 48.dp),
                        ) { Text("Stop control") }
                    } else if (fullScreen && onCancelScreenshot == null && owner.state == PhoneInputState.STARTING) {
                        TextButton(
                            onClick = { onStopControl?.invoke() ?: owner.stop() },
                            modifier = Modifier.heightIn(min = 48.dp),
                        ) { Text("Cancel") }
                    } else if (fullScreen && !sessionActive && owner.state != PhoneInputState.STARTING && onStartControl != null) {
                        TextButton(
                            onClick = onStartControl,
                            enabled = canStartControl,
                            modifier = Modifier.heightIn(min = 48.dp),
                        ) { Text("Start control") }
                    }
                    TextButton(onClick = onFullScreen, modifier = Modifier.heightIn(min = 48.dp)) {
                        Text(if (fullScreen) "Done" else "Full screen")
                    }
                }
            }
            if (fullScreen) typingField?.invoke()
            if (fullScreen && !sessionActive && !statusMessage.isNullOrBlank()) {
                Text(
                    statusMessage,
                    style = MaterialTheme.typography.bodySmall,
                    color = colorScheme.onSurfaceVariant,
                )
            }
            Box(
                modifier = Modifier.fillMaxWidth().then(if (fullScreen) Modifier.weight(1f) else Modifier.height(240.dp))
                    .clip(RoundedCornerShape(10.dp))
                    .background(colorScheme.surface)
                    .border(1.dp, colorScheme.outlineVariant, RoundedCornerShape(10.dp))
                    .semantics {
                        contentDescription = "Trackpad for the connected Mac"
                        stateDescription = if (enabled) "Active" else "Inactive"
                        if (enabled) customActions = listOf(CustomAccessibilityAction("Right-click") { click(2) })
                    }
                    .pointerInput(owner, enabled, touchSlop, longPressTimeout) {
                        // Leave events to the page's scroll container until the Mac session is active.
                        if (!enabled) return@pointerInput
                        awaitEachGesture {
                            val down = awaitFirstDown(requireUnconsumed = false)
                            down.consume()
                            var lastPosition = down.position
                            var lastCentroid: Offset? = null
                            var scrollOrigin: Offset? = null
                            var scrolling = false
                            var moved = false
                            var sentMovement = false
                            var multiplePointers = false
                            var dragging = false
                            var longPressTriggered = false
                            var canRightClick = true
                            val fingerStarts = mutableMapOf(down.id to down.position)
                            try {
                                while (true) {
                                    val remainingLongPress =
                                        (down.uptimeMillis + longPressTimeout - SystemClock.uptimeMillis())
                                            .coerceAtLeast(1L)
                                    val event = if (!moved && !multiplePointers && !dragging && !longPressTriggered) {
                                        withTimeoutOrNull(remainingLongPress) {
                                            awaitPointerEvent(PointerEventPass.Main)
                                        }
                                    } else {
                                        awaitPointerEvent(PointerEventPass.Main)
                                    }
                                    if (event == null) {
                                        // A failed long-press must not retry in a tight loop or become a tap.
                                        longPressTriggered = true
                                        dragging = owner.sendPointerButtons(1)
                                        if (dragging) {
                                            isDraggingVisual = true
                                            haptics.performHapticFeedback(HapticFeedbackType.LongPress)
                                        }
                                        continue
                                    }

                                    val pressed = event.changes.filter { it.pressed }
                                    if (event.changes.any { it.isConsumed }) break
                                    if (canRightClick) {
                                        for (change in event.changes) {
                                            val start = fingerStarts[change.id]
                                            if (start == null && change.pressed && fingerStarts.size < 2) {
                                                fingerStarts[change.id] = change.position
                                            } else if (start == null || (change.position - start).getDistance() > touchSlop) {
                                                canRightClick = false
                                                break
                                            }
                                        }
                                    }
                                    if (pressed.isEmpty()) {
                                        val lifted = event.changes.any { it.changedToUp() }
                                        event.changes.forEach { it.consume() }
                                        if (dragging) {
                                            owner.sendPointerButtons(0)
                                            dragging = false
                                            isDraggingVisual = false
                                        } else if (lifted && !longPressTriggered && !moved) {
                                            if (!multiplePointers) click(1)
                                            else if (canRightClick && !scrolling && fingerStarts.size == 2 &&
                                                event.changes.maxOf { it.uptimeMillis } - down.uptimeMillis < longPressTimeout) click(2)
                                        }
                                        break
                                    }

                                    if (pressed.size > 1) {
                                        if (dragging) {
                                            owner.sendPointerButtons(0)
                                            dragging = false
                                            isDraggingVisual = false
                                        }
                                        multiplePointers = true
                                        if (pressed.size == 2) {
                                            val center = (pressed[0].position + pressed[1].position) / 2f
                                            val origin = scrollOrigin ?: center.also { scrollOrigin = it }
                                            val total = center - origin
                                            if (scrolling || total.getDistance() > touchSlop) {
                                                val delta = if (scrolling) center - (lastCentroid ?: center) else total
                                                owner.sendScroll((-delta.x).roundToInt(), (-delta.y).roundToInt())
                                                scrolling = true
                                            }
                                            lastCentroid = center
                                        } else {
                                            scrollOrigin = null
                                            lastCentroid = null
                                        }
                                    } else if (!multiplePointers) {
                                        val change = pressed.first()
                                        val position = change.position
                                        val delta = position - lastPosition
                                        val total = position - down.position
                                        if (!moved && total.getDistance() > touchSlop) moved = true
                                        if (dragging) {
                                            owner.sendPointerMotion(delta.x.roundToInt(), delta.y.roundToInt())
                                        } else if (moved) {
                                            val movement = if (sentMovement) delta else total
                                            owner.sendPointerMotion(
                                                movement.x.roundToInt(), movement.y.roundToInt(),
                                            )
                                            sentMovement = true
                                        }
                                        lastPosition = position
                                    } else {
                                        scrollOrigin = null
                                        lastCentroid = null
                                    }
                                    event.changes.forEach { it.consume() }
                                }
                            } finally {
                                isDraggingVisual = false
                                if (dragging) owner.sendPointerButtons(0)
                            }
                        }
                    },
                contentAlignment = Alignment.Center,
            ) {
                Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text("⌖", style = MaterialTheme.typography.headlineMedium, color = colorScheme.onSurfaceVariant)
                    Text(
                        when {
                            isDraggingVisual -> "Dragging…"
                            enabled -> "Move to point · tap to click"
                            pointerUnavailable -> "Trackpad input needs a Mac update"
                            onCancelScreenshot != null && !canStartControl -> "Trackpad paused"
                            else -> "Tap Start control to use the trackpad"
                        },
                        style = MaterialTheme.typography.bodyMedium,
                        color = colorScheme.onSurfaceVariant,
                        textAlign = TextAlign.Center,
                    )
                }
            }
            Text(
                "Hold & slide to drag · 2 fingers to scroll · 2-finger tap to right-click",
                style = MaterialTheme.typography.bodySmall,
                color = colorScheme.onSurfaceVariant,
            )
        }
    }
}

private fun configureInput(field: PhoneInputEditor, enabled: Boolean, textColor: Int, hintColor: Int) {
    field.apply {
        isEnabled = enabled
        isFocusable = true
        isFocusableInTouchMode = true
        val textInput = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_MULTI_LINE or
            InputType.TYPE_TEXT_FLAG_AUTO_CORRECT or InputType.TYPE_TEXT_FLAG_CAP_SENTENCES
        if (inputType != textInput) inputType = textInput
        val options = EditorInfo.IME_ACTION_NONE or EditorInfo.IME_FLAG_NO_EXTRACT_UI
        if (imeOptions != options) imeOptions = options
        if (minLines != 1) minLines = 1
        if (maxLines != 2) maxLines = 2
        if (gravity != (Gravity.TOP or Gravity.START)) gravity = Gravity.TOP or Gravity.START
        textSize = 16f
        typeface = Typeface.DEFAULT
        setTextColor(textColor)
        setHintTextColor(hintColor)
        hint = "Type here"
        setPadding((12 * resources.displayMetrics.density).toInt(), (10 * resources.displayMetrics.density).toInt(),
            (12 * resources.displayMetrics.density).toInt(), (10 * resources.displayMetrics.density).toInt())
        setBackgroundColor(Color.TRANSPARENT)
        if (isSingleLine) isSingleLine = false
    }
}
