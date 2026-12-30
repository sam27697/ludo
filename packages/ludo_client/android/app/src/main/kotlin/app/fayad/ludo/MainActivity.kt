package app.fayad.ludo

import android.Manifest
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioManager
import android.media.SoundPool
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.VibrationAttributes
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.provider.Settings
import androidx.core.view.WindowCompat
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * The platform side of the one feedback channel, `app.fayad.ludo/feedback`
 * (work/ludo/orders/C-225-feedback.md, doctrine section 3). Every cue a
 * screen decided to play through `lib/src/feedback.dart` arrives here as
 * `haptic` or `sound` with one argument, `id`, and either vibrates a fixed
 * waveform or plays a short clip loaded once at startup. Nothing here
 * decides which cue fires for which game event; this class only knows how
 * to make one named cue felt on a real device, and how to stay quiet when
 * the system says to: the haptic system switch, an unvibrating device, and
 * a ringer that is not in normal mode are all read here, not in Dart.
 * X301 adds `music` with one argument, `on`, handed to [AmbientMusic].
 *
 * Edge-to-edge: targetSdk 35 and above makes Android 15+ draw the app under
 * the status bar, the navigation bar and any display cutout whether the app
 * asks or not. [onCreate] asks for the same thing on every older version too,
 * so one layout is drawn everywhere. It does not use AndroidX's
 * enableEdgeToEdge: that helper carries code for each older Android version
 * which calls Window.setStatusBarColor and setNavigationBarColor and sets
 * LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES, and Play reports the app for all
 * three ("Your app uses deprecated APIs or parameters for edge-to-edge"). The
 * bar colours come from the themes in res/values instead. Dart keeps every
 * control out of the insets (SafeArea on each screen and sheet) and sets the
 * bar icon colours (lib/src/system_bars.dart).
 */
class MainActivity : FlutterFragmentActivity() {
    private val channelName = "app.fayad.ludo/feedback"
    private val appChannelName = "app.fayad.ludo/app"
    private var soundPool: SoundPool? = null
    private var micGuard: MicGuard? = null
    private var music: AmbientMusic? = null
    private var onScreen = false
    private val soundIds = HashMap<String, Int>()

    // C-225's starting shapes: ms segments (an initial delay, then
    // alternating vibrate/rest), tuned by feel later, kept distinct. This
    // same array is also what the pre-O vibrate(long[], Int) fallback plays
    // directly, so one table serves both paths.
    private val hapticTimings: Map<String, LongArray> = mapOf(
        "your_turn" to longArrayOf(0, 18),
        "can_move" to longArrayOf(0, 20, 60, 20),
        "no_move" to longArrayOf(0, 220),
        "step" to longArrayOf(0, 8),
        "captured_other" to longArrayOf(0, 30, 40, 30),
        "captured_me" to longArrayOf(0, 180, 60, 50),
        "home" to longArrayOf(0, 30, 50, 40, 50, 60),
        "win" to longArrayOf(0, 60, 60, 80, 60, 120, 60, 260),
        "game_over" to longArrayOf(0, 90),
        "invalid_tap" to longArrayOf(0, 10),
        "tap" to longArrayOf(0, 14),
        "friend_joined" to longArrayOf(0, 40),
        // X-A11Y-1 voice cues: each has a pattern no other id has.
        "voice_ask" to longArrayOf(0, 30, 50, 30, 50, 30),
        "voice_accepted" to longArrayOf(0, 20, 40, 60),
        "voice_declined" to longArrayOf(0, 60, 50, 20),
        "voice_on" to longArrayOf(0, 26),
        "voice_off" to longArrayOf(0, 12, 30, 12),
        "enter" to longArrayOf(0, 16, 35, 32),
        "six" to longArrayOf(0, 22, 36, 42),
        "timer_low" to longArrayOf(0, 14, 24, 14),
        "knock" to longArrayOf(0, 24, 70, 24),
        "start_asked" to longArrayOf(0, 18, 40, 18, 40, 40),
        "chat_refused" to longArrayOf(0, 70, 40, 70),
    )

    // Same ids, 0..255 amplitude per segment of hapticTimings, used only
    // when the device reports amplitude control.
    private val hapticAmplitudes: Map<String, IntArray> = mapOf(
        "your_turn" to intArrayOf(0, 90),
        "can_move" to intArrayOf(0, 120, 0, 120),
        "no_move" to intArrayOf(0, 200),
        "step" to intArrayOf(0, 60),
        "captured_other" to intArrayOf(0, 255, 0, 255),
        "captured_me" to intArrayOf(0, 200, 0, 140),
        "home" to intArrayOf(0, 90, 0, 160, 0, 240),
        "win" to intArrayOf(0, 80, 0, 130, 0, 190, 0, 255),
        "game_over" to intArrayOf(0, 70),
        "invalid_tap" to intArrayOf(0, 50),
        "tap" to intArrayOf(0, 80),
        "friend_joined" to intArrayOf(0, 160),
        "voice_ask" to intArrayOf(0, 140, 0, 140, 0, 140),
        "voice_accepted" to intArrayOf(0, 100, 0, 200),
        "voice_declined" to intArrayOf(0, 120, 0, 60),
        "voice_on" to intArrayOf(0, 130),
        "voice_off" to intArrayOf(0, 60, 0, 40),
        "enter" to intArrayOf(0, 110, 0, 200),
        "six" to intArrayOf(0, 150, 0, 255),
        "timer_low" to intArrayOf(0, 100, 0, 140),
        "knock" to intArrayOf(0, 170, 0, 170),
        "start_asked" to intArrayOf(0, 90, 0, 90, 0, 180),
        "chat_refused" to intArrayOf(0, 160, 0, 160),
    )

    // Every id except invalid_tap, tap and voice_declined (doctrine section
    // 3's table: none, C-422 D1, X250) has a clip; tool/build_feedback_sounds.py
    // writes fb_<id>.wav and qc_<id>.wav into res/raw (C-468 D3, X-A11Y-1),
    // and aapt2 generates the matching R.raw entry read here. Each voice id
    // except voice_declined has its own clip.
    private val soundResources: Map<String, Int> = mapOf(
        "your_turn" to R.raw.fb_your_turn,
        "can_move" to R.raw.fb_can_move,
        "no_move" to R.raw.fb_no_move,
        "step" to R.raw.fb_step,
        "captured_other" to R.raw.fb_captured_other,
        "captured_me" to R.raw.fb_captured_me,
        "home" to R.raw.fb_home,
        "win" to R.raw.fb_win,
        "game_over" to R.raw.fb_game_over,
        "die_land" to R.raw.fb_die_land,
        "gloat" to R.raw.fb_gloat,
        "capture_seen" to R.raw.fb_capture_seen,
        "friend_joined" to R.raw.fb_friend_joined,
        "voice_ask" to R.raw.fb_voice_ask,
        "voice_accepted" to R.raw.fb_voice_accepted,
        "voice_on" to R.raw.fb_voice_on,
        "voice_off" to R.raw.fb_voice_off,
        "enter" to R.raw.fb_enter,
        "six" to R.raw.fb_six,
        "timer_low" to R.raw.fb_timer_low,
        "knock" to R.raw.fb_knock,
        "start_asked" to R.raw.fb_start_asked,
        "chat_refused" to R.raw.fb_chat_refused,
        "qc_back_home" to R.raw.qc_back_home,
        "qc_coming" to R.raw.qc_coming,
        "qc_good_game" to R.raw.qc_good_game,
        "qc_good_luck" to R.raw.qc_good_luck,
        "qc_ha_ha" to R.raw.qc_ha_ha,
        "qc_hi" to R.raw.qc_hi,
        "qc_lucky" to R.raw.qc_lucky,
        "qc_nice" to R.raw.qc_nice,
        "qc_no_way" to R.raw.qc_no_way,
        "qc_oops" to R.raw.qc_oops,
        "qc_qalo" to R.raw.qc_qalo,
        "qc_race_me" to R.raw.qc_race_me,
        "qc_revenge" to R.raw.qc_revenge,
        "qc_sakhnoo" to R.raw.qc_sakhnoo,
        "qc_sparrow" to R.raw.qc_sparrow,
        "qc_whose_are_you" to R.raw.qc_whose_are_you,
        "qc_your_move" to R.raw.qc_your_move,
    )

    // A capture between two other seats plays its own clip at half
    // volume (C-588 D1); every id not listed here plays at 1f.
    private val soundVolumes: Map<String, Float> = mapOf(
        "capture_seen" to 0.5f,
    )

    override fun onCreate(savedInstanceState: Bundle?) {
        // X307: an uncaught JVM exception is one E line under LudoDiag
        // before Android's own crash handling runs (Diag.kt).
        Diag.installCrashHandler()
        // Before super.onCreate, so the window is edge-to-edge from the
        // first frame, splash included.
        WindowCompat.setDecorFitsSystemWindows(window, false)
        super.onCreate(savedInstanceState)
        // FlutterFragmentActivity.onCreate then resets the decor view's
        // flags to its own default, which leaves out the navigation bar on
        // Android 7 to 9 (issue 291), so ask again once it is done.
        WindowCompat.setDecorFitsSystemWindows(window, false)
    }

    override fun onPostResume() {
        super.onPostResume()
        // The engine resets the same flags on every resume below Android 10,
        // where its own edge-to-edge mode does not apply.
        WindowCompat.setDecorFitsSystemWindows(window, false)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        val pool = SoundPool.Builder()
            .setMaxStreams(4)
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_GAME)
                    .build()
            )
            .build()
        soundPool = pool
        for ((id, resId) in soundResources) {
            soundIds[id] = pool.load(this, resId, 1)
        }

        // X301: the ambient track; Dart says only whether it is wanted.
        music = AmbientMusic(this).also { it.setForeground(onScreen) }

        // The in-room mic gives way to another app's call (MicGuard.kt).
        micGuard = MicGuard(this, flutterEngine.dartExecutor.binaryMessenger)

        // X307: Dart's diagnostic lines, written to logcat under LudoDiag,
        // and the verbose switch for this side's own D lines (Diag.kt).
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, Diag.CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "log" -> {
                        Diag.fromDart(
                            call.argument<String>("level"),
                            call.argument<String>("line"),
                        )
                        result.success(null)
                    }
                    "verbose" -> {
                        Diag.verbose = call.argument<Boolean>("on") == true
                        Diag.d("app", "native_diag_on")
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                val id = call.argument<String>("id")
                when (call.method) {
                    "haptic" -> {
                        if (id != null) {
                            playHaptic(id)
                        }
                        result.success(null)
                    }
                    "sound" -> {
                        if (id != null) {
                            playSound(id)
                        }
                        result.success(null)
                    }
                    // X301: `on` is the player's Music switch (and the
                    // build's kill switch); AmbientMusic.kt decides the rest.
                    "music" -> {
                        music?.setWanted(call.argument<Boolean>("on") == true)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, appChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "build" -> {
                        try {
                            result.success(installedVersionCode())
                        } catch (e: Exception) {
                            result.error("build_unavailable", e.message, null)
                        }
                    }
                    // X320: false means there is no Play Store app, and
                    // Dart goes on to the web listing.
                    "openPlayListing" -> {
                        try {
                            openPlayListing()
                            result.success(true)
                        } catch (e: ActivityNotFoundException) {
                            result.success(false)
                        } catch (e: Exception) {
                            result.error("play_unavailable", e.message, null)
                        }
                    }
                    // X250 (order 767): the microphone permission, read
                    // only. Dart asks for it through getUserMedia on the
                    // player's mic tap; these two tell it what to say.
                    "micGranted" -> result.success(
                        checkSelfPermission(Manifest.permission.RECORD_AUDIO) ==
                            PackageManager.PERMISSION_GRANTED
                    )
                    // Right after a refusal, false means the system will not
                    // ask again: the player has to allow it in Settings.
                    "micRationale" -> result.success(
                        shouldShowRequestPermissionRationale(
                            Manifest.permission.RECORD_AUDIO
                        )
                    )
                    // Order 775: the microphone is optional hardware; Dart
                    // hides the mic button when the device has none.
                    "hasMicrophone" -> result.success(
                        packageManager.hasSystemFeature(
                            PackageManager.FEATURE_MICROPHONE
                        )
                    )
                    else -> result.notImplemented()
                }
            }
    }

    // docs/PROTOCOL.md section 27 rule 1: the app reads its own versionCode
    // and Dart sends it on every upgrade. Nothing is decided here; a failure
    // is an error result, which Dart reads as "build unknown".
    private fun installedVersionCode(): Long {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val info = packageManager.getPackageInfo(
                packageName,
                PackageManager.PackageInfoFlags.of(0),
            )
            return info.longVersionCode
        }
        @Suppress("DEPRECATION")
        val info = packageManager.getPackageInfo(packageName, 0)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            return info.longVersionCode
        }
        @Suppress("DEPRECATION")
        return info.versionCode.toLong()
    }

    // docs/PROTOCOL.md section 27 rule 6: the listing is opened in the Play
    // Store app by package name, so a phone with several stores shows no
    // chooser.
    private fun openPlayListing() {
        val intent = Intent(
            Intent.ACTION_VIEW,
            Uri.parse("market://details?id=app.fayad.ludo"),
        )
        intent.setPackage("com.android.vending")
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        startActivity(intent)
    }

    // X301: the ambient track plays only while the app is on screen.
    override fun onStart() {
        super.onStart()
        onScreen = true
        music?.setForeground(true)
    }

    override fun onStop() {
        onScreen = false
        music?.setForeground(false)
        super.onStop()
    }

    override fun onDestroy() {
        music?.release()
        music = null
        micGuard?.dispose()
        micGuard = null
        soundPool?.release()
        soundPool = null
        super.onDestroy()
    }

    private fun playHaptic(id: String) {
        val timings = hapticTimings[id] ?: return
        val systemHapticsOn = Settings.System.getInt(
            contentResolver,
            Settings.System.HAPTIC_FEEDBACK_ENABLED,
            1,
        ) != 0
        if (!systemHapticsOn) {
            return
        }
        val vibrator = systemVibrator() ?: return
        if (!vibrator.hasVibrator()) {
            return
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val amplitudes = hapticAmplitudes[id]
            val effect = if (amplitudes != null && vibrator.hasAmplitudeControl()) {
                VibrationEffect.createWaveform(timings, amplitudes, -1)
            } else {
                VibrationEffect.createWaveform(timings, -1)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                val attributes = VibrationAttributes.Builder()
                    .setUsage(VibrationAttributes.USAGE_TOUCH)
                    .build()
                vibrator.vibrate(effect, attributes)
            } else {
                vibrator.vibrate(effect)
            }
        } else {
            @Suppress("DEPRECATION")
            vibrator.vibrate(timings, -1)
        }
    }

    private fun systemVibrator(): Vibrator? {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            val manager = getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as? VibratorManager
            manager?.defaultVibrator
        } else {
            @Suppress("DEPRECATION")
            getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
        }
    }

    private fun playSound(id: String) {
        val audioManager = getSystemService(Context.AUDIO_SERVICE) as? AudioManager ?: return
        if (audioManager.ringerMode != AudioManager.RINGER_MODE_NORMAL) {
            return
        }
        val soundId = soundIds[id] ?: return
        val volume = soundVolumes[id] ?: 1f
        soundPool?.play(soundId, volume, volume, 1, 0, 1f)
    }
}
