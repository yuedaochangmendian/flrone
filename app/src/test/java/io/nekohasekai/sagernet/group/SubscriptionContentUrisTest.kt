package io.nekohasekai.sagernet.group

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * The SAF-origin gate in front of every `content://` subscription read. A stored subscription URL is
 * attacker-influenced (an imported profile, a QR, a backup), so the gate must admit only the URIs the user
 * actually granted through SAF — an exact persisted document grant or a tree document URI built from a
 * persisted tree grant.
 */
class SubscriptionContentUrisTest {

    private fun rejection(url: String, vararg grants: String): String? =
        SubscriptionContentUris.rejection(url, grants.toList())

    private fun allowed(url: String, vararg grants: String) {
        assertNull("$url must be covered by $grants", rejection(url, *grants))
    }

    private fun refused(url: String, vararg grants: String) {
        assertEquals(
            "$url must be refused",
            SubscriptionContentUris.NOT_GRANTED,
            rejection(url, *grants),
        )
    }

    private fun malformed(url: String) {
        assertEquals(
            "$url is not a readable content URI",
            SubscriptionContentUris.MALFORMED,
            rejection(url, "content://com.example.documents/document/any"),
        )
    }

    private val documentGrant =
        "content://com.example.documents/document/primary%3ADownload%2Fsubscription.yaml"

    @Test
    fun `an exact persisted document grant is admitted`() {
        allowed(documentGrant, documentGrant)
        // The stored URL is trimmed before use; whitespace must not turn a granted URI into a miss.
        allowed("  $documentGrant  ", documentGrant)
    }

    @Test
    fun `a document without a persisted grant is refused`() {
        refused(documentGrant)
        refused(documentGrant, "content://com.example.documents/document/other.yaml")
        refused(documentGrant, "content://com.example.other/document/primary%3ADownload%2Fsubscription.yaml")
    }

    @Test
    fun `scheme and authority match case insensitively, the document id does not`() {
        allowed(
            "CONTENT://COM.Example.Documents/document/primary%3ADownload%2Fsubscription.yaml",
            documentGrant,
        )
        refused(
            "content://com.example.documents/document/primary%3Adownload%2Fsubscription.yaml",
            documentGrant,
        )
    }

    @Test
    fun `a query must match the grant`() {
        val withQuery = "$documentGrant?mode=ro"
        allowed(withQuery, withQuery)
        refused(withQuery, documentGrant)
        refused(documentGrant, withQuery)
    }

    @Test
    fun `a document grant does not cover its neighbours or children`() {
        refused("content://com.example.documents/document/primary%3ADownload%2Fother.yaml", documentGrant)
        refused("$documentGrant/child", documentGrant)
        refused("${documentGrant}2", documentGrant)
    }

    @Test
    fun `a persisted tree grant covers the tree document URIs built from it`() {
        val tree = "content://com.android.externalstorage.documents/tree/primary%3ADownload"
        allowed(
            "content://com.android.externalstorage.documents/tree/primary%3ADownload/document/primary%3ADownload%2Fsub%2Fprofile.yaml",
            tree,
        )
        allowed(
            "content://com.android.externalstorage.documents/tree/primary%3ADownload/document/primary%3ADownload%2Fprofile.yaml",
            tree,
        )
    }

    @Test
    fun `a tree grant does not cover a bare document URI`() {
        // Android authorizes tree children only through `/tree/<id>/document/<doc>`; a bare
        // `/document/<doc>` URI is not covered by that grant (and can reach an exported provider).
        val tree = "content://com.android.externalstorage.documents/tree/primary%3ADownload"
        refused(
            "content://com.android.externalstorage.documents/document/primary%3ADownload%2Fprofile.yaml",
            tree,
        )
        // The tree URI is the grant, not a stream to read.
        refused(tree, tree)
    }

    @Test
    fun `a tree grant does not cover a look-alike tree or a sibling tree`() {
        val tree = "content://com.android.externalstorage.documents/tree/primary%3ADownload"
        refused(
            "content://com.android.externalstorage.documents/tree/primary%3ADownloads/document/primary%3ADownloads%2Fprofile.yaml",
            tree,
        )
        refused(
            "content://com.android.externalstorage.documents/tree/primary%3AOther/document/primary%3AOther%2Fprofile.yaml",
            tree,
        )
        // A document grant is not a tree grant: it never covers a different document.
        refused(
            "content://com.android.externalstorage.documents/tree/primary%3ADownload/document/primary%3ADownload%2Fother.yaml",
            "content://com.android.externalstorage.documents/tree/primary%3ADownload/document/primary%3ADownload%2Fprofile.yaml",
        )
    }

    @Test
    fun `a tree grant refuses an encoded traversal out of it`() {
        val tree = "content://com.android.externalstorage.documents/tree/primary%3ADownload"
        refused(
            "content://com.android.externalstorage.documents/tree/primary%3ADownload/document/primary%3ADownload%2F..%2Fsecret",
            tree,
        )
        refused(
            "content://com.android.externalstorage.documents/tree/primary%3ADownload/document/primary%3ADownload%2F.%2Fsecret",
            tree,
        )
    }

    @Test
    fun `a query on a tree document is not covered`() {
        val tree = "content://com.android.externalstorage.documents/tree/primary%3ADownload"
        refused(
            "content://com.android.externalstorage.documents/tree/primary%3ADownload/document/primary%3ADownload%2Fprofile.yaml?mode=rw",
            tree,
        )
    }

    @Test
    fun `a literal plus in the SAF id is decoded as a plus`() {
        val tree = "content://com.example.documents/tree/a+b"
        allowed("content://com.example.documents/tree/a+b/document/a+b%2Fprofile.yaml", tree)
    }

    @Test
    fun `malformed and non-content URLs are refused`() {
        for (url in listOf(
            "",
            "   ",
            "https://panel.example/sub",
            "file:///data/local/tmp/sub",
            "content://",
            "content:///path",
            "content://com.example.documents",
            "content://user@com.example.documents/document/x",
            "content://com.example.documents/document/%ZZ",
            "content://com.example.documents/document/x y",
        )) {
            malformed(url)
        }
    }

    @Test
    fun `a malformed persisted grant covers nothing`() {
        refused(documentGrant, "not a uri", "content://com.example.documents")
    }
}
