package com.weebverse.extension_bridge

import android.app.Application
import android.os.Looper
import com.weebverse.extension_bridge.logger.Logger
import com.lagradost.cloudstream3.AcraApplication
import com.lagradost.cloudstream3.CloudStreamApp
import com.lagradost.cloudstream3.utils.DataStore
import org.koin.core.context.GlobalContext
import org.koin.core.context.startKoin
import org.koin.dsl.module
import org.koin.mp.KoinPlatformTools
import xyz.nulldev.androidcompat.androidimpl.CustomContext
import xyz.nulldev.androidcompat.xyz.nulldev.androidcompat.androidCompatModule
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

actual object PlatformInit {
    actual fun initializeAndroid(context: Any) {
    }

    actual fun initializeDesktop(basePath: String) {
        val root = File(basePath).also(File::mkdirs)
        if (java.net.CookieHandler.getDefault() == null) {
            java.net.CookieHandler.setDefault(
                java.net.CookieManager(null, java.net.CookiePolicy.ACCEPT_ALL)
            )
        }
        CommonDesktopApi.init(root.absolutePath)

        if (GlobalContext.getOrNull() != null) {
            Logger.log("Koin already started")
            return
        }

        val application = object : Application() {}

        val looperLatch = CountDownLatch(1)
        Thread {
            try {
                Looper.prepareMainLooper()
            } finally {
                looperLatch.countDown()
            }
            Looper.loop()
        }.apply {
            name = "AndroidMainLooper"
            isDaemon = true
            start()
        }
        looperLatch.await(5, TimeUnit.SECONDS)

        startKoin {
            modules(
                module {
                    single<Application> { application }
                },
                androidCompatModule(root),
            )
        }

        val customContext: CustomContext =
            KoinPlatformTools.defaultContext().get().get()

        application.attach(customContext)
        application.onCreate()

        DataStore.init(application)
        AcraApplication.context = application
        CloudStreamApp.context = application
        com.lagradost.cloudstream3.MainActivity.context = application

    }
}