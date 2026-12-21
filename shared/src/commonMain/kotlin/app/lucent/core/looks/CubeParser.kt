package app.lucent.core.looks

/**
 * A parsed 3D look-up table from a `.cube` file (Adobe/Resolve format).
 *
 * [data] holds size³ RGB triplets with red changing fastest, then green, then blue: the
 * order both the `.cube` format and Core Image's colour-cube filter use.
 */
class CubeLut(
    val title: String?,
    val size: Int,
    val data: FloatArray,
)

class CubeLutException(message: String) : Exception(message)

/**
 * Parses `.cube` text. Lucent uses LUTs for viewfinder preview and, only when asked, for an
 * extra exported copy, so the parser is strict: anything it cannot apply faithfully is
 * rejected with a message the user can act on, rather than silently approximated.
 */
object CubeParser {
    const val MIN_SIZE = 2
    const val MAX_SIZE = 65

    @Throws(CubeLutException::class)
    fun parse(text: String): CubeLut {
        var title: String? = null
        var size = 0
        var data: FloatArray? = null
        var count = 0

        for ((lineIndex, raw) in text.lineSequence().withIndex()) {
            val line = raw.substringBefore('#').trim()
            if (line.isEmpty()) continue
            val keyword = line.substringBefore(' ').substringBefore('\t').uppercase()
            val rest = line.substring(keyword.length).trim()

            when {
                keyword == "TITLE" -> title = rest.trim('"')
                keyword == "LUT_1D_SIZE" ->
                    throw CubeLutException("This is a 1D LUT. Lensora needs a 3D LUT (LUT_3D_SIZE).")
                keyword == "LUT_3D_SIZE" -> {
                    val value = rest.toIntOrNull()
                        ?: throw CubeLutException("LUT_3D_SIZE is not a number (line ${lineIndex + 1}).")
                    if (value !in MIN_SIZE..MAX_SIZE) {
                        throw CubeLutException("LUT size $value is not supported; use $MIN_SIZE to $MAX_SIZE.")
                    }
                    size = value
                    data = FloatArray(value * value * value * 3)
                }
                keyword == "DOMAIN_MIN" -> requireDomain(rest, 0f, "DOMAIN_MIN")
                keyword == "DOMAIN_MAX" -> requireDomain(rest, 1f, "DOMAIN_MAX")
                keyword == "LUT_3D_INPUT_RANGE" -> {
                    val values = floats(rest, 2, "LUT_3D_INPUT_RANGE")
                    if (values[0] != 0f || values[1] != 1f) {
                        throw CubeLutException("Only an input range of 0 to 1 is supported.")
                    }
                }
                isNumberStart(line.first()) -> {
                    val target = data
                        ?: throw CubeLutException("Colour values appear before LUT_3D_SIZE (line ${lineIndex + 1}).")
                    if (count + 3 > target.size) {
                        throw CubeLutException("The file has more colour values than LUT_3D_SIZE allows.")
                    }
                    val rgb = floats(line, 3, "line ${lineIndex + 1}")
                    target[count] = rgb[0]
                    target[count + 1] = rgb[1]
                    target[count + 2] = rgb[2]
                    count += 3
                }
                // Other keywords (vendor extensions) carry nothing Lensora needs.
                else -> Unit
            }
        }

        val table = data ?: throw CubeLutException("No LUT_3D_SIZE found. Is this a .cube file?")
        if (count != table.size) {
            throw CubeLutException("Expected ${table.size / 3} colour values for size $size, found ${count / 3}.")
        }
        return CubeLut(title, size, table)
    }

    private fun isNumberStart(c: Char): Boolean = c.isDigit() || c == '-' || c == '+' || c == '.'

    private fun floats(text: String, expected: Int, where: String): FloatArray {
        val parts = text.split(' ', '\t').filter { it.isNotEmpty() }
        if (parts.size != expected) throw CubeLutException("Expected $expected numbers in $where.")
        return FloatArray(expected) { index ->
            parts[index].toFloatOrNull() ?: throw CubeLutException("'${parts[index]}' is not a number ($where).")
        }
    }

    private fun requireDomain(text: String, expected: Float, keyword: String) {
        val values = floats(text, 3, keyword)
        if (values.any { it != expected }) {
            throw CubeLutException("Only a 0 to 1 domain is supported ($keyword).")
        }
    }
}
