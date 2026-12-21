package app.fayad.ludo

import android.util.Log

/**
 * Order X307: the platform half of the diagnostic log (lib/src/diag_log.dart).
 * Every line goes to logcat under the one tag [TAG], in the same shape Dart
 * writes: `<level> <area> <event> key=value ...`.
 *
 * Dart sends its own lines on `app.fayad.ludo/diag` as `log` and they are
 * written here as they are. Kotlin's own lines come from [e], [w] and [d]:
 * E and W always, D only after Dart has said `verbose` (a build made with
 * `--dart-define=LUDO_DIAG=true`). The flag comes over the channel rather
 * than from BuildConfig because Flutter does not hand dart-defines to Gradle
 * in a form this file can read without build script changes.
 *
 * Values are codes, states and counts only, never a name, a message the
 * player typed, an address or a token.
 */
object Diag {
    const val TAG = "LudoDiag"
    const val CHANNEL = "app.fayad.ludo/diag"

    @Volatile
    var verbose = false

    private var handlerInstalled = false

    /** Writes a line Dart already formatted, at the priority its level names. */
    fun fromDart(level: String?, line: String?) {
        if (line == null) {
            return
        }
        val priority = when (level) {
            "E" -> Log.ERROR
            "W" -> Log.WARN
            "I" -> Log.INFO
            else -> Log.DEBUG
        }
        Log.println(priority, TAG, line)
    }

    fun e(area: String, event: String, vararg fields: Pair<String, Any?>) {
        Log.e(TAG, format("E", area, event, fields))
    }

    fun w(area: String, event: String, vararg fields: Pair<String, Any?>) {
        Log.w(TAG, format("W", area, event, fields))
    }

    fun d(area: String, event: String, vararg fields: Pair<String, Any?>) {
        if (!verbose) {
            return
        }
        Log.d(TAG, format("D", area, event, fields))
    }

    private fun format(
        level: String,
        area: String,
        event: String,
        fields: Array<out Pair<String, Any?>>,
    ): String {
        val out = StringBuilder()
        out.append(level).append(' ').append(area).append(' ').append(event)
        for ((key, value) in fields) {
            var text = value?.toString() ?: "null"
            text = text.replace(Regex("\\s+"), "_")
            if (text.length > 120) {
                text = text.substring(0, 120) + "..."
            }
            out.append(' ').append(key).append('=').append(text)
        }
        return out.toString()
    }

    /**
     * Logs an uncaught JVM exception as one E line (its type, the thread's
     * name and the top frame; not the message, which can carry anything),
     * then hands it to the handler that was installed before, so Android's
     * own crash report and process exit happen exactly as they did.
     */
    @Synchronized
    fun installCrashHandler() {
        if (handlerInstalled) {
            return
        }
        handlerInstalled = true
        val previous = Thread.getDefaultUncaughtExceptionHandler()
        Thread.setDefaultUncaughtExceptionHandler { thread, error ->
            try {
                val top = error.stackTrace.firstOrNull()
                e(
                    "jvm",
                    "uncaught",
                    "err" to error.javaClass.name,
                    "thread" to thread.name,
                    "at" to (top?.let { "${it.className}.${it.methodName}:${it.lineNumber}" } ?: "none"),
                )
            } catch (ignored: Throwable) {
                // Logging must never stand in the way of the crash itself.
            }
            if (previous != null) {
                previous.uncaughtException(thread, error)
            } else {
                android.os.Process.killProcess(android.os.Process.myPid())
                System.exit(10)
            }
        }
    }
}
