package com.example.airline_crew_demo

import android.view.KeyEvent
import com.voiceassistant.flutter.VoiceAssistantFlutterPlugin
import io.flutter.embedding.android.FlutterActivity

class MainActivity : FlutterActivity() {
  override fun dispatchKeyEvent(event: KeyEvent): Boolean {
    if (VoiceAssistantFlutterPlugin.dispatchKeyEvent(event)) {
      return true
    }
    return super.dispatchKeyEvent(event)
  }
}
