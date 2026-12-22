package io.flrone.flutter

import io.flutter.plugin.common.MethodCall

/**
 * KB-14: a required map-valued channel argument.
 *
 * Both JSON-document write arms (`preferences.set`, `settings.patch`) used to
 * read their `value` as `Map?` and fall back to `emptyMap()`. A malformed call
 * — a string, a list, an absent key, or arguments that are not a map at all —
 * then wrote nothing and answered success: the setting the caller believed it
 * saved was silently lost. A null answer means "not a map"; the call site turns
 * it into an `invalid_argument` reply instead of a no-op success.
 */
internal fun MethodCall.mapArgument(name: String): Map<String, Any?>? {
    val value = (arguments as? Map<*, *>)?.get(name) ?: return null
    val map = value as? Map<*, *> ?: return null
    return map.entries.associate { (key, entry) -> key.toString() to entry }
}

/**
 * A malformed call: a missing or unparsable argument, distinct from a failure
 * while handling a well-formed one. Answered with the `invalid_argument`
 * platform code so the UI can tell "this screen sent something wrong" apart
 * from "the operation failed".
 */
internal class InvalidArgument(message: String) : Exception(message)

internal fun invalidArgument(message: String): Nothing = throw InvalidArgument(message)
