package app.fayad.ludo

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioManager
import android.media.AudioRecordingConfiguration
import android.media.MediaPlayer
import android.os.Build
import android.os.Handler
import android.os.Looper

/**
 * X301: the quiet ambient track that loops under home, lobby and game.
 *
 * Dart only says whether the player wants music ([setWanted], from the
 * `music` call on `app.fayad.ludo/feedback`). This class adds what only the
 * device knows, and plays the track only when every one of these holds:
 *
 * 1. the player wants it (the Music switch, and the build's kill switch);
 * 2. the app is on screen ([setForeground] from the activity's onStart and
 *    onStop), so music never plays from the background;
 * 3. the ringer is in normal mode, the same rule the game's sound effects
 *    follow;
 * 4. no other app was already playing music when ours would start, so the
 *    game never talks over the player's own playlist or podcast;
 * 5. this app's microphone is closed. While the in-room voice chat has the
 *    mic open the track pauses, read from the system's own list of this
 *    app's recordings (AudioRecordingCallback), so no Dart change is needed.
 *
 * While the phone is in a voice call mode (MODE_IN_COMMUNICATION, which
 * WebRTC sets while voices from the table are being played) the track is
 * ducked to a whisper instead of stopped. Music never requests audio focus:
 * it is background, and must never pause another app.
 *
 * Changes are applied after a short delay, so the placeholder settings the
 * app shows for its first frames cannot start and stop the track at once.
 */
class AmbientMusic(private val context: Context) {
    private val audioManager =
        context.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
    private val main = Handler(Looper.getMainLooper())
    private var player: MediaPlayer? = null
    private var wanted = false
    private var foreground = false
    private var micOpen = false
    private var released = false

    // X307: the last state and duck written to the diagnostic log, so a
    // line is written only when one of them changes.
    private var loggedState: String? = null
    private var loggedDucked: Boolean? = null

    private val apply = Runnable { applyNow() }

    private val recordingCallback = object : AudioManager.AudioRecordingCallback() {
        override fun onRecordingConfigChanged(
            configs: MutableList<AudioRecordingConfiguration>,
        ) {
            setMicOpen(configs.isNotEmpty())
        }
    }

    // Held as Any so no field names a type older Android versions lack;
    // only built and used on Android 12 and later.
    private var modeListener: Any? = null

    init {
        // For an app without system privileges this list, and every list the
        // callback is given, holds only this app's own recordings.
        audioManager?.registerAudioRecordingCallback(recordingCallback, main)
        micOpen = audioManager?.activeRecordingConfigurations?.isNotEmpty() ?: false
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            val listener = AudioManager.OnModeChangedListener { applyVolume() }
            modeListener = listener
            audioManager?.addOnModeChangedListener(context.mainExecutor, listener)
        }
    }

    fun setWanted(on: Boolean) {
        wanted = on
        schedule(DELAY_MS)
    }

    fun setForeground(on: Boolean) {
        foreground = on
        schedule(if (on) DELAY_MS else 0L)
    }

    private fun setMicOpen(open: Boolean) {
        if (open == micOpen) {
            return
        }
        micOpen = open
        Diag.d("music", "mic_recording", "open" to open)
        schedule(0L)
    }

    private fun schedule(delayMs: Long) {
        if (released) {
            return
        }
        main.removeCallbacks(apply)
        main.postDelayed(apply, delayMs)
    }

    private fun ringerNormal(): Boolean =
        audioManager?.ringerMode == AudioManager.RINGER_MODE_NORMAL

    private fun applyNow() {
        if (released) {
            return
        }
        val playing = player?.isPlaying == true
        val ringer = ringerNormal()
        val shouldPlay = wanted && foreground && !micOpen && ringer
        if (!shouldPlay) {
            if (playing) {
                player?.pause()
            }
            if (!wanted) {
                stopAndRelease()
            }
            note(if (wanted) "paused" else "stopped", ringer)
            return
        }
        if (playing) {
            applyVolume()
            return
        }
        // Another app's music already playing: stay quiet rather than
        // mixing over it. isMusicActive also counts our own track, which is
        // not playing at this point.
        if (audioManager?.isMusicActive == true) {
            note("other_app_playing", ringer)
            return
        }
        val current = player ?: create()
        if (current == null) {
            Diag.w("music", "create_failed")
            return
        }
        applyVolume()
        current.start()
        note("playing", ringer)
    }

    private fun note(state: String, ringer: Boolean) {
        if (state == loggedState) {
            return
        }
        loggedState = state
        Diag.d(
            "music",
            "state",
            "state" to state,
            "wanted" to wanted,
            "foreground" to foreground,
            "mic_open" to micOpen,
            "ringer_normal" to ringer,
        )
    }

    private fun create(): MediaPlayer? {
        val made = MediaPlayer.create(
            context,
            R.raw.music_ambient,
            AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_GAME)
                .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                .build(),
            audioManager?.generateAudioSessionId() ?: AudioManager.AUDIO_SESSION_ID_GENERATE,
        ) ?: return null
        made.isLooping = true
        player = made
        return made
    }

    private fun applyVolume() {
        val inCall = audioManager?.mode == AudioManager.MODE_IN_COMMUNICATION
        val volume = if (inCall) DUCKED_VOLUME else VOLUME
        player?.setVolume(volume, volume)
        if (player != null && loggedDucked != inCall) {
            loggedDucked = inCall
            Diag.d("music", "duck", "on" to inCall)
        }
    }

    private fun stopAndRelease() {
        player?.let {
            if (it.isPlaying) {
                it.stop()
            }
            it.release()
        }
        player = null
    }

    fun release() {
        released = true
        main.removeCallbacks(apply)
        audioManager?.unregisterAudioRecordingCallback(recordingCallback)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            (modeListener as? AudioManager.OnModeChangedListener)?.let {
                audioManager?.removeOnModeChangedListener(it)
            }
            modeListener = null
        }
        stopAndRelease()
    }

    private companion object {
        // The track is already mastered quiet; this keeps it well under the
        // game's own sounds, which play at full volume.
        const val VOLUME = 0.35f
        const val DUCKED_VOLUME = 0.08f
        const val DELAY_MS = 400L
    }
}
