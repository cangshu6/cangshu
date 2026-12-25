package com.hopeapp

import android.content.Context
import android.net.ConnectivityManager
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
 * Python 单例懒启动；调用跑在 4 线程池，py_runner 内同源
 * 串行、不同源并行（旧版单线程时一个源重试几十秒会堵住
 * 后面所有源，分类页只剩骨架屏）。每次调用前把系统代理
 * （ConnectivityManager.defaultProxy，与 Go 核心同一来源）
 * 写入 Python，py 网络跟随系统代理/VPN。超时返回可读
 * 错误 JSON（线程无法强杀，源内网络请求自带超时）。
 */
object PySources {
    private val executor = Executors.newFixedThreadPool(4) { r ->
        Thread(r, "cangshu-py").apply { isDaemon = true }
    }

    private fun systemProxy(context: Context): String {
        return try {
            val connection = context.getSystemService(Context.CONNECTIVITY_SERVICE)
                as ConnectivityManager
            val proxy = connection.defaultProxy
            val host = proxy?.host.orEmpty()
            if (host.isNotEmpty() && (proxy?.port ?: 0) > 0) {
                "http://${if (host.contains(':')) "[$host]" else host}:${proxy!!.port}"
            } else ""
        } catch (_: Exception) {
            ""
        }
    }

    fun register(context: Context, messenger: BinaryMessenger) {
        val appContext = context.applicationContext
        MethodChannel(messenger, "cangshu/py").setMethodCallHandler { call, result ->
            when (call.method) {
                "call" -> {
                    val payload = call.argument<String>("payload") ?: "{}"
                    val timeoutMs = (call.argument<Number>("timeoutMs")?.toLong() ?: 60_000L)
                        .coerceIn(5_000L, 180_000L)
                    val proxy = systemProxy(appContext)
                    val future = executor.submit<String> {
                        ensureStarted(appContext)
                        val runner = Python.getInstance().getModule("py_runner")
                        runner.callAttr("set_proxy", proxy)
                        runner.callAttr("call", payload).toString()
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
