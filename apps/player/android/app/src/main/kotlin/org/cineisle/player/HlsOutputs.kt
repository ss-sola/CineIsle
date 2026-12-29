package org.cineisle.player

import android.content.Context
import android.net.Uri
import android.os.Handler
import android.os.Looper
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.VideoSize
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.datasource.ResolvingDataSource
import androidx.media3.datasource.HttpDataSource
import androidx.media3.exoplayer.upstream.DefaultLoadErrorHandlingPolicy
import androidx.media3.exoplayer.upstream.LoadErrorHandlingPolicy
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.hls.HlsMediaSource
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import java.io.IOException

/// Flutter keeps the visible item while its replacement opens. Native
/// sessions are isolated by id, and may only read their own loopback URLs.
@androidx.annotation.OptIn(UnstableApi::class)
internal class HlsOutputs(private val context: Context, private val engine: FlutterEngine) {
    private val channel = MethodChannel(engine.dartExecutor.binaryMessenger, "cineisle/hls")
    private val sessions = mutableMapOf<Long, Output>()
    private val entry = Regex("^/([A-Za-z0-9_-]{32})/[0-9]+[.]m3u8$")
    private val resource = Regex("^[0-9]+[.](m3u8|ts|mp4|m4s|aac|vtt|key)$")

    init {
        channel.setMethodCallHandler(::handle)
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        val id = call.argument<Number>("id")?.toLong()
        if (id == null) {
            result.error("INVALID_ARGUMENT", null, null)
            return
        }
        try {
            if (call.method == "open") {
                val uri = Uri.parse(requireNotNull(call.argument<String>("uri")))
                val match = requireNotNull(entry.matchEntire(uri.encodedPath.orEmpty()))
                val prefix = "/${match.groupValues[1]}/"
                require(uri.scheme == "http" && uri.port in 1..65535)
                require(uri.encodedAuthority == "127.0.0.1:${uri.port}" && uri.query == null && uri.fragment == null)
                require(id !in sessions && sessions.size < 2)
                val factory = DefaultHttpDataSource.Factory()
                    .setConnectTimeoutMs(8000).setReadTimeoutMs(20000)
                    .setAllowCrossProtocolRedirects(false)
                val checked = ResolvingDataSource.Factory(factory) { spec ->
                    val next = spec.uri
                    val path = next.encodedPath.orEmpty()
                    if (next.scheme != uri.scheme || next.encodedAuthority != uri.encodedAuthority ||
                        next.query != null || next.fragment != null ||
                        !path.startsWith(prefix) || !resource.matches(path.removePrefix(prefix))) {
                        throw IOException("Resource outside playback session")
                    }
                    // Some origins always serve segments with HTTP 206.
                    // Ask for the full range explicitly. Media3 generates its
                    // own Range for seeks and byte-range playlist entries.
                    if (spec.position == 0L && spec.length == C.LENGTH_UNSET.toLong() &&
                        (path.endsWith(".ts") || path.endsWith(".m4s")) &&
                        spec.httpRequestHeaders.keys.none { it.equals("Range", ignoreCase = true) }) {
                        spec.withAdditionalHeaders(mapOf("Range" to "bytes=0-"))
                    } else spec
                }
                val media = HlsMediaSource.Factory(checked)
                    .setAllowChunklessPreparation(true)
                    .setLoadErrorHandlingPolicy(object : DefaultLoadErrorHandlingPolicy(1) {
                        override fun getRetryDelayMsFor(info: LoadErrorHandlingPolicy.LoadErrorInfo): Long {
                            // Leave expired-link handling to the session. Retrying
                            // the identical 4xx response here compounds latency.
                            val status = (info.exception as? HttpDataSource.InvalidResponseCodeException)?.responseCode
                            if ((status != null && status in 400..499) || info.errorCount > 1) {
                                return C.TIME_UNSET
                            }
                            return super.getRetryDelayMsFor(info)
                        }
                    })
                    .createMediaSource(MediaItem.fromUri(uri))
                val buffer = DefaultLoadControl.Builder()
                    .setBufferDurationsMs(6000, 20000, 350, 1200)
                    .build()
                val player = ExoPlayer.Builder(context).setLoadControl(buffer).build()
                val texture = try {
                    engine.renderer.createSurfaceProducer()
                } catch (e: Exception) {
                    player.release()
                    throw e
                }
                val output = Output(id, texture, player)
                sessions[id] = output
                output.attach()
                val start = (call.argument<Number>("position")?.toLong() ?: 0L).coerceAtLeast(0L)
                if (start > 0L) player.setMediaSource(media, start) else player.setMediaSource(media)
                player.setPlaybackSpeed(call.argument<Number>("rate")?.toFloat() ?: 1f)
                player.volume = 0f
                player.playWhenReady = true
                player.prepare()
                result.success(texture.id())
                return
            }
            val output = sessions[id]
            if (output == null) {
                result.success(null)
                return
            }
            val player = output.player
            when (call.method) {
                "release" -> sessions.remove(id)?.close()
                "volume" -> {
                    val gain = requireNotNull(call.argument<Number>("gain")).toFloat()
                    require(gain.isFinite())
                    player.volume = gain.coerceIn(0f, 1f)
                }
                "play" -> if (call.argument<Boolean>("on") == true) player.play() else player.pause()
                "seek" -> output.seek(
                    requireNotNull(call.argument<Number>("position")).toLong().coerceAtLeast(0L),
                    call.argument<Number>("sequence")?.toLong() ?: 0L
                )
                "rate" -> player.setPlaybackSpeed(requireNotNull(call.argument<Number>("rate")).toFloat())
                else -> { result.notImplemented(); return }
            }
            result.success(null)
        } catch (_: Exception) {
            if (call.method == "open") sessions.remove(id)?.close()
            result.error("MEDIA_UNPLAYABLE", null, null)
        }
    }

    fun release() {
        channel.setMethodCallHandler(null)
        sessions.values.forEach { it.close() }
        sessions.clear()
    }

    private inner class Output(
        private val id: Long,
        private val surface: TextureRegistry.SurfaceProducer,
        val player: ExoPlayer,
    ) : Player.Listener, TextureRegistry.SurfaceProducer.Callback {
        private val handler = Handler(Looper.getMainLooper())
        private var closed = false
        private var rendered = false
        private var seekSequence = 0L
        private var confirmedSequence = 0L
        private var presentedPosition = -1L
        private val frameCounter = java.util.concurrent.atomic.AtomicLong(0L)
        private var seekBoundary = 0L
        private var observed = 0L

        fun seek(ms: Long, sequence: Long) {
            seekSequence = sequence
            seekBoundary = frameCounter.get()
            presentedPosition = -1L
            handler.removeCallbacks(tick)
            player.seekTo(ms)
            handler.post(tick)
        }
        private var videoWidth = 0
        private var videoHeight = 0
        private var pixelRatio = 1f
        private var failed = false
        private val tick = object : Runnable {
            override fun run() {
                if (closed || failed) return
                state()
                handler.postDelayed(this, if (confirmedSequence != seekSequence) 80L else if (rendered) 200L else 500L)
            }
        }

        fun attach() {
            surface.setCallback(this)
            player.setVideoSurface(surface.surface)
            // Renderer callbacks run on the playback thread. Only sample
            // the public player clock on the main thread after a new frame.
            player.setVideoFrameMetadataListener { _, _, _, _ -> frameCounter.incrementAndGet() }
            player.addListener(this)
            handler.post(tick)
        }

        override fun onSurfaceAvailable() {
            if (!closed) player.setVideoSurface(surface.surface)
        }

        override fun onSurfaceCleanup() {
            if (!closed) player.clearVideoSurface()
        }

        override fun onVideoSizeChanged(size: VideoSize) {
            if (closed || size.width <= 0 || size.height <= 0) return
            videoWidth = size.width
            videoHeight = size.height
            pixelRatio = size.pixelWidthHeightRatio
            state()
        }

        override fun onRenderedFirstFrame() {
            rendered = true
            frameCounter.incrementAndGet()
            state()
        }

        override fun onEvents(player: Player, events: Player.Events) {
            if (events.containsAny(Player.EVENT_PLAYBACK_STATE_CHANGED,
                    Player.EVENT_IS_PLAYING_CHANGED, Player.EVENT_POSITION_DISCONTINUITY)) state()
        }

        override fun onPlayerError(error: PlaybackException) {
            failed = true
            // Never send native exception messages, addresses or headers.
            state(error.errorCode)
        }

        private fun state(code: Int? = null) {
            if (closed || (failed && code == null)) return
            val duration = player.duration
            val count = frameCounter.get()
            if (rendered && player.playbackState == Player.STATE_READY &&
                count > seekBoundary && count != observed) {
                observed = count
                confirmedSequence = seekSequence
                presentedPosition = player.currentPosition
            }
            channel.invokeMethod("state", mapOf(
                "presentedMs" to presentedPosition, "presentedSequence" to confirmedSequence,
                "id" to id, "frame" to rendered, "width" to videoWidth, "height" to videoHeight,
                "pixelRatio" to pixelRatio.toDouble(), "position" to player.currentPosition,
                "duration" to if (duration == C.TIME_UNSET) 0L else duration,
                "buffered" to player.bufferedPosition.coerceAtLeast(0L),
                "playing" to player.isPlaying, "ended" to (player.playbackState == Player.STATE_ENDED),
                "buffering" to (player.playbackState == Player.STATE_BUFFERING),
                "error" to code,
            ))
        }

        fun close() {
            if (closed) return
            closed = true
            handler.removeCallbacks(tick)
            surface.setCallback(null)
            player.removeListener(this)
            player.release()
            surface.release()
        }
    }
}

