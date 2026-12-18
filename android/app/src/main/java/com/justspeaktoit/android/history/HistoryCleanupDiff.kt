package com.justspeaktoit.android.history

/** Fixed lookahead, like SpeakCore's HistoryCleanupDiff: no quadratic alignment matrix. */
internal object HistoryCleanupDiff {
    data class Change(val position: Int, val before: String, val after: String)

    private val token = Regex("""[\p{L}\p{M}\p{N}]+|(?s:.)""")

    fun changes(original: String, polished: String): List<Change> {
        val raw = token.findAll(original).map { it.value }.toList()
        val clean = token.findAll(polished).map { it.value }.toList()
        val edits = mutableListOf<Change>()
        var left = 0
        var right = 0
        var position = 1
        while (left < raw.size || right < clean.size) {
            if (left < raw.size && right < clean.size && raw[left] == clean[right]) {
                position += raw[left].codePointCount(0, raw[left].length)
                left++
                right++
                continue
            }
            val start = left
            val other = right
            while (left < raw.size && right < clean.size) {
                val match = anchor(raw, clean, left, right)
                if (match != null) {
                    left = match.first
                    right = match.second
                    break
                }
                left++
                right++
            }
            if (left == raw.size || right == clean.size) {
                left = raw.size
                right = clean.size
            }
            val before = raw.subList(start, left).joinToString("")
            edits.add(Change(position, before, clean.subList(other, right).joinToString("")))
            position += before.codePointCount(0, before.length)
        }
        return edits
    }

    private fun anchor(raw: List<String>, clean: List<String>, left: Int, right: Int): Pair<Int, Int>? {
        for (distance in 0..8) {
            for (advance in 0..distance) {
                val first = left + advance
                val second = right + distance - advance
                if (first < raw.size && second < clean.size && raw[first] == clean[second]) return first to second
            }
        }
        return null
    }
}
