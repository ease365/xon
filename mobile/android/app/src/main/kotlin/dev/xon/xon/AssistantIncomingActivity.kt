package dev.xon.xon

import android.app.Activity
import android.app.KeyguardManager
import android.app.NotificationManager
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.WindowManager
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView

class AssistantIncomingActivity : Activity() {
    private val handler = Handler(Looper.getMainLooper())
    private lateinit var callId: String
    private val check = object : Runnable {
        override fun run() {
            if (AssistantStandbyService.currentCall(callId)) handler.postDelayed(this, 500)
            else finish()
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        callId = intent.getStringExtra(AssistantStandbyService.CALL_ID).orEmpty()
        if (!AssistantStandbyService.currentCall(callId)) {
            finish()
            return
        }
        if (Build.VERSION.SDK_INT >= 27) {
            setShowWhenLocked(true)
            setTurnScreenOn(true)
        } else {
            @Suppress("DEPRECATION")
            window.addFlags(WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON)
        }
        setContentView(LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            addView(TextView(context).apply { text = "Xon 小助手"; textSize = 28f })
            addView(TextView(context).apply {
                text = when (AssistantStandbyService.offeredKind) {
                    "question" -> "任务需要你回答"
                    "approval" -> "任务需要你确认操作"
                    else -> "有任务结果需要告诉你"
                }
            })
            addView(Button(context).apply { text = "接听"; setOnClickListener { answer() } })
            addView(Button(context).apply {
                text = "拒接"
                setOnClickListener {
                    startService(Intent(context, AssistantStandbyService::class.java)
                        .setAction(AssistantStandbyService.DECLINE).putExtra(AssistantStandbyService.CALL_ID, callId))
                    finish()
                }
            })
        })
        handler.post(check)
        if (intent.action == "answer") answer()
    }

    private fun answer() {
        if (!AssistantStandbyService.currentCall(callId)) return
        val keyguard = getSystemService(KeyguardManager::class.java)
        if (keyguard.isKeyguardLocked) {
            if (Build.VERSION.SDK_INT >= 26) {
                keyguard.requestDismissKeyguard(this, object : KeyguardManager.KeyguardDismissCallback() {
                    override fun onDismissSucceeded() { openXon() }
                })
            } else {
                // Let the platform require unlock before Xon enables audio.
                @Suppress("DEPRECATION")
                window.clearFlags(WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED)
            }
        } else openXon()
    }

    private fun openXon() {
        if (!AssistantStandbyService.currentCall(callId)) return
        AssistantStandbyService.silenceIncoming(getSystemService(NotificationManager::class.java))
        AssistantStandbyService.pendingAnswer = callId
        startActivity(Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP))
        finish()
    }

    override fun onDestroy() {
        handler.removeCallbacks(check)
        super.onDestroy()
    }
}
