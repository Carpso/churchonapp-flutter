package com.churchonapp.churchonapp

import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMuxer

/**
 * Lossless clip extraction using the platform's own muxer/demuxer.
 *
 * Copies encoded samples between two timestamps into a new MP4 - no re-encode,
 * no ffmpeg, no server, no upload of the source. This is the R2-first clip path:
 * the master already lives in R2, the phone downloads it once, cuts locally and
 * uploads only the small highlight.
 *
 * Notes that matter:
 *  - The cut starts at the sync (keyframe) sample BEFORE `startMs`, because a
 *    video that begins on a non-keyframe decodes to garbage. The returned
 *    `actualStartMs` tells the caller where the clip really begins.
 *  - All timestamps are rebased on that first sample so audio/video stay in sync.
 */
object VideoClipper {

    data class Result(val bytesWritten: Long, val actualStartMs: Long)

    fun trim(sourcePath: String, destPath: String, startMs: Long, endMs: Long): Result {
        require(endMs > startMs) { "endMs must be greater than startMs" }

        val extractor = MediaExtractor()
        extractor.setDataSource(sourcePath)

        var videoTrack = -1
        var audioTrack = -1
        for (i in 0 until extractor.trackCount) {
            val mime = extractor.getTrackFormat(i).getString(MediaFormat.KEY_MIME) ?: continue
            if (mime.startsWith("video/") && videoTrack < 0) videoTrack = i
            else if (mime.startsWith("audio/") && audioTrack < 0) audioTrack = i
        }
        if (videoTrack < 0 && audioTrack < 0) {
            extractor.release()
            throw IllegalArgumentException("No audio or video track in source")
        }

        val selected = listOfNotNull(
            if (videoTrack >= 0) videoTrack else null,
            if (audioTrack >= 0) audioTrack else null,
        )

        val muxer = MediaMuxer(destPath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
        val muxIndex = HashMap<Int, Int>()
        try {
            for (t in selected) {
                extractor.selectTrack(t)
                muxIndex[t] = muxer.addTrack(extractor.getTrackFormat(t))
            }
            muxer.start()

            extractor.seekTo(startMs * 1000, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)

            val buffer = java.nio.ByteBuffer.allocateDirect(1 shl 20)
            val info = MediaCodec.BufferInfo()
            var baseUs = -1L
            var written = 0L

            while (true) {
                val size = extractor.readSampleData(buffer, 0)
                if (size < 0) break
                val timeUs = extractor.sampleTime
                if (timeUs < 0) break
                if (timeUs > endMs * 1000) break

                if (baseUs < 0) baseUs = timeUs

                val track = extractor.sampleTrackIndex
                val outTrack = muxIndex[track]
                if (outTrack != null) {
                    info.offset = 0
                    info.size = size
                    info.presentationTimeUs = timeUs - baseUs
                    info.flags = extractor.sampleFlags
                    muxer.writeSampleData(outTrack, buffer, info)
                    written += size
                }
                extractor.advance()
            }

            if (written == 0L) throw IllegalStateException("Nothing was written - is the range inside the video?")
            return Result(written, if (baseUs < 0) startMs else baseUs / 1000)
        } finally {
            try { muxer.stop() } catch (_: Exception) {}
            try { muxer.release() } catch (_: Exception) {}
            extractor.release()
        }
    }
}
