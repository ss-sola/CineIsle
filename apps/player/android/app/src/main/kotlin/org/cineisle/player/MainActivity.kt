package org.cineisle.player

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    private var hls: HlsOutputs? = null
    private var routes: AudioRouteEvents? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        hls = HlsOutputs(applicationContext, flutterEngine)
        routes = AudioRouteEvents(applicationContext, flutterEngine)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        routes?.release()
        routes = null
        hls?.release()
        hls = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}

