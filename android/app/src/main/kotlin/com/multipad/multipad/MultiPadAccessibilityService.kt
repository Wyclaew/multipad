package com.multipad.multipad

import android.accessibilityservice.AccessibilityService
import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.graphics.Rect
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.PersistableBundle
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityWindowInfo
import android.widget.Toast
import java.util.Locale

class MultiPadAccessibilityService : AccessibilityService() {

    companion object {
        private const val SYSTEM_UI_PACKAGE = "com.android.systemui"
        private const val SHADE_POLL_INTERVAL_MS = 100L
        private const val SHADE_POLL_MAX_ATTEMPTS = 15
        private const val SHADE_SETTLE_DELAY_MS = 60L
        private const val PENDING_FILL_POLL_INTERVAL_MS = 150L
        private const val PENDING_FILL_MAX_ATTEMPTS = 25
        private const val PENDING_FILL_WAIT_FOR_FIELDS_MS = 1500L
        internal const val ACTIVE_QUICK_FILL_EVENT_TYPES =
            AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED or
                AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED

        var instance: MultiPadAccessibilityService? = null
            private set

        val isRunning: Boolean
            get() = instance != null

        private val pendingQueue = PendingQuickFillQueue()
        private val eventGate = AccessibilityEventGate(
            queue = pendingQueue,
            activeEventMask = ACTIVE_QUICK_FILL_EVENT_TYPES,
        )

        fun queuePendingQuickFill(payload: PendingQuickFillPayload?) {
            pendingQueue.enqueue(payload)
            val svc = instance
            if (payload != null && payload.hasAnyCredential) {
                svc?.enableActivePendingFillWindow()
            } else {
                svc?.disableIdleEventsAndCancelPolling()
            }
        }

        fun clearPendingQuickFill() {
            pendingQueue.clear()
            instance?.disableIdleEventsAndCancelPolling()
        }
    }

    private data class SplitOtpCandidate(
        val node: AccessibilityNodeInfo,
        val index: Int,
        val bounds: Rect,
    )

    private data class ScreenScanResult(
        val pkgName: String,
        val detectedDomains: Set<String>,
        val usernameNode: AccessibilityNodeInfo?,
        val passwordNode: AccessibilityNodeInfo?,
        val otpNode: AccessibilityNodeInfo?,
        val splitOtpNodes: List<AccessibilityNodeInfo>,
    )

    private val mainHandler = Handler(Looper.getMainLooper())
    private var shadePollRunnable: Runnable? = null
    private var pendingFillRunnable: Runnable? = null
    private var eventWindowTimeoutRunnable: Runnable? = null
    private var otpClipboardClearRunnable: Runnable? = null
    private var lastOtpCopiedTimestampMs: Long = 0L
    private var pendingFillStartedAtMs: Long = 0L

    override fun onServiceConnected() {
        super.onServiceConnected()
        instance = this
        // Zero-event idle mode: ensure eventTypes = 0 unless a valid pending Quick Fill exists.
        applyServiceEventTypes(eventGate.computeDesiredEventTypes())
        if (pendingQueue.peekValid() != null) {
            enableActivePendingFillWindow()
        } else {
            eventGate.forceIdle(::applyServiceEventTypes)
        }
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        if (pendingQueue.peekValid() == null) {
            disableIdleEventsAndCancelPolling()
            return
        }
        val type = event?.eventType ?: return
        if (type == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED ||
            type == AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED
        ) {
            tryExecutePendingQuickFill()
        }
    }

    override fun onInterrupt() {
        // Required callback
    }

    override fun onDestroy() {
        cancelShadePoll()
        cancelPendingFillPoll()
        cancelEventWindowTimeout()
        eventGate.forceIdle(::applyServiceEventTypes)
        mainHandler.removeCallbacksAndMessages(null)
        if (instance == this) {
            instance = null
        }
        super.onDestroy()
    }

    private fun applyServiceEventTypes(eventTypes: Int) {
        try {
            val info = serviceInfo ?: return
            if (info.eventTypes != eventTypes) {
                info.eventTypes = eventTypes
                serviceInfo = info
            }
        } catch (_: Exception) {
            // Safe guard if service is disconnecting
        }
    }

    private fun runOnMain(block: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            block()
        } else {
            mainHandler.post(block)
        }
    }

    private fun enableActivePendingFillWindow() {
        runOnMain {
            eventGate.sync(applyEventTypes = ::applyServiceEventTypes)
            scheduleEventWindowTimeout()
            schedulePendingFillPolling()
        }
    }

    private fun disableIdleEventsAndCancelPolling() {
        runOnMain {
            cancelPendingFillPoll()
            cancelEventWindowTimeout()
            eventGate.sync(applyEventTypes = ::applyServiceEventTypes)
            if (pendingQueue.peekValid() == null) {
                eventGate.forceIdle(::applyServiceEventTypes)
                applyServiceEventTypes(0)
            }
        }
    }

    private fun scheduleEventWindowTimeout() {
        cancelEventWindowTimeout()
        val timeout = Runnable {
            eventWindowTimeoutRunnable = null
            if (pendingQueue.peekValid() == null) {
                cancelPendingFillPoll()
                eventGate.forceIdle(::applyServiceEventTypes)
                applyServiceEventTypes(0)
            }
        }
        eventWindowTimeoutRunnable = timeout
        mainHandler.postDelayed(timeout, PendingQuickFillPayload.DEFAULT_TTL_MS + 500L)
    }

    private fun cancelEventWindowTimeout() {
        eventWindowTimeoutRunnable?.let { mainHandler.removeCallbacks(it) }
        eventWindowTimeoutRunnable = null
    }

    /**
     * Triggered from MultiPadQuickTileService after requesting QS shade dismissal.
     * Polls until a non-SystemUI application window is active before scanning fields.
     */
    fun performQuickFillFromQuickTile() {
        cancelShadePoll()
        var attempts = 0
        val poll = object : Runnable {
            override fun run() {
                val targetRoots = findTargetApplicationRoots()
                if (targetRoots.isNotEmpty()) {
                    shadePollRunnable = null
                    if (attempts == 0) {
                        mainHandler.postDelayed({ performQuickFill() }, SHADE_SETTLE_DELAY_MS)
                    } else {
                        performQuickFill()
                    }
                    return
                }
                attempts++
                if (attempts >= SHADE_POLL_MAX_ATTEMPTS) {
                    shadePollRunnable = null
                    performQuickFill()
                    return
                }
                mainHandler.postDelayed(this, SHADE_POLL_INTERVAL_MS)
            }
        }
        shadePollRunnable = poll
        mainHandler.postDelayed(poll, SHADE_POLL_INTERVAL_MS)
    }

    private fun cancelShadePoll() {
        shadePollRunnable?.let { mainHandler.removeCallbacks(it) }
        shadePollRunnable = null
    }

    private fun schedulePendingFillPolling() {
        cancelPendingFillPoll()
        pendingFillStartedAtMs = System.currentTimeMillis()
        var attempts = 0
        val poll = object : Runnable {
            override fun run() {
                if (pendingQueue.peekValid() == null) {
                    pendingFillRunnable = null
                    disableIdleEventsAndCancelPolling()
                    return
                }
                if (tryExecutePendingQuickFill()) {
                    pendingFillRunnable = null
                    return
                }
                attempts++
                if (attempts >= PENDING_FILL_MAX_ATTEMPTS) {
                    pendingFillRunnable = null
                    return
                }
                mainHandler.postDelayed(this, PENDING_FILL_POLL_INTERVAL_MS)
            }
        }
        pendingFillRunnable = poll
        mainHandler.postDelayed(poll, PENDING_FILL_POLL_INTERVAL_MS)
    }

    private fun cancelPendingFillPoll() {
        pendingFillRunnable?.let { mainHandler.removeCallbacks(it) }
        pendingFillRunnable = null
    }

    private fun tryExecutePendingQuickFill(): Boolean {
        val pending = pendingQueue.peekValid() ?: run {
            disableIdleEventsAndCancelPolling()
            return true
        }

        val scan = scanActiveScreen() ?: return false
        if (scan.pkgName == applicationContext.packageName.lowercase(Locale.US) ||
            scan.pkgName == SYSTEM_UI_PACKAGE
        ) {
            return false
        }

        if (!pending.matchesTarget(scan.pkgName, scan.detectedDomains)) {
            return false
        }
        val elapsed = System.currentTimeMillis() - pendingFillStartedAtMs

        val expectsOtp = pending.totpSecret.isNotEmpty() || pending.otpCode.isNotEmpty()
        val hasRelevantField =
            (pending.username.isNotEmpty() && scan.usernameNode != null) ||
                (pending.password.isNotEmpty() && scan.passwordNode != null) ||
                (expectsOtp && (scan.otpNode != null || scan.splitOtpNodes.isNotEmpty()))

        if (!hasRelevantField && elapsed < PENDING_FILL_WAIT_FOR_FIELDS_MS) {
            return false
        }

        // Atomically consume before injecting to guarantee single-use execution
        val consumed = pendingQueue.consume() ?: run {
            disableIdleEventsAndCancelPolling()
            return true
        }
        disableIdleEventsAndCancelPolling()

        val syntheticEntry = AutofillCredentialEntry(
            id = "quick_fill_pending",
            title = consumed.targetDomain ?: consumed.targetPackage ?: "MultiPad",
            website = consumed.targetDomain ?: "",
            username = consumed.username,
            password = consumed.password,
            totpSecret = consumed.totpSecret,
        )
        injectCredentials(
            entry = syntheticEntry,
            otpOverride = consumed.otpCode.takeIf { it.isNotBlank() },
            scan = scan,
        )
        return true
    }

    /**
     * Scans the active screen, identifies login/2FA fields, and either injects directly
     * when unlocked with a unique match, or launches the MainActivity trampoline.
     */
    fun performQuickFill() {
        val scan = scanActiveScreen()
        if (scan == null) {
            showToast("MultiPad: Ekran algılanamadı.")
            return
        }

        val isUnlocked = AutofillCryptoStore.isVaultUnlocked()
        val allEntries = if (isUnlocked) {
            AutofillCryptoStore.loadEntries(applicationContext)
        } else {
            emptyList()
        }

        val matchedEntries = if (isUnlocked && allEntries.isNotEmpty()) {
            EntryMatcher.matchAndRankEntries(
                entries = allEntries,
                detectedDomains = scan.detectedDomains,
                packageName = scan.pkgName,
            )
        } else {
            emptyList()
        }

        if (!isUnlocked || allEntries.isEmpty() || matchedEntries.isEmpty() || matchedEntries.size > 1) {
            launchQuickFillPicker(
                pkgName = scan.pkgName,
                domain = scan.detectedDomains.firstOrNull(),
                quickFillPending = true,
                hasPasswordField = scan.passwordNode != null,
                hasOtpField = scan.otpNode != null || scan.splitOtpNodes.isNotEmpty(),
            )
            return
        }

        val entry = matchedEntries.first()
        val hasAnyField = scan.usernameNode != null ||
            scan.passwordNode != null ||
            scan.otpNode != null ||
            scan.splitOtpNodes.isNotEmpty()
        if (!hasAnyField && TotpGenerator.generateCode(entry.totpSecret) == null) {
            showToast("MultiPad: Doldurulacak alan bulunamadı.")
            return
        }

        injectCredentials(
            entry = entry,
            otpOverride = null,
            scan = scan,
        )
    }

    private fun findTargetApplicationRoots(): List<AccessibilityNodeInfo> {
        val ownPkg = applicationContext.packageName.lowercase(Locale.US)
        val candidateWindows = try {
            windows?.filter { w ->
                val rootPkg = w.root?.packageName?.toString()
                w.type == AccessibilityWindowInfo.TYPE_APPLICATION &&
                    rootPkg != null &&
                    !rootPkg.equals(SYSTEM_UI_PACKAGE, ignoreCase = true) &&
                    !rootPkg.equals(ownPkg, ignoreCase = true)
            } ?: emptyList()
        } catch (_: Exception) {
            emptyList()
        }

        if (candidateWindows.isNotEmpty()) {
            return candidateWindows
                .sortedWith(
                    compareByDescending<AccessibilityWindowInfo> { it.isActive }
                        .thenByDescending { it.isFocused },
                )
                .mapNotNull { it.root }
        }

        val fallback = rootInActiveWindow ?: return emptyList()
        val fallbackPkg = fallback.packageName?.toString()?.lowercase(Locale.US) ?: ""
        if (fallbackPkg.isEmpty() || fallbackPkg == SYSTEM_UI_PACKAGE || fallbackPkg == ownPkg) {
            return emptyList()
        }
        return listOf(fallback)
    }

    private fun scanActiveScreen(): ScreenScanResult? {
        val roots = findTargetApplicationRoots()
        if (roots.isEmpty()) return null

        val primaryPkg = roots.first().packageName?.toString()?.lowercase(Locale.US) ?: ""
        if (primaryPkg.isEmpty()) return null

        val sameAppRoots = roots.filter {
            it.packageName?.toString()?.equals(primaryPkg, ignoreCase = true) == true
        }

        val detectedDomains = mutableSetOf<String>()
        val fallbackDomains = mutableSetOf<String>()
        var explicitUsernameNode: AccessibilityNodeInfo? = null
        var fallbackUsernameNode: AccessibilityNodeInfo? = null
        var passwordNode: AccessibilityNodeInfo? = null
        var otpNode: AccessibilityNodeInfo? = null
        val indexedOtpBoxes = mutableListOf<SplitOtpCandidate>()
        val singleCharBoxes = mutableListOf<SplitOtpCandidate>()

        fun classifyAndCollect(node: AccessibilityNodeInfo) {
            val viewId = node.viewIdResourceName?.lowercase(Locale.US) ?: ""
            val text = node.text?.toString() ?: ""
            val hintText = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                node.hintText?.toString() ?: ""
            } else {
                ""
            }
            val contentDesc = node.contentDescription?.toString() ?: ""

            // 1. Detect browser URL bar domain (certificate-verified browsers only)
            val nodePkg = node.packageName?.toString()?.lowercase(Locale.US) ?: primaryPkg
            if (AndroidBrowserVerifier.isVerifiedBrowserPackage(applicationContext, nodePkg) &&
                UrlBarDetector.isUrlBarNode(viewId) &&
                text.isNotBlank()
            ) {
                val cleanHost = DomainExtractorCore.extractCleanHost(text)
                if (!cleanHost.isNullOrBlank()) {
                    if (node.isVisibleToUser) {
                        detectedDomains.add(cleanHost)
                    } else {
                        fallbackDomains.add(cleanHost)
                    }
                }
            }

            // 2. Classify editable enabled fields
            if (node.isEditable && node.isEnabled) {
                val inputType = node.inputType
                val isMultiline = (inputType and FieldClassifier.TYPE_TEXT_FLAG_MULTI_LINE) != 0
                val meta = FieldClassifier.FieldMetadata(
                    idEntry = viewId,
                    hintText = hintText,
                    contentDescription = contentDesc,
                    inputType = inputType,
                    maxTextLength = node.maxTextLength,
                    isPasswordFlag = node.isPassword,
                    isMultiline = isMultiline,
                )

                val classification = FieldClassifier.classify(
                    meta = meta,
                    currentSplitBoxCount = indexedOtpBoxes.size,
                )

                when (classification.role) {
                    FieldClassifier.FieldRole.URL_BAR -> {
                        // Never capture URL bar as a fillable login field
                    }
                    FieldClassifier.FieldRole.SPLIT_OTP -> {
                        val rect = Rect()
                        node.getBoundsInScreen(rect)
                        indexedOtpBoxes.add(SplitOtpCandidate(node, classification.splitOtpIndex, rect))
                    }
                    FieldClassifier.FieldRole.SINGLE_OTP -> {
                        val currentOtp = otpNode
                        if (currentOtp == null || (!currentOtp.isVisibleToUser && node.isVisibleToUser)) {
                            otpNode = node
                        }
                    }
                    FieldClassifier.FieldRole.PASSWORD -> {
                        val currentPassword = passwordNode
                        if (currentPassword == null || (!currentPassword.isVisibleToUser && node.isVisibleToUser)) {
                            passwordNode = node
                        }
                    }
                    FieldClassifier.FieldRole.USERNAME -> {
                        val currentUsername = explicitUsernameNode
                        if (currentUsername == null ||
                            (!currentUsername.isVisibleToUser && node.isVisibleToUser)
                        ) {
                            explicitUsernameNode = node
                        }
                    }
                    FieldClassifier.FieldRole.NONE -> {
                        val combinedMeta = "$viewId $hintText $contentDesc".lowercase(Locale.US)
                        if (FieldClassifier.isSingleCharBox(meta) &&
                            !FieldClassifier.isSearchField(combinedMeta) &&
                            !FieldClassifier.hasOtpExcludeKeyword(combinedMeta)
                        ) {
                            val rect = Rect()
                            node.getBoundsInScreen(rect)
                            singleCharBoxes.add(SplitOtpCandidate(node, singleCharBoxes.size, rect))
                        } else if (!isMultiline &&
                            node.isVisibleToUser &&
                            !FieldClassifier.isSearchField(combinedMeta) &&
                            !FieldClassifier.hasOtpExcludeKeyword(combinedMeta) &&
                            fallbackUsernameNode == null
                        ) {
                            fallbackUsernameNode = node
                        }
                    }
                }
            }

            for (i in 0 until node.childCount) {
                val child = node.getChild(i) ?: continue
                classifyAndCollect(child)
            }
        }

        for (root in sameAppRoots) {
            classifyAndCollect(root)
        }

        if (detectedDomains.isEmpty() && fallbackDomains.isNotEmpty()) {
            detectedDomains.addAll(fallbackDomains)
        }

        val resolvedUsername = explicitUsernameNode ?: if (passwordNode != null) fallbackUsernameNode else null
        val resolvedSplitOtp = when {
            indexedOtpBoxes.size >= 4 -> indexedOtpBoxes
                .distinctBy { it.node }
                .sortedWith(compareBy<SplitOtpCandidate> { it.index }.thenBy { it.bounds.top }.thenBy { it.bounds.left })
                .map { it.node }
            indexedOtpBoxes.isNotEmpty() && (indexedOtpBoxes.size + singleCharBoxes.size) in 4..8 ->
                (indexedOtpBoxes + singleCharBoxes)
                    .distinctBy { it.node }
                    .sortedWith(compareBy<SplitOtpCandidate> { it.bounds.top }.thenBy { it.bounds.left })
                    .map { it.node }
            indexedOtpBoxes.size in 2..3 -> indexedOtpBoxes
                .distinctBy { it.node }
                .sortedWith(compareBy<SplitOtpCandidate> { it.index }.thenBy { it.bounds.top }.thenBy { it.bounds.left })
                .map { it.node }
            singleCharBoxes.size in 4..8 -> singleCharBoxes
                .distinctBy { it.node }
                .sortedWith(compareBy<SplitOtpCandidate> { it.bounds.top }.thenBy { it.bounds.left })
                .map { it.node }
            else -> emptyList()
        }

        return ScreenScanResult(
            pkgName = primaryPkg,
            detectedDomains = detectedDomains,
            usernameNode = resolvedUsername,
            passwordNode = passwordNode,
            otpNode = otpNode,
            splitOtpNodes = resolvedSplitOtp,
        )
    }

    private fun setNodeText(node: AccessibilityNodeInfo?, value: String): Boolean {
        if (node == null || value.isEmpty()) return false
        node.refresh()
        if (!node.isEditable || !node.isEnabled) return false

        node.performAction(AccessibilityNodeInfo.ACTION_FOCUS)
        val args = Bundle().apply {
            putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, value)
        }
        if (node.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)) {
            return true
        }

        // Retry with explicit click + focus for WebView / React controlled inputs
        node.performAction(AccessibilityNodeInfo.ACTION_CLICK)
        node.performAction(AccessibilityNodeInfo.ACTION_FOCUS)
        return node.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)
    }

    private fun injectCredentials(
        entry: AutofillCredentialEntry,
        otpOverride: String?,
        scan: ScreenScanResult,
    ) {
        var filledAny = false

        if (setNodeText(scan.usernameNode, entry.username)) {
            filledAny = true
        }

        if (setNodeText(scan.passwordNode, entry.password)) {
            filledAny = true
        }

        val effectiveOtp = otpOverride?.takeIf { it.isNotBlank() }
            ?: generateTotp(entry.totpSecret)

        if (effectiveOtp != null) {
            var filledOtpField = false
            if (scan.splitOtpNodes.isNotEmpty()) {
                val count = minOf(scan.splitOtpNodes.size, effectiveOtp.length)
                for (i in 0 until count) {
                    if (setNodeText(scan.splitOtpNodes[i], effectiveOtp[i].toString())) {
                        filledAny = true
                        filledOtpField = true
                    }
                }
            } else if (scan.otpNode != null) {
                if (setNodeText(scan.otpNode, effectiveOtp)) {
                    filledAny = true
                    filledOtpField = true
                }
            }

            if (!filledOtpField) {
                // Only copy 2FA code to confidential clipboard when no OTP field was filled on screen,
                // never display plaintext OTP digits in a Toast, and auto-clear after 30 seconds.
                val clipboard = getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
                val clip = ClipData.newPlainText("2FA Token", effectiveOtp)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    clip.description.extras = PersistableBundle().apply {
                        putBoolean(ClipDescription.EXTRA_IS_SENSITIVE, true)
                    }
                } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                    clip.description.extras = PersistableBundle().apply {
                        putBoolean("android.content.extra.IS_SENSITIVE", true)
                    }
                }
                clipboard?.setPrimaryClip(clip)
                lastOtpCopiedTimestampMs = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    clipboard?.primaryClipDescription?.timestamp ?: System.currentTimeMillis()
                } else {
                    System.currentTimeMillis()
                }
                scheduleOtpClipboardClear(clipboard)

                if (filledAny) {
                    showToast("MultiPad: Bilgiler dolduruldu. 2FA kodu panoya kopyalandı.")
                } else {
                    showToast("MultiPad: 2FA kodu panoya kopyalandı.")
                }
            } else {
                showToast("MultiPad: Giriş ve 2FA bilgileri dolduruldu!")
            }
        } else if (filledAny) {
            showToast("MultiPad: Giriş bilgileri dolduruldu!")
        } else {
            showToast("MultiPad: Doldurulacak alan bulunamadı.")
        }
    }

    private fun scheduleOtpClipboardClear(clipboard: ClipboardManager?) {
        if (clipboard == null) return
        otpClipboardClearRunnable?.let { mainHandler.removeCallbacks(it) }
        val expectedCopiedTs = lastOtpCopiedTimestampMs
        val clearTask = Runnable {
            otpClipboardClearRunnable = null
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && expectedCopiedTs > 0L) {
                    val currentTs = clipboard.primaryClipDescription?.timestamp ?: 0L
                    if (currentTs > 0L && currentTs > expectedCopiedTs + 2_000L) {
                        return@Runnable
                    }
                }
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                    clipboard.clearPrimaryClip()
                } else {
                    clipboard.setPrimaryClip(ClipData.newPlainText("", ""))
                }
                lastOtpCopiedTimestampMs = 0L
            } catch (_: Exception) {
            }
        }
        otpClipboardClearRunnable = clearTask
        mainHandler.postDelayed(clearTask, 30_000L)
    }

    private fun generateTotp(rawSecret: String): String? {
        return TotpGenerator.generateCode(rawSecret)
    }

    private fun launchQuickFillPicker(
        pkgName: String,
        domain: String?,
        quickFillPending: Boolean,
        hasPasswordField: Boolean,
        hasOtpField: Boolean,
    ) {
        val intent = Intent(this, InternalAutofillTrampolineActivity::class.java).apply {
            putExtra(MainActivity.EXTRA_MULTIPAD_ACTION, MainActivity.ACTION_QUICK_SEARCH)
            putExtra(MainActivity.EXTRA_FILTER_PACKAGE, pkgName)
            if (domain != null) {
                putExtra(MainActivity.EXTRA_FILTER_DOMAIN, domain)
            }
            putExtra(MainActivity.EXTRA_QUICK_FILL_PENDING, quickFillPending)
            putExtra(MainActivity.EXTRA_HAS_PASSWORD_FIELD, hasPasswordField)
            putExtra(MainActivity.EXTRA_HAS_OTP_FIELD, hasOtpField)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        startActivity(intent)
    }

    private fun showToast(msg: String) {
        mainHandler.post {
            Toast.makeText(applicationContext, msg, Toast.LENGTH_SHORT).show()
        }
    }
}
