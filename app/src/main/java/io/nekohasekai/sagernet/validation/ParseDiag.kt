package io.nekohasekai.sagernet.validation

import io.nekohasekai.sagernet.R

/**
 * Configs::ParseDiag (include/configs/ParseDiagnostics.h): opt-in import diagnostics. The innermost live [Scope] on the
 * current thread collects every report; without one (database loads, clones) every call is a no-op, so the parsers
 * can report unconditionally and only an import pays for it. Parsing never suspends, so a thread-local is enough.
 */
object ParseDiag {

    private val current = ThreadLocal<Scope?>()

    class Scope : AutoCloseable {
        private val collected = ArrayList<Issue>()
        private val previous: Scope? = current.get()

        init {
            current.set(this)
        }

        fun hasError(): Boolean = Validation.hasError(collected)

        fun issues(): List<Issue> = collected

        fun take(): List<Issue> = ArrayList(collected).also { collected.clear() }

        internal fun add(issue: Issue) {
            collected.add(issue)
        }

        override fun close() {
            current.set(previous)
        }
    }

    @JvmStatic
    fun active(): Boolean = current.get() != null

    @JvmStatic
    fun report(issue: Issue) {
        current.get()?.add(issue)
    }

    @JvmStatic
    @JvmOverloads
    fun warn(field: String, message: String, value: String = "") {
        current.get()?.add(Issue(Severity.Warning, field, message, value))
    }

    @JvmStatic
    @JvmOverloads
    fun error(field: String, message: String, value: String = "") {
        val scope = current.get() ?: return
        scope.add(Issue(Severity.Error, field, message.ifBlank { vtr(R.string.validation_value_invalid) }, value))
    }

    /** Reports a non-empty validation [message] and returns whether the value is acceptable. */
    @JvmStatic
    @JvmOverloads
    fun accept(field: String, message: String, value: String = "", severity: Severity = Severity.Warning): Boolean {
        if (message.isEmpty()) return true
        current.get()?.add(Issue(severity, field, message, value))
        return false
    }

    /** Parser::scoped (SubscriptionParser.cpp): the scope covers [parse] only, its issues are appended to [issues]. */
    inline fun <T> scoped(issues: MutableList<Issue>, parse: () -> T): T {
        val scope = Scope()
        try {
            return parse()
        } finally {
            issues.addAll(scope.take())
            scope.close()
        }
    }
}
