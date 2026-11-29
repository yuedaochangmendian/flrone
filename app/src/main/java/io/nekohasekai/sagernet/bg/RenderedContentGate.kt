package io.nekohasekai.sagernet.bg

/**
 * Skips a re-post whose rendered content is byte-identical to the last one that went out.
 *
 * The stats feed reports raw rates once a second, and both sinks that render it (the service
 * notification's speed line, the status widget's subtitle) format them through
 * `Formatter.formatFileSize`, which quantizes heavily. An idle or lightly loaded tunnel
 * therefore renders the same text for many ticks in a row, and each render is a binder call:
 * `notify()` for the notification, `partiallyUpdateAppWidget()` for the widget.
 *
 * Pure JVM (only strings): [RenderedContentGateTest] drives the truth table. The caller owns
 * invalidation: any write to the same surface that bypasses this gate (a full widget render, a
 * notification title change or refresh) must call [invalidate], or a later identical render
 * would be skipped on top of content this gate did not write.
 */
class RenderedContentGate {
    private var last: String? = null

    /** Whether [rendered] differs from the last accepted render; accepting records it. */
    fun shouldPost(rendered: String): Boolean {
        if (rendered == last) return false
        last = rendered
        return true
    }

    /** The same surface was written from outside this gate: the next render must go out. */
    fun invalidate() {
        last = null
    }
}
