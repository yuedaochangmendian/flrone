package io.flrone.testing

import org.junit.Assert.assertTrue
import java.io.File

/**
 * T2b: the one resolver for the production sources the cross-language pins read.
 *
 * The wiring/manifest tests assert on production *text* (the real artifact of a
 * cross-language contract), which used to hardcode `src/main/...` and
 * `../flutter/lib/...` paths that only resolved under Gradle's implicit
 * "module dir is the working directory" convention. A wrong working directory
 * then made a pin read the wrong file, or made a negative pin ("file must be
 * gone") pass for the wrong reason.
 *
 * Every read goes through [file], which tries the working directory and its
 * ancestors (each also with an `app/` step) and fails with an assertion that
 * lists every candidate path. The pin's intent is unchanged: it still pins the
 * production text, it now just cannot silently read nothing.
 *
 * Use [ordered] for a "must appear before" pin: a bare `a.indexOf(x) <
 * a.indexOf(y)` passes when `x` is missing (it compares -1 < n), which is the
 * silent-failure shape this helper removes.
 */
object TestSource {

    private val textCache = LinkedHashMap<String, String>()

    private fun candidates(relative: String): List<File> {
        val direct = File(relative)
        if (direct.isAbsolute) return listOf(direct)
        val roots = generateSequence(File("").absoluteFile) { it.parentFile }.take(8)
        val out = LinkedHashSet<File>()
        for (root in roots) {
            out += File(root, relative)
            out += File(File(root, "app"), relative)
        }
        return out.toList()
    }

    /** The resolved file, or an [AssertionError] naming every path that was tried. */
    fun file(relative: String): File {
        val tried = candidates(relative)
        val found = tried.firstOrNull { it.isFile }
        assertTrue(
            "pinned source `$relative` was not found: the pin is stale (the file moved or " +
                "was renamed) or the test working directory changed. Tried:\n" +
                tried.joinToString("\n") { "  " + it.absolutePath },
            found != null,
        )
        return found!!
    }

    /** The resolved directory, or an [AssertionError] naming every path that was tried. */
    fun dir(relative: String): File {
        val tried = candidates(relative)
        val found = tried.firstOrNull { it.isDirectory }
        assertTrue(
            "pinned directory `$relative` was not found. Tried:\n" +
                tried.joinToString("\n") { "  " + it.absolutePath },
            found != null,
        )
        return found!!
    }

    /** Whether the pinned source exists under any candidate root (for "must stay gone" pins). */
    fun exists(relative: String): Boolean = candidates(relative).any { it.isFile }

    /** The source text, cached for the run; fails loudly when the file is missing. */
    fun text(relative: String): String = textCache.getOrPut(relative) { file(relative).readText() }

    /**
     * [text] for a file under `src/main/java/io/flrone/` — the path prefix the
     * wiring pins used to build by hand.
     */
    fun flroneText(path: String): String = text("src/main/java/io/flrone/$path")

    /** Asserts the anchor is present, with the file and the reason in the failure. */
    fun contains(relative: String, anchor: String, why: String) {
        assertTrue("$relative must contain `$anchor` ($why)", text(relative).contains(anchor))
    }

    /** Asserts the anchor is absent, with the file and the reason in the failure. */
    fun missing(relative: String, anchor: String, why: String) {
        assertTrue("$relative must not contain `$anchor` ($why)", !text(relative).contains(anchor))
    }

    /**
     * Asserts both anchors are present and [earlier] occurs before [later].
     *
     * This is the loud form of `text.indexOf(earlier) < text.indexOf(later)`:
     * that comparison passes when `earlier` is absent (-1 < n), which would pin
     * nothing. A missing anchor fails here with the anchor's name.
     */
    fun ordered(relative: String, earlier: String, later: String, why: String) {
        val whole = text(relative)
        val first = whole.indexOf(earlier)
        val second = whole.indexOf(later)
        assertTrue("$relative must contain `$earlier` ($why)", first >= 0)
        assertTrue("$relative must contain `$later` ($why)", second >= 0)
        assertTrue("`$earlier` must come before `$later` in $relative ($why)", first < second)
    }

    /**
     * Asserts a member/body slice was really delimited: non-blank and shorter
     * than the whole source. A slicer that fell through to end-of-file would
     * otherwise let the following assertions read unrelated code.
     */
    fun bounded(slice: String, whole: String, what: String) {
        assertTrue("$what: the extracted slice is empty", slice.isNotBlank())
        assertTrue(
            "$what: the slice was not bounded by the marker (it runs to the end of the source)",
            slice.length < whole.length,
        )
    }
}
