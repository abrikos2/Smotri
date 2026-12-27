package com.smotri.tv.network

import kotlinx.coroutines.suspendCancellableCoroutine
import okhttp3.*
import java.io.IOException

/** Cancel the socket as soon as the query or screen is superseded. */
internal suspend fun OkHttpClient.readCatalog(request: Request): String = suspendCancellableCoroutine { result ->
    val call = newCall(request)
    result.invokeOnCancellation { call.cancel() }
    call.enqueue(object : Callback {
        override fun onFailure(call: Call, e: IOException) = result.resumeWith(Result.failure(e))

        override fun onResponse(call: Call, response: Response) {
            result.resumeWith(runCatching {
                response.use {
                    if (!it.isSuccessful) throw ApiException(it.code)
                    check(it.request.url == request.url)
                    it.body?.string()?.takeIf(String::isNotBlank) ?: throw IOException("Пустой ответ сервера")
                }
            })
        }
    })
}
