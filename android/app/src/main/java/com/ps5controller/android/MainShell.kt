package com.ps5controller.android

import android.os.Build
import android.content.pm.PackageManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import kotlinx.coroutines.CompletableDeferred

enum class MainScreen { Menu, Scan, Uploader, Essentials, Controller }

/** The app's root: background plus whichever screen is showing. */
@Composable
fun MainShell() {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var asking by remember { mutableStateOf<CompletableDeferred<Boolean>?>(null) }
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { asking?.complete(it); asking = null }
    val link = remember {
        Link(scope, { wifiIPv4(context) }) {
            // Android 17 asks before the first socket; below that there is nothing to ask.
            if (Build.VERSION.SDK_INT < 37 ||
                context.checkSelfPermission(LOCAL_NETWORK_PERMISSION) == PackageManager.PERMISSION_GRANTED) true
            else (asking ?: CompletableDeferred<Boolean>().also { asking = it; launcher.launch(LOCAL_NETWORK_PERMISSION) }).await()   // one dialog for all callers
        }
    }
    // Leaving the foreground removes the virtual controller on the PS5; coming back listens again.
    // Rotation does not stop the activity (configChanges), so it never disconnects.
    val lifecycle = (context as ComponentActivity).lifecycle
    DisposableEffect(lifecycle) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_STOP) link.stop() else if (event == Lifecycle.Event.ON_START) link.start()
        }
        lifecycle.addObserver(observer)
        onDispose { lifecycle.removeObserver(observer) }
    }
    var screen by remember { mutableStateOf(MainScreen.Menu) }
    BackHandler(screen != MainScreen.Menu) { screen = MainScreen.Menu }
    val haptic = LocalHapticFeedback.current

    Box(Modifier.fillMaxSize()) {
        Background(paused = screen != MainScreen.Menu)
        AnimatedContent(screen, label = "screen", transitionSpec = {
            if (targetState == MainScreen.Menu) fadeIn() togetherWith (slideOutHorizontally { it } + fadeOut())
            else (slideInHorizontally { it } + fadeIn()) togetherWith fadeOut()
        }) { current ->
            when (current) {
                MainScreen.Menu -> MainMenuScreen(link) { tile ->
                    haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                    when (tile) {   // the other tiles come in later steps
                        MenuTile.Scan -> screen = MainScreen.Scan
                        MenuTile.ElfUploader -> screen = MainScreen.Uploader
                        MenuTile.Essentials -> screen = MainScreen.Essentials
                        MenuTile.Remote -> screen = MainScreen.Controller
                        else -> {}
                    }
                }
                MainScreen.Scan -> ScanScreen(link) { screen = MainScreen.Menu }
                MainScreen.Uploader -> ELFUploaderScreen(link) { screen = MainScreen.Menu }
                MainScreen.Essentials -> EssentialsScreen(link) { screen = MainScreen.Menu }
                MainScreen.Controller -> ControllerScreen(link) { screen = MainScreen.Menu }
            }
        }
    }
}
