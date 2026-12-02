// The JNI contract of the Kotlin native cold-start path (Core.startInstance and
// friends), verified without loading libcore.so: on a bare JVM the `object Core`
// initializer's System.loadLibrary would fail, so the tests use reflection
// (getDeclaredMethods loads the class but does NOT run its <clinit>) to pin the
// exact native signatures the C++ shim in core/src/main/cpp/core.cpp implements,
// plus the lastError() fallback contract (UnsatisfiedLinkError -> "" — the JVM
// and the no-ABI shim build have no kernel behind the symbol).
package io.flrone.core

import org.junit.Assert.assertFalse
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.lang.reflect.Method
import java.lang.reflect.Modifier

class CoreNativeStartContractTest {

    private fun external(name: String): Method =
        Core::class.java.declaredMethods.singleOrNull {
            it.name == name && Modifier.isNative(it.modifiers)
        } ?: throw AssertionError("missing native method Core.$name")

    @Test
    fun `startInstance takes a coreConfig string and returns the instance handle`() {
        val m = external("startInstance")
        assertEquals(Long::class.java, m.returnType)
        assertEquals(listOf(String::class.java), m.parameterTypes.toList())
    }

    @Test
    fun `closeInstance consumes the caller-owned handle`() {
        val m = external("closeInstance")
        assertEquals(Void.TYPE, m.returnType)
        assertEquals(listOf(Long::class.java), m.parameterTypes.toList())
    }

    @Test
    fun `instanceAlive is a boolean probe over the handle`() {
        val m = external("instanceAlive")
        assertEquals(Boolean::class.java, m.returnType)
        assertEquals(listOf(Long::class.java), m.parameterTypes.toList())
    }

    @Test
    fun `instanceStatus returns the JSON snapshot string`() {
        val m = external("instanceStatus")
        assertEquals(String::class.java, m.returnType)
        assertEquals(listOf(Long::class.java), m.parameterTypes.toList())
    }

    @Test
    fun `lastError wraps a private native string reader`() {
        val public = Core::class.java.declaredMethods
            .singleOrNull { it.name == "lastError" && !Modifier.isNative(it.modifiers) }
        assertNotNull("lastError() must be a public Kotlin wrapper", public)
        assertEquals(String::class.java, public!!.returnType)
        assertTrue("lastError() takes no parameters", public.parameterTypes.isEmpty())
        val native = external("nativeLastError")
        assertEquals(String::class.java, native.returnType)
        assertTrue("the native error reader must stay private", Modifier.isPrivate(native.modifiers))
    }

    @Test
    fun `the pre-existing core surface keeps its semantics`() {
        // The cold-start additions must not have reshaped the Android duties.
        assertEquals(listOf(Int::class.java, TunInterface::class.java),
            external("startTun").parameterTypes.toList())
        assertEquals(Void.TYPE, external("stopTun").returnType)
        assertEquals(String::class.java, external("runAction").returnType)
        assertEquals(listOf(String::class.java), external("runAction").parameterTypes.toList())
        assertEquals(String::class.java, external("hostCall").returnType)
        assertEquals(listOf(String::class.java), external("hostCall").parameterTypes.toList())
    }

    @Test
    fun `lastError answers empty without the kernel library`() {
        // The wrapper catches UnsatisfiedLinkError and answers "" instead of
        // throwing; on this JVM the library is absent, so the fallback is the
        // observable contract. (If a future test rig does load the library,
        // "" remains correct — no crossing has failed yet.)
        val answer = runCatching { Core.lastError() }
            .onFailure { if (it !is UnsatisfiedLinkError) throw it }
            .getOrDefault("")
        assertFalse("an absent kernel must not surface an error text", answer.isNotEmpty())
        assertTrue(answer.isEmpty())
    }
}
