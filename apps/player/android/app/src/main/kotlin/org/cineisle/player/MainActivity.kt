package org.cineisle.player

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    private var hls: HlsOutputs? = null
    private var management: AppManagement? = null
    private var routes: AudioRouteEvents? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        management = AppManagement(this, flutterEngine)
        hls = HlsOutputs(applicationContext, flutterEngine)
        routes = AudioRouteEvents(applicationContext, flutterEngine)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        management?.release()
        management = null
        routes?.release()
        routes = null
        hls?.release()
        hls = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}

