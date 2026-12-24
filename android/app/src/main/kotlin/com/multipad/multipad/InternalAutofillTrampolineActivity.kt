package com.multipad.multipad

import android.app.Activity
import android.content.Intent
import android.os.Bundle

/**
 * Non-exported internal trampoline Activity used exclusively by MultiPad's own
 * AutofillService, QuickTileService, and AccessibilityService.
 *
 * Because this Activity has `android:exported="false"`, third-party apps cannot
 * launch it directly. When invoked by Android Autofill's PendingIntent or QuickTile,
 * it mints a fresh single-use cryptographic nonce in the active process and forwards
 * to MainActivity (preserving Autofill `startIntentSenderForResult` via
 * `FLAG_ACTIVITY_FORWARD_RESULT` without `FLAG_ACTIVITY_NEW_TASK`).
 */
class InternalAutofillTrampolineActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        val incoming = intent
        val isAutofillAuth = incoming?.getBooleanExtra(
            MainActivity.EXTRA_AUTOFILL_AUTH_MODE,
            false,
        ) == true

        val forward = Intent(this, MainActivity::class.java).apply {
            incoming?.extras?.let { putExtras(it) }
            putExtra(MainActivity.EXTRA_INTERNAL_NONCE, InternalIntentAuthenticator.issueNonce())
            if (isAutofillAuth) {
                // Critical for Android Autofill Dataset.setAuthentication:
                // NEVER set FLAG_ACTIVITY_NEW_TASK here or Android cancels startIntentSenderForResult.
                addFlags(Intent.FLAG_ACTIVITY_FORWARD_RESULT)
            } else {
                addFlags(
                    Intent.FLAG_ACTIVITY_NEW_TASK or
                        Intent.FLAG_ACTIVITY_SINGLE_TOP or
                        Intent.FLAG_ACTIVITY_CLEAR_TOP,
                )
            }
        }

        startActivity(forward)
        finish()
    }
}
