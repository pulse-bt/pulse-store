package com.pulsebt.android

import android.content.Context
import android.graphics.Bitmap
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.util.Base64
import androidx.annotation.OptIn
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.util.UnstableApi
import androidx.media3.effect.Presentation
import androidx.media3.transformer.Composition
import androidx.media3.transformer.DefaultEncoderFactory
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.EditedMediaItemSequence
import androidx.media3.transformer.Effects
import androidx.media3.transformer.ExportException
import androidx.media3.transformer.ExportResult
import androidx.media3.transformer.Transformer
import androidx.media3.transformer.VideoEncoderSettings
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.UUID
import kotlin.coroutines.resume

class ClipInfo(val preview: String?, val w: Int, val h: Int, val duration: Double)

object VideoMaker {
    fun temp(context: Context) = File(context.cacheDir, UUID.randomUUID().toString())

    /** 720p H.264, with a lower bitrate when a long video would not fit into the limit. Null when this phone cannot do it. */
    @OptIn(UnstableApi::class)
    suspend fun compress(context: Context, uri: Uri): File? {
        val info = withContext(Dispatchers.IO) { describe { it.setDataSource(context, uri) } } ?: return null
        val short = minOf(info.w, info.h).coerceAtLeast(1)
        val height = (info.h * minOf(1f, 720f / short)).toInt() / 2 * 2
        val fits = (90L * 8_000_000 / info.duration.coerceAtLeast(1.0)).toLong() - 128_000
        val bitrate = fits.coerceIn(300_000, 2_500_000).toInt()
        val target = temp(context)
        return withContext(Dispatchers.Main) {
            suspendCancellableCoroutine { wait ->
                val transformer = Transformer.Builder(context)
                    .setVideoMimeType(MimeTypes.VIDEO_H264)
                    .setAudioMimeType(MimeTypes.AUDIO_AAC)
                    .setEncoderFactory(
                        DefaultEncoderFactory.Builder(context)
                            .setRequestedVideoEncoderSettings(VideoEncoderSettings.Builder().setBitrate(bitrate).build()).build()
                    )
                    .addListener(object : Transformer.Listener {
                        override fun onCompleted(composition: Composition, exportResult: ExportResult) {
                            if (wait.isActive) wait.resume(target)
                        }

                        override fun onError(composition: Composition, exportResult: ExportResult, exportException: ExportException) {
                            target.delete()
                            if (wait.isActive) wait.resume(null)
                        }
                    }).build()
                val item = EditedMediaItem.Builder(MediaItem.fromUri(uri))
                    .setEffects(Effects(emptyList(), listOf(Presentation.createForHeight(maxOf(2, height))))).build()
                val film = Composition.Builder(EditedMediaItemSequence(item))
                    .setHdrMode(Composition.HDR_MODE_TONE_MAP_HDR_TO_SDR_USING_OPEN_GL).build()
                wait.invokeOnCancellation { transformer.cancel() }
                try {
                    transformer.start(film, target.path)
                } catch (_: Exception) {
                    if (wait.isActive) wait.resume(null)
                }
            }
        }
    }

    fun describe(file: File): ClipInfo? = describe { it.setDataSource(file.path) }

    private fun describe(open: (MediaMetadataRetriever) -> Unit): ClipInfo? {
        val meta = MediaMetadataRetriever()
        return try {
            open(meta)
            fun number(key: Int) = meta.extractMetadata(key)?.toLongOrNull() ?: 0L
            val turned = number(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION) % 180 != 0L
            val w = number(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH).toInt()
            val h = number(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT).toInt()
            val duration = number(MediaMetadataRetriever.METADATA_KEY_DURATION) / 1000.0
            val frame = meta.getFrameAtTime((minOf(0.3, duration / 2) * 1_000_000).toLong())?.let { full ->
                val scale = minOf(1f, 480f / maxOf(full.width, full.height))
                val small = Bitmap.createScaledBitmap(full, maxOf(1, (full.width * scale).toInt()), maxOf(1, (full.height * scale).toInt()), true)
                val out = ByteArrayOutputStream()
                small.compress(Bitmap.CompressFormat.JPEG, 60, out)
                Base64.encodeToString(out.toByteArray(), Base64.NO_WRAP)
            }
            if (w == 0 || h == 0) null else ClipInfo(frame, if (turned) h else w, if (turned) w else h, duration)
        } catch (_: Exception) {
            null
        } finally {
            meta.release()
        }
    }
}
