package com.justspeaktoit.android.cloud.live

import com.justspeaktoit.android.cloud.CloudException
import com.justspeaktoit.android.cloud.CloudWire
import com.justspeaktoit.android.dictation.DictationFailure
import java.io.IOException
import java.net.URI
import okhttp3.Call
import okhttp3.Callback
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import org.json.JSONObject

/** Only the fixed HTTPS bootstrap endpoint receives the account key. */
internal fun interface GladiaLiveSetup {
    fun start(request: LiveRequest, body: String, callback: (Result<LiveRequest>) -> Unit): LiveScheduler.Cancellable

    companion object {
        fun socketRequest(response: String): LiveRequest {
            val url = runCatching { JSONObject(response).getString("url") }.getOrNull()
                ?: throw CloudException(DictationFailure.Server, "Invalid Gladia session response")
            val uri = runCatching { URI(url) }.getOrNull()
            val host = uri?.host?.lowercase().orEmpty()
            if (uri == null || !uri.scheme.equals("wss", true) || uri.rawUserInfo != null ||
                !(host == "gladia.io" || host.endsWith(".gladia.io"))) {
                throw CloudException(DictationFailure.Server, "Untrusted Gladia session endpoint")
            }
            return LiveRequest(url, emptyMap(), allowRedirects = false)
        }
    }
}

internal object OkHttpGladiaSetup : GladiaLiveSetup {
    private val client by lazy {
        OkHttpLiveSocketFactory.sharedClient.newBuilder().followRedirects(false).followSslRedirects(false).build()
    }

    override fun start(
        request: LiveRequest,
        body: String,
        callback: (Result<LiveRequest>) -> Unit,
    ): LiveScheduler.Cancellable {
        val builder = Request.Builder().url(request.url).post(body.toRequestBody("application/json".toMediaType()))
        request.headers.forEach { (name, value) -> builder.header(name, value) }
        val call = client.newCall(builder.build())
        call.enqueue(object : Callback {
            override fun onFailure(call: Call, e: IOException) = callback(Result.failure(e))
            override fun onResponse(call: Call, response: Response) {
                val result = runCatching {
                    response.use {
                        if (!it.isSuccessful) throw CloudException(CloudWire.failureForStatus(it.code), "Gladia session refused")
                        val source = it.body?.source() ?: throw CloudException(DictationFailure.Server, "Empty session response")
                        if (source.request(65_537)) throw CloudException(DictationFailure.Server, "Invalid session response size")
                        GladiaLiveSetup.socketRequest(source.readUtf8())
                    }
                }
                callback(result)
            }
        })
        return LiveScheduler.Cancellable { call.cancel() }
    }
}
