package com.hopeapp

import android.content.Context
import com.chaquo.python.Python
import com.chaquo.python.android.AndroidPlatform
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException

/**
 * 仓鼠 py 源运行器：MethodChannel "cangshu/py"。
 * call: {payload: jsonString, timeoutMs: Long} -> jsonString
 * evict: {key: String} -> "ok"
 * Python 单例懒启动；调用跑在单线程池（串行化，防解释器并发
 * 问题），超时返回可读错误 JSON（线程无法强杀，源内网络请求
 * 自带超时，池中任务结束后自动恢复）。
 */
object PySources {
    private val executor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "cangshu-py").apply { isDaemon = true }
    }

    fun register(context: Context, messenger: BinaryMessenger) {
        val appContext = context.applicationContext
        MethodChannel(messenger, "cangshu/py").setMethodCallHandler { call, result ->
            when (call.method) {
                "call" -> {
                    val payload = call.argument<String>("payload") ?: "{}"
                    val timeoutMs = (call.argument<Number>("timeoutMs")?.toLong() ?: 60_000L)
                        .coerceIn(5_000L, 180_000L)
                    val future = executor.submit<String> {
                        ensureStarted(appContext)
                        Python.getInstance().getModule("py_runner")
                            .callAttr("call", payload).toString()
                    }
                    Thread {
                        try {
                            result.success(future.get(timeoutMs, TimeUnit.MILLISECONDS))
                        } catch (e: TimeoutException) {
                            result.success(
                                """{"ok":false,"error":"py 源响应超时，请重试"}"""
                            )
                        } catch (e: Exception) {
                            val msg = (e.cause?.message ?: e.message ?: "未知错误")
                                .replace("\\", "\\\\").replace("\"", "\\\"")
                            result.success("""{"ok":false,"error":"Python 运行器出错：$msg"}""")
                        }
                    }.start()
                }
                "evict" -> {
                    val key = call.argument<String>("key") ?: ""
                    executor.execute {
                        try {
                            if (Python.isStarted()) {
                                Python.getInstance().getModule("py_runner")
                                    .callAttr("evict", key)
                            }
                        } catch (_: Exception) {
                        }
                    }
                    result.success("ok")
                }
                else -> result.notImplemented()
            }
        }
    }

    @Synchronized
    private fun ensureStarted(context: Context) {
        if (!Python.isStarted()) {
            Python.start(AndroidPlatform(context))
        }
    }
}
