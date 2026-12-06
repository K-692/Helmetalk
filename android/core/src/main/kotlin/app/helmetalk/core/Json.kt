package app.helmetalk.core

/**
 * Minimal JSON reader/writer (objects, arrays, strings, numbers, booleans, null).
 * Kept in the core so it behaves the same on Android and on a plain JVM, and so the
 * output matches what the iPhone app's JSONEncoder/JSONDecoder read and write.
 * Objects become LinkedHashMap<String, Any?>, arrays List<Any?>, numbers Double or Long.
 */
object Json {
    class ParseException(msg: String) : Exception(msg)

    fun parse(text: String): Any? {
        val p = Parser(text)
        p.ws()
        val v = p.value()
        p.ws()
        if (!p.end()) throw ParseException("trailing characters at ${p.i}")
        return v
    }

    @Suppress("UNCHECKED_CAST")
    fun obj(text: String): Map<String, Any?> =
        parse(text) as? Map<String, Any?> ?: throw ParseException("not an object")

    fun write(v: Any?): String = StringBuilder().also { write(v, it) }.toString()

    private fun write(v: Any?, sb: StringBuilder) {
        when (v) {
            null -> sb.append("null")
            is String -> str(v, sb)
            is Boolean -> sb.append(if (v) "true" else "false")
            is Int, is Long, is Short, is Byte -> sb.append(v.toString())
            is Double -> num(v, sb)
            is Float -> num(v.toDouble(), sb)
            is Map<*, *> -> {
                sb.append('{')
                var first = true
                for ((k, value) in v) {
                    if (!first) sb.append(',')
                    first = false
                    str(k.toString(), sb); sb.append(':'); write(value, sb)
                }
                sb.append('}')
            }
            is Iterable<*> -> {
                sb.append('[')
                var first = true
                for (value in v) { if (!first) sb.append(','); first = false; write(value, sb) }
                sb.append(']')
            }
            else -> str(v.toString(), sb)
        }
    }

    private fun num(d: Double, sb: StringBuilder) {
        when {
            d.isNaN() || d.isInfinite() -> sb.append('0')
            d == Math.rint(d) && Math.abs(d) < 1e15 -> sb.append(d.toLong().toString())
            else -> sb.append(d.toString())
        }
    }

    private fun str(s: String, sb: StringBuilder) {
        sb.append('"')
        for (c in s) {
            when (c) {
                '"' -> sb.append("\\\"")
                '\\' -> sb.append("\\\\")
                '\n' -> sb.append("\\n")
                '\r' -> sb.append("\\r")
                '\t' -> sb.append("\\t")
                '\b' -> sb.append("\\b")
                '\u000C' -> sb.append("\\f")
                else -> if (c < ' ') sb.append(String.format("\\u%04x", c.code)) else sb.append(c)
            }
        }
        sb.append('"')
    }

    private class Parser(val s: String) {
        var i = 0
        fun end() = i >= s.length
        fun ws() { while (i < s.length && s[i].isWhitespace()) i++ }
        fun fail(m: String): Nothing = throw ParseException("$m at $i")

        fun value(): Any? {
            if (end()) fail("unexpected end")
            return when (s[i]) {
                '{' -> objectValue()
                '[' -> arrayValue()
                '"' -> stringValue()
                't' -> literal("true", true)
                'f' -> literal("false", false)
                'n' -> literal("null", null)
                else -> number()
            }
        }

        fun literal(word: String, v: Any?): Any? {
            if (!s.startsWith(word, i)) fail("bad literal")
            i += word.length
            return v
        }

        fun objectValue(): Map<String, Any?> {
            val m = LinkedHashMap<String, Any?>()
            i++; ws()
            if (!end() && s[i] == '}') { i++; return m }
            while (true) {
                ws()
                if (end() || s[i] != '"') fail("expected key")
                val k = stringValue()
                ws(); if (end() || s[i] != ':') fail("expected :"); i++
                ws(); m[k] = value(); ws()
                if (end()) fail("unexpected end")
                when (s[i]) { ',' -> i++; '}' -> { i++; return m }; else -> fail("expected , or }") }
            }
        }

        fun arrayValue(): List<Any?> {
            val l = ArrayList<Any?>()
            i++; ws()
            if (!end() && s[i] == ']') { i++; return l }
            while (true) {
                ws(); l.add(value()); ws()
                if (end()) fail("unexpected end")
                when (s[i]) { ',' -> i++; ']' -> { i++; return l }; else -> fail("expected , or ]") }
            }
        }

        fun stringValue(): String {
            i++
            val sb = StringBuilder()
            while (true) {
                if (end()) fail("unterminated string")
                val c = s[i++]
                when (c) {
                    '"' -> return sb.toString()
                    '\\' -> {
                        if (end()) fail("bad escape")
                        when (val e = s[i++]) {
                            '"' -> sb.append('"'); '\\' -> sb.append('\\'); '/' -> sb.append('/')
                            'b' -> sb.append('\b'); 'f' -> sb.append('\u000C'); 'n' -> sb.append('\n')
                            'r' -> sb.append('\r'); 't' -> sb.append('\t')
                            'u' -> {
                                if (i + 4 > s.length) fail("bad \\u escape")
                                sb.append(s.substring(i, i + 4).toInt(16).toChar()); i += 4
                            }
                            else -> fail("bad escape \\$e")
                        }
                    }
                    else -> sb.append(c)
                }
            }
        }

        fun number(): Any {
            val start = i
            if (s[i] == '-') i++
            while (i < s.length && (s[i].isDigit() || s[i] in ".eE+-")) i++
            val t = s.substring(start, i)
            if (t.isEmpty() || t == "-") fail("bad number")
            return if (t.any { it in ".eE" }) t.toDouble() else t.toLongOrNull() ?: t.toDouble()
        }
    }
}

internal fun Any?.asDouble(): Double? = (this as? Number)?.toDouble()
internal fun Any?.asLong(): Long? = when (this) { is Long -> this; is Number -> this.toDouble().toLong(); else -> null }
internal fun Any?.asString(): String? = this as? String
internal fun Any?.asBool(): Boolean? = this as? Boolean
@Suppress("UNCHECKED_CAST") internal fun Any?.asMap(): Map<String, Any?>? = this as? Map<String, Any?>
internal fun Any?.asList(): List<Any?>? = this as? List<Any?>
