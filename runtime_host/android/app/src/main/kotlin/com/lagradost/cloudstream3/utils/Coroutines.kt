package com.lagradost.cloudstream3.utils

import com.lagradost.cloudstream3.mvvm.launchSafe
import com.lagradost.cloudstream3.mvvm.logError
import kotlinx.coroutines.*
import java.util.Collections.synchronizedList

object Coroutines {
    private val safeHandler = CoroutineExceptionHandler { _, t -> logError(t) }

    fun <T> T.main(work: suspend ((T) -> Unit)): Job {
        val value = this
        return CoroutineScope(SupervisorJob() + Dispatchers.Main + safeHandler).launchSafe {
            work(value)
        }
    }

    fun <T> T.ioSafe(work: suspend (CoroutineScope.(T) -> Unit)): Job {
        val value = this
        return CoroutineScope(SupervisorJob() + Dispatchers.IO + safeHandler).launchSafe {
            work(value)
        }
    }

    suspend fun <T, V> V.ioWorkSafe(work: suspend (CoroutineScope.(V) -> T)): T? {
        val value = this
        return withContext(Dispatchers.IO) {
            try {
                work(value)
            } catch (t: Throwable) {
                if (t is CancellationException) throw t
                logError(t)
                null
            }
        }
    }

    suspend fun <T, V> V.ioWork(work: suspend (CoroutineScope.(V) -> T)): T {
        val value = this
        return withContext(Dispatchers.IO) {
            work(value)
        }
    }

    suspend fun <T, V> V.mainWork(work: suspend (CoroutineScope.(V) -> T)): T {
        val value = this
        return withContext(Dispatchers.Main) {
            work(value)
        }
    }

    fun runOnMainThread(work: (() -> Unit)) {
        CoroutineScope(SupervisorJob() + Dispatchers.Main + safeHandler).launch {
            try {
                work()
            } catch (t: Throwable) {
                logError(t)
            }
        }
    }

    /**
     * Safe to add and remove how you want.
     * If you want to iterate over the list then you need to do:
     * list.withLock { code here }
     */
    fun <T> atomicListOf(vararg items: T): AtomicMutableList<T> {
        return AtomicMutableList(items.toMutableList())
    }

    /**
     * Safe to add and remove how you want.
     * If you want to iterate over the list then you need to do:
     * synchronized(list) { code here }
     */
    fun <T> threadSafeListOf(vararg items: T): MutableList<T> {
        return atomicListOf(*items)
    }
}
