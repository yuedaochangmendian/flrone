package io.flrone.bridge

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * S7 moved the auto-selector editor's document state into Dart's
 * `ProfileDocumentService`: the selector row is the same `profiles.json` document
 * Dart owns, so `info`/`save`/`pin`/`create` must not come back on the host side.
 *
 * What legitimately remains in Kotlin is the runtime shadow only — the live status
 * read, the pin notice the host reports, and a recheck request — because the core
 * itself belongs to the service engine. These are source contracts (the code needs
 * Android and a running kernel to execute), so they pin the split.
 */
class AutoSelectorRuntimeBoundaryTest {

    private val root = File("").absoluteFile

    private fun source(path: String): String {
        val file = File(root, path)
        assertTrue("source not found: ${file.absolutePath}", file.exists())
        return file.readText()
    }

    @Test
    fun `FlroneProfiles keeps only the runtime auto-selector boundary`() {
        val text = source("src/main/java/io/flrone/bridge/FlroneProfiles.kt")
        for (runtime in listOf(
            "suspend fun autoSelectorStatus(",
            "suspend fun autoSelectorRuntimePin(",
            "suspend fun autoSelectorRecheck(",
        )) {
            assertTrue("missing runtime boundary $runtime", text.contains(runtime))
        }
        for (documentOp in listOf(
            "suspend fun autoSelectorInfo(",
            "suspend fun autoSelectorSave(",
            "suspend fun autoSelectorPin(",
            "suspend fun createAutoSelector(",
        )) {
            assertFalse(
                "$documentOp is Dart-owned (ProfileDocumentService) and must not return to Kotlin",
                text.contains(documentOp),
            )
        }
        val runtimePin = functionBody(text, "suspend fun autoSelectorRuntimePin(")
        assertTrue(
            "autoSelectorRuntimePin must forward the pin to AutoSelectorRuntime.select",
            runtimePin.contains("AutoSelectorRuntime.select("),
        )
    }

    @Test
    fun `the duty table exposes only the runtime selector ops`() {
        val text = source("src/main/java/io/flrone/bridge/FlroneProfileDuty.kt")
        for (runtime in listOf(
            "\"autoSelectorStatus\" to",
            "\"autoSelectorRuntimePin\" to",
            "\"autoSelectorRecheck\" to",
        )) {
            assertTrue("missing runtime duty $runtime", text.contains(runtime))
        }
        for (documentOp in listOf(
            "\"autoSelectorInfo\" to",
            "\"autoSelectorSave\" to",
            "\"autoSelectorPin\" to",
            "\"autoSelectorCreate\" to",
        )) {
            assertFalse(
                "$documentOp must not be a profiles.platform duty any more",
                text.contains(documentOp),
            )
        }
        // The pin op reads exactly the key Dart sends; a rename would only surface at runtime.
        val pinHandler = functionBody(text, "\"autoSelectorRuntimePin\" to")
        assertTrue(
            "autoSelectorRuntimePin must read the Dart payload key memberId",
            pinHandler.contains("requireLong(\"memberId\")"),
        )
    }

    @Test
    fun `the selector writes no longer claim the document owner`() {
        val text = source("src/main/java/io/flrone/bridge/FlroneProfileDuty.kt")
        val writes = functionBody(text, "private val documentWriteOps")
        assertFalse(
            "the selector's document writes are Dart's; no Kotlin op may require the owner for them",
            writes.contains("autoSelector"),
        )
    }

    /** The text from [declaration] up to the next member declaration at class indent. */
    private fun functionBody(text: String, declaration: String): String {
        val lines = text.lines()
        val start = lines.indexOfFirst { it.contains(declaration) }
        assertTrue("declaration not found: $declaration", start >= 0)
        val memberDeclaration = Regex(
            "(?:(?:private|internal|protected|public|override|open|abstract|final|inline|" +
                "suspend|operator|infix|tailrec|const|external)[ ]+)+(?:fun|val|var)[ (:<]",
        )
        var end = lines.size
        for (index in start + 1 until lines.size) {
            val line = lines[index]
            // Only a member-level line (exactly four-space indent) ends the slice; a
            // nested statement is deeper. Matching any modifier chain keeps `internal fun`,
            // `override fun` and `private suspend fun` as terminators too.
            if (!line.startsWith("    ") || line.startsWith("        ")) continue
            val trimmed = line.trim()
            if (trimmed.startsWith("/**") || memberDeclaration.containsMatchIn(trimmed)) {
                end = index
                break
            }
        }
        val body = lines.subList(start, end).joinToString("\n")
        assertTrue("the slice for $declaration is empty", body.isNotEmpty())
        assertTrue("the slice for $declaration must not span the whole file", body.length < text.length)
        return body
    }
}
