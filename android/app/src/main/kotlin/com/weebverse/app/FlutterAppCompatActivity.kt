package com.weebverse.app

import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.graphics.Color
import android.graphics.drawable.ColorDrawable
import android.os.Build
import android.os.Bundle
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.widget.FrameLayout
import androidx.appcompat.app.AppCompatActivity
import io.flutter.embedding.android.FlutterActivityLaunchConfigs
import io.flutter.embedding.android.FlutterActivityLaunchConfigs.BackgroundMode
import io.flutter.embedding.android.FlutterEngineConfigurator
import io.flutter.embedding.android.FlutterEngineProvider
import io.flutter.embedding.android.FlutterFragment
import io.flutter.embedding.android.RenderMode
import io.flutter.embedding.android.TransparencyMode
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterShellArgs
import io.flutter.embedding.engine.plugins.util.GeneratedPluginRegister
import io.flutter.plugin.platform.PlatformPlugin

/**
 * An [AppCompatActivity]-backed host for Flutter so in-process CloudStream extensions
 * that require `AppCompatActivity` / `supportFragmentManager` (such as Cloudflare
 * solvers and Material/Compose settings dialogs) work natively inside WeebVerse.
 */
open class FlutterAppCompatActivity : AppCompatActivity(),
    FlutterEngineProvider,
    FlutterEngineConfigurator {

    companion object {
        val FRAGMENT_CONTAINER_ID: Int = View.generateViewId()
        private const val TAG_FLUTTER_FRAGMENT = "flutter_fragment"

        private const val DART_ENTRYPOINT_META_DATA_KEY = "io.flutter.Entrypoint"
        private const val DART_ENTRYPOINT_URI_META_DATA_KEY = "io.flutter.EntrypointUri"
        private const val INITIAL_ROUTE_META_DATA_KEY = "io.flutter.InitialRoute"
        private const val NORMAL_THEME_META_DATA_KEY = "io.flutter.embedding.android.NormalTheme"

        private const val EXTRA_DART_ENTRYPOINT = "dart_entrypoint"
        private const val EXTRA_INITIAL_ROUTE = "route"
        private const val EXTRA_BACKGROUND_MODE = "background_mode"
        private const val EXTRA_CACHED_ENGINE_ID = "cached_engine_id"
        private const val EXTRA_DART_ENTRYPOINT_ARGS = "dart_entrypoint_args"
        private const val EXTRA_CACHED_ENGINE_GROUP_ID = "cached_engine_group_id"
        private const val EXTRA_DESTROY_ENGINE_WITH_ACTIVITY = "destroy_engine_with_activity"

        private const val DEFAULT_DART_ENTRYPOINT = "main"
        private const val DEFAULT_INITIAL_ROUTE = "/"
        private val DEFAULT_BACKGROUND_MODE = BackgroundMode.opaque.name
    }

    protected var flutterFragment: FlutterFragment? = null

    val flutterEngine: FlutterEngine?
        get() = flutterFragment?.flutterEngine

    override fun onCreate(savedInstanceState: Bundle?) {
        switchLaunchThemeForNormalTheme()
        flutterFragment = retrieveExistingFlutterFragmentIfPossible()

        super.onCreate(savedInstanceState)

        configureWindowForTransparency()
        setContentView(createFragmentContainer())
        configureStatusBarForFullscreenFlutterExperience()
        ensureFlutterFragmentCreated()
    }

    private fun switchLaunchThemeForNormalTheme() {
        try {
            val metaData = getMetaData()
            if (metaData != null) {
                val normalThemeRid = metaData.getInt(NORMAL_THEME_META_DATA_KEY, -1)
                if (normalThemeRid != -1) {
                    setTheme(normalThemeRid)
                }
            }
        } catch (_: PackageManager.NameNotFoundException) {}
    }

    private fun configureWindowForTransparency() {
        if (getBackgroundMode() == BackgroundMode.transparent) {
            window.setBackgroundDrawable(ColorDrawable(Color.TRANSPARENT))
        }
    }

    private fun createFragmentContainer(): View {
        return provideRootLayout(this).apply {
            id = FRAGMENT_CONTAINER_ID
            layoutParams = ViewGroup.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            )
        }
    }

    private fun retrieveExistingFlutterFragmentIfPossible(): FlutterFragment? {
        return supportFragmentManager.findFragmentByTag(TAG_FLUTTER_FRAGMENT) as? FlutterFragment
    }

    private fun ensureFlutterFragmentCreated() {
        if (flutterFragment == null) {
            flutterFragment = retrieveExistingFlutterFragmentIfPossible()
        }
        if (flutterFragment == null) {
            val fragment = createFlutterFragment()
            flutterFragment = fragment
            supportFragmentManager
                .beginTransaction()
                .add(FRAGMENT_CONTAINER_ID, fragment, TAG_FLUTTER_FRAGMENT)
                .commit()
        }
    }

    protected open fun createFlutterFragment(): FlutterFragment {
        val backgroundMode = getBackgroundMode()
        val renderMode = getRenderMode()
        val transparencyMode = if (backgroundMode == BackgroundMode.opaque) {
            TransparencyMode.opaque
        } else {
            TransparencyMode.transparent
        }
        val shouldDelayFirstAndroidViewDraw = renderMode == RenderMode.surface
        val shouldAutomaticallyHandleOnBackPressed = true

        val cachedEngineId = getCachedEngineId()
        if (cachedEngineId != null) {
            return FlutterFragment.withCachedEngine(cachedEngineId)
                .renderMode(renderMode)
                .transparencyMode(transparencyMode)
                .handleDeeplinking(shouldHandleDeeplinking())
                .shouldAttachEngineToActivity(shouldAttachEngineToActivity())
                .destroyEngineWithFragment(shouldDestroyEngineWithHost())
                .shouldDelayFirstAndroidViewDraw(shouldDelayFirstAndroidViewDraw)
                .shouldAutomaticallyHandleOnBackPressed(shouldAutomaticallyHandleOnBackPressed)
                .build()
        }

        val cachedEngineGroupId = getCachedEngineGroupId()
        if (cachedEngineGroupId != null) {
            return FlutterFragment.withNewEngineInGroup(cachedEngineGroupId)
                .dartEntrypoint(getDartEntrypointFunctionName())
                .apply {
                    getInitialRoute()?.let { initialRoute(it) }
                }
                .handleDeeplinking(shouldHandleDeeplinking())
                .renderMode(renderMode)
                .transparencyMode(transparencyMode)
                .shouldAttachEngineToActivity(shouldAttachEngineToActivity())
                .shouldDelayFirstAndroidViewDraw(shouldDelayFirstAndroidViewDraw)
                .shouldAutomaticallyHandleOnBackPressed(shouldAutomaticallyHandleOnBackPressed)
                .build()
        }

        return FlutterFragment.withNewEngine()
            .dartEntrypoint(getDartEntrypointFunctionName())
            .apply {
                getDartEntrypointLibraryUri()?.let { dartLibraryUri(it) }
                getDartEntrypointArgs()?.let { dartEntrypointArgs(it) }
                getInitialRoute()?.let { initialRoute(it) }
                getAppBundlePath()?.let { appBundlePath(it) }
            }
            .flutterShellArgs(FlutterShellArgs.fromIntent(intent))
            .handleDeeplinking(shouldHandleDeeplinking())
            .renderMode(renderMode)
            .transparencyMode(transparencyMode)
            .shouldAttachEngineToActivity(shouldAttachEngineToActivity())
            .shouldDelayFirstAndroidViewDraw(shouldDelayFirstAndroidViewDraw)
            .shouldAutomaticallyHandleOnBackPressed(shouldAutomaticallyHandleOnBackPressed)
            .build()
    }

    @Suppress("DEPRECATION")
    private fun configureStatusBarForFullscreenFlutterExperience() {
        val win = window
        win.addFlags(WindowManager.LayoutParams.FLAG_DRAWS_SYSTEM_BAR_BACKGROUNDS)
        if (Build.VERSION.SDK_INT < 35) {
            win.statusBarColor = 0x40000000
        }
        win.decorView.systemUiVisibility = PlatformPlugin.DEFAULT_SYSTEM_UI
    }

    override fun onPostResume() {
        super.onPostResume()
        flutterFragment?.onPostResume()
    }

    override fun onNewIntent(intent: Intent) {
        flutterFragment?.onNewIntent(intent)
        super.onNewIntent(intent)
    }

    @Deprecated("Deprecated in Java")
    @Suppress("DEPRECATION", "MissingSuperCall")
    override fun onBackPressed() {
        if (supportFragmentManager.backStackEntryCount > 0) {
            super.onBackPressed()
            return
        }
        flutterFragment?.onBackPressed()
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        flutterFragment?.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        flutterFragment?.onUserLeaveHint()
    }

    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        flutterFragment?.onTrimMemory(level)
    }

    @Deprecated("Deprecated in Java")
    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        flutterFragment?.onActivityResult(requestCode, resultCode, data)
    }

    open fun shouldDestroyEngineWithHost(): Boolean {
        return intent.getBooleanExtra(EXTRA_DESTROY_ENGINE_WITH_ACTIVITY, false)
    }

    protected open fun shouldAttachEngineToActivity(): Boolean = true

    protected open fun shouldHandleDeeplinking(): Boolean {
        return try {
            FlutterActivityLaunchConfigs.deepLinkEnabled(getMetaData())
        } catch (_: PackageManager.NameNotFoundException) {
            false
        }
    }

    override fun provideFlutterEngine(context: Context): FlutterEngine? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        GeneratedPluginRegister.registerGeneratedPlugins(flutterEngine)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {}

    protected open fun getAppBundlePath(): String? {
        if (isDebuggable() && Intent.ACTION_RUN == intent.action) {
            val appBundlePath = intent.dataString
            if (appBundlePath != null) {
                return appBundlePath
            }
        }
        return null
    }

    @Throws(PackageManager.NameNotFoundException::class)
    protected open fun getMetaData(): Bundle? {
        val activityInfo = packageManager.getActivityInfo(componentName, PackageManager.GET_META_DATA)
        return activityInfo.metaData
    }

    open fun getDartEntrypointFunctionName(): String {
        return try {
            getMetaData()?.getString(DART_ENTRYPOINT_META_DATA_KEY) ?: DEFAULT_DART_ENTRYPOINT
        } catch (_: PackageManager.NameNotFoundException) {
            DEFAULT_DART_ENTRYPOINT
        }
    }

    @Suppress("UNCHECKED_CAST", "DEPRECATION")
    open fun getDartEntrypointArgs(): List<String>? {
        return intent.getSerializableExtra(EXTRA_DART_ENTRYPOINT_ARGS) as? List<String>
    }

    open fun getDartEntrypointLibraryUri(): String? {
        return try {
            getMetaData()?.getString(DART_ENTRYPOINT_URI_META_DATA_KEY)
        } catch (_: PackageManager.NameNotFoundException) {
            null
        }
    }

    protected open fun getInitialRoute(): String? {
        if (intent.hasExtra(EXTRA_INITIAL_ROUTE)) {
            return intent.getStringExtra(EXTRA_INITIAL_ROUTE)
        }
        return try {
            getMetaData()?.getString(INITIAL_ROUTE_META_DATA_KEY)
        } catch (_: PackageManager.NameNotFoundException) {
            null
        }
    }

    protected open fun getCachedEngineId(): String? {
        return intent.getStringExtra(EXTRA_CACHED_ENGINE_ID)
    }

    protected open fun getCachedEngineGroupId(): String? {
        return intent.getStringExtra(EXTRA_CACHED_ENGINE_GROUP_ID)
    }

    protected open fun getBackgroundMode(): BackgroundMode {
        return if (intent.hasExtra(EXTRA_BACKGROUND_MODE)) {
            BackgroundMode.valueOf(
                intent.getStringExtra(EXTRA_BACKGROUND_MODE) ?: DEFAULT_BACKGROUND_MODE,
            )
        } else {
            BackgroundMode.opaque
        }
    }

    protected open fun getRenderMode(): RenderMode {
        return if (getBackgroundMode() == BackgroundMode.opaque) {
            RenderMode.surface
        } else {
            RenderMode.texture
        }
    }

    private fun isDebuggable(): Boolean {
        return (applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0
    }

    protected open fun provideRootLayout(context: Context): FrameLayout {
        return FrameLayout(context)
    }
}
