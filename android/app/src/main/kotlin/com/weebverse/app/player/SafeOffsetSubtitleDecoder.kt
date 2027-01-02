package com.weebverse.app.player

import android.util.Log
import androidx.annotation.OptIn
import androidx.media3.common.C
import androidx.media3.common.Format
import androidx.media3.common.text.Cue
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.text.SubtitleDecoderFactory
import androidx.media3.extractor.text.SubtitleDecoder
import androidx.media3.extractor.text.SubtitleInputBuffer
import androidx.media3.extractor.text.SubtitleOutputBuffer

/**
 * Wraps Media3's default [SubtitleDecoderFactory] to:
 * 1. Never crash playback or blank the video surface on malformed/unsupported subtitles.
 * 2. Apply live subtitle timing offsets (`offsetUsProvider()`) without rebuilding MediaSource.
 */
@OptIn(UnstableApi::class)
class SafeOffsetSubtitleDecoderFactory(
    private val offsetUsProvider: () -> Long,
) : SubtitleDecoderFactory {

    override fun supportsFormat(format: Format): Boolean {
        return try {
            SubtitleDecoderFactory.DEFAULT.supportsFormat(format)
        } catch (_: Throwable) {
            false
        }
    }

    override fun createDecoder(format: Format): SubtitleDecoder {
        val delegate = try {
            SubtitleDecoderFactory.DEFAULT.createDecoder(format)
        } catch (t: Throwable) {
            Log.w(TAG, "Failed creating subtitle decoder for ${format.sampleMimeType}: ${t.message}")
            return NoOpSubtitleDecoder()
        }
        return SafeOffsetSubtitleDecoder(delegate, offsetUsProvider)
    }

    private class SafeOffsetSubtitleDecoder(
        private val delegate: SubtitleDecoder,
        private val offsetUsProvider: () -> Long,
    ) : SubtitleDecoder {

        override fun getName(): String = "SafeOffset(${delegate.name})"

        override fun setPositionUs(positionUs: Long) {
            try {
                val shifted = (positionUs - offsetUsProvider()).coerceAtLeast(0L)
                delegate.setPositionUs(shifted)
            } catch (t: Throwable) {
                Log.w(TAG, "Subtitle setPositionUs failed: ${t.message}")
            }
        }

        override fun setOutputStartTimeUs(outputStartTimeUs: Long) {
            try {
                delegate.setOutputStartTimeUs(outputStartTimeUs)
            } catch (t: Throwable) {
                Log.w(TAG, "Subtitle setOutputStartTimeUs failed: ${t.message}")
            }
        }

        override fun dequeueInputBuffer(): SubtitleInputBuffer? {
            return try {
                delegate.dequeueInputBuffer()
            } catch (t: Throwable) {
                Log.w(TAG, "Subtitle dequeueInputBuffer failed: ${t.message}")
                null
            }
        }

        override fun queueInputBuffer(inputBuffer: SubtitleInputBuffer) {
            try {
                delegate.queueInputBuffer(inputBuffer)
            } catch (t: Throwable) {
                Log.w(TAG, "Subtitle queueInputBuffer failed: ${t.message}")
                try {
                    delegate.flush()
                } catch (_: Throwable) {}
            }
        }

        override fun dequeueOutputBuffer(): SubtitleOutputBuffer? {
            return try {
                val out = delegate.dequeueOutputBuffer() ?: return null
                // Never wrap end-of-stream buffers: dropping BUFFER_FLAG_END_OF_STREAM causes
                // TextRenderer to release the active subtitle track immediately and output empty
                // cues forever for single-sample external subtitles (SRT/VTT/ASS/SSA/TTML).
                if (out.isEndOfStream) {
                    return out
                }
                OffsetSubtitleOutputBuffer(out, offsetUsProvider)
            } catch (t: Throwable) {
                Log.w(TAG, "Subtitle dequeueOutputBuffer failed (swallowed to protect playback): ${t.message}")
                try {
                    delegate.flush()
                } catch (_: Throwable) {}
                null
            }
        }

        override fun flush() {
            try {
                delegate.flush()
            } catch (t: Throwable) {
                Log.w(TAG, "Subtitle flush failed: ${t.message}")
            }
        }

        override fun release() {
            try {
                delegate.release()
            } catch (_: Throwable) {}
        }
    }

    private class OffsetSubtitleOutputBuffer(
        private val delegate: SubtitleOutputBuffer,
        private val offsetUsProvider: () -> Long,
    ) : SubtitleOutputBuffer() {

        init {
            val offsetUs = offsetUsProvider()
            this.timeUs = (delegate.timeUs + offsetUs).coerceAtLeast(0L)
            this.skippedOutputBufferCount = delegate.skippedOutputBufferCount
            this.shouldBeSkipped = delegate.shouldBeSkipped
            var copiedFlags = 0
            if (delegate.isKeyFrame) copiedFlags = copiedFlags or C.BUFFER_FLAG_KEY_FRAME
            if (delegate.isFirstSample) copiedFlags = copiedFlags or C.BUFFER_FLAG_FIRST_SAMPLE
            if (delegate.isLastSample) copiedFlags = copiedFlags or C.BUFFER_FLAG_LAST_SAMPLE
            if (delegate.hasSupplementalData()) copiedFlags = copiedFlags or C.BUFFER_FLAG_HAS_SUPPLEMENTAL_DATA
            if (delegate.notDependedOn()) copiedFlags = copiedFlags or C.BUFFER_FLAG_NOT_DEPENDED_ON
            if (delegate.isEndOfStream) copiedFlags = copiedFlags or C.BUFFER_FLAG_END_OF_STREAM
            if (copiedFlags != 0) {
                this.setFlags(copiedFlags)
            }
        }

        override fun getEventTimeCount(): Int {
            return try {
                delegate.eventTimeCount
            } catch (_: Throwable) {
                0
            }
        }

        override fun getEventTime(index: Int): Long {
            return try {
                (delegate.getEventTime(index) + offsetUsProvider()).coerceAtLeast(0L)
            } catch (_: Throwable) {
                Long.MAX_VALUE
            }
        }

        override fun getNextEventTimeIndex(timeUs: Long): Int {
            return try {
                delegate.getNextEventTimeIndex(timeUs - offsetUsProvider())
            } catch (_: Throwable) {
                C.INDEX_UNSET
            }
        }

        override fun getCues(timeUs: Long): List<Cue> {
            return try {
                delegate.getCues(timeUs - offsetUsProvider())
            } catch (t: Throwable) {
                Log.w(TAG, "Subtitle getCues failed: ${t.message}")
                emptyList()
            }
        }

        override fun release() {
            try {
                delegate.release()
            } catch (_: Throwable) {}
        }

        override fun clear() {
            super.clear()
            try {
                delegate.clear()
            } catch (_: Throwable) {}
        }
    }

    private class NoOpSubtitleDecoder : SubtitleDecoder {
        override fun getName(): String = "NoOpSubtitleDecoder"
        override fun setPositionUs(positionUs: Long) {}
        override fun setOutputStartTimeUs(outputStartTimeUs: Long) {}
        override fun dequeueInputBuffer(): SubtitleInputBuffer? = null
        override fun queueInputBuffer(inputBuffer: SubtitleInputBuffer) {}
        override fun dequeueOutputBuffer(): SubtitleOutputBuffer? = null
        override fun flush() {}
        override fun release() {}
    }

    companion object {
        private const val TAG = "WeebVerseSubDecoder"
    }
}
