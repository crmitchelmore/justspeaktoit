package com.justspeaktoit.android

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals

/** Object order is immaterial, array order and nulls are not. */
internal fun assertJsonEquals(expected: JSONObject, actual: JSONObject, message: String = "") {
    assertEquals(message, structuralValue(expected), structuralValue(actual))
}

private fun structuralValue(value: Any): Any = when (value) {
    is JSONObject -> value.keys().asSequence().associateWith { structuralValue(value.get(it)) }
    is JSONArray -> (0 until value.length()).map { structuralValue(value.get(it)) }
    is Number -> value.toString().toBigDecimal().stripTrailingZeros()
    else -> value
}
