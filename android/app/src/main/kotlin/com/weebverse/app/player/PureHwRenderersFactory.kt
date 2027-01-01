package com.weebverse.app.player

import android.content.Context
import android.os.Looper
import androidx.annotation.OptIn
import androidx.media3.common.MimeTypes
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.Renderer
import androidx.media3.exoplayer.mediacodec.MediaCodecInfo
import androidx.media3.exoplayer.mediacodec.MediaCodecSelector
import androidx.media3.exoplayer.text.TextOutput
import androidx.media3.exoplayer.text.TextRenderer

/**
 * Pure hardware-decoding RenderersFactory tuned for maximum power efficiency on
 * mobile SoCs (e.g. Snapdragon 8 Elite Gen 5 Adreno VPU / `c2.qti.*`).
 *
 * Software video decoders (`c2.android.*`, `OMX.google.*`, and FFmpeg extension
 * renderers) are excluded so playback uses dedicated silicon rather than CPU.
 * If a stream requires a codec unsupported in silicon (such as legacy 10-bit H.264 Hi10p),
 * ExoPlayer surfaces a renderer error so Dart falls back seamlessly to MediaKit.
 */
@OptIn(UnstableApi::class)
class PureHwRenderersFactory(
    context: Context,
    private val subtitleOffsetUsProvider: () -> Long = { 0L },
    private val onTextRendererCreated: (TextRenderer) -> Unit = {},
) : DefaultRenderersFactory(context) {

    init {
        setExtensionRendererMode(EXTENSION_RENDERER_MODE_OFF)
        setEnableDecoderFallback(false)
        setMediaCodecSelector(PureHwMediaCodecSelector)
    }

    override fun buildTextRenderers(
        context: Context,
        output: TextOutput,
        outputLooper: Looper,
        extensionRendererMode: Int,
        out: ArrayList<Renderer>,
    ) {
        val renderer = TextRenderer(
            output,
            outputLooper,
            SafeOffsetSubtitleDecoderFactory(subtitleOffsetUsProvider),
        ).apply {
            experimentalSetLegacyDecodingEnabled(true)
        }
        onTextRendererCreated(renderer)
        out.add(renderer)
    }

    private object PureHwMediaCodecSelector : MediaCodecSelector {
        override fun getDecoderInfos(
            mimeType: String,
            requiresSecureDecoder: Boolean,
            requiresTunnelingDecoder: Boolean,
        ): List<MediaCodecInfo> {
            val all = MediaCodecSelector.DEFAULT.getDecoderInfos(
                mimeType,
                requiresSecureDecoder,
                requiresTunnelingDecoder,
            )

            if (!MimeTypes.isVideo(mimeType)) {
                return all
            }

            return all
                .filter { info ->
                    val name = info.name.lowercase()
                    val isKnownSwName =
                        name.startsWith("c2.android.") ||
                        name.startsWith("omx.google.") ||
                        name.contains(".sw.") ||
                        name.contains("ffmpeg")
                    info.hardwareAccelerated && !info.softwareOnly && !isKnownSwName
                }
                .sortedByDescending { info ->
                    val name = info.name.lowercase()
                    when {
                        name.startsWith("c2.qti.") || name.startsWith("omx.qcom.") -> 3
                        name.startsWith("c2.vendor.") || name.startsWith("c2.mtk.") -> 2
                        !info.softwareOnly -> 1
                        else -> 0
                    }
                }
        }
    }
}
