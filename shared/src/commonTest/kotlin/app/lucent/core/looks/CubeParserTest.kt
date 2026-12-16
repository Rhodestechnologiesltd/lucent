package app.lucent.core.looks

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertTrue

class CubeParserTest {

    /** A 2×2×2 identity LUT, red changing fastest. */
    private val identity = """
        # Created by a test
        TITLE "Identity"
        LUT_3D_SIZE 2
        DOMAIN_MIN 0 0 0
        DOMAIN_MAX 1 1 1

        0 0 0
        1 0 0
        0 1 0
        1 1 0
        0 0 1
        1 0 1
        0 1 1
        1 1 1
    """.trimIndent()

    @Test
    fun parsesIdentity() {
        val lut = CubeParser.parse(identity)
        assertEquals("Identity", lut.title)
        assertEquals(2, lut.size)
        assertEquals(24, lut.data.size)
        // Second entry is pure red: red changes fastest.
        assertEquals(1f, lut.data[3])
        assertEquals(0f, lut.data[4])
        assertEquals(1f, lut.data[23])
    }

    @Test
    fun ignoresCommentsTabsAndVendorKeywords() {
        val text = identity
            .replace("LUT_3D_SIZE 2", "LUT_3D_SIZE\t2\nVENDOR_THING 42")
            .replace("1 1 1", "1 1 1   # white")
        assertEquals(2, CubeParser.parse(text).size)
    }

    @Test
    fun rejectsWhatLucentCannotApplyFaithfully() {
        assertMessage("1D LUT") { CubeParser.parse("LUT_1D_SIZE 4\n0 0 0") }
        assertMessage("not supported") { CubeParser.parse("LUT_3D_SIZE 129") }
        assertMessage("domain") { CubeParser.parse(identity.replace("DOMAIN_MAX 1 1 1", "DOMAIN_MAX 2 2 2")) }
        assertMessage("before LUT_3D_SIZE") { CubeParser.parse("0 0 0\nLUT_3D_SIZE 2") }
        assertMessage("No LUT_3D_SIZE") { CubeParser.parse("TITLE \"empty\"") }
    }

    @Test
    fun rejectsWrongValueCounts() {
        val missing = identity.substringBeforeLast("\n")
        assertMessage("found 7") { CubeParser.parse(missing) }
        assertMessage("more colour values") { CubeParser.parse(identity + "\n0.5 0.5 0.5") }
        assertMessage("Expected 3 numbers") { CubeParser.parse(identity.replace("1 0 1", "1 0")) }
    }

    private fun assertMessage(fragment: String, block: () -> Unit) {
        val error = assertFailsWith<CubeLutException> { block() }
        assertTrue(error.message.orEmpty().contains(fragment), "Message was: ${error.message}")
    }
}
