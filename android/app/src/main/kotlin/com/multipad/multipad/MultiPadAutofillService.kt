package com.multipad.multipad

import android.app.PendingIntent
import android.app.assist.AssistStructure
import android.content.Intent
import android.graphics.drawable.Icon
import android.net.Uri
import android.os.Build
import android.os.CancellationSignal
import android.service.autofill.AutofillService
import android.service.autofill.Dataset
import android.service.autofill.FillCallback
import android.service.autofill.FillRequest
import android.service.autofill.FillResponse
import android.service.autofill.InlinePresentation
import android.service.autofill.SaveCallback
import android.service.autofill.SaveInfo
import android.service.autofill.SaveRequest
import android.view.View
import android.view.autofill.AutofillId
import android.view.autofill.AutofillValue
import android.view.inputmethod.InlineSuggestionsRequest
import android.widget.RemoteViews
import androidx.annotation.RequiresApi
import androidx.autofill.inline.v1.InlineSuggestionUi
import java.util.Locale

@RequiresApi(Build.VERSION_CODES.O)
class MultiPadAutofillService : AutofillService() {

    data class SplitOtpBox(
        val id: AutofillId,
        val index: Int,
    )

    private data class ParsedFields(
        val usernameIds: MutableList<AutofillId> = mutableListOf(),
        val passwordIds: MutableList<AutofillId> = mutableListOf(),
        val singleOtpIds: MutableList<AutofillId> = mutableListOf(),
        val splitOtpBoxes: MutableList<SplitOtpBox> = mutableListOf(),
        val candidateSingleCharBoxes: MutableList<AutofillId> = mutableListOf(),
        val webDomains: MutableSet<String> = mutableSetOf(),
        val fallbackDomains: MutableSet<String> = mutableSetOf(),
    )

    // Feature 18: Safe URL Bar Extraction & Domain Sanitizer (delegates to pure-Kotlin core)
    object DomainExtractor {
        val PUBLIC_SUFFIXES: Set<String>
            get() = DomainExtractorCore.PUBLIC_SUFFIXES

        fun isPublicSuffix(host: String): Boolean = DomainExtractorCore.isPublicSuffix(host)

        fun extractETldPlusOne(rawUrlOrHost: String?): String? =
            DomainExtractorCore.extractETldPlusOne(rawUrlOrHost)

        fun extractCleanHost(rawInput: String?): String? {
            if (rawInput.isNullOrBlank()) return null
            val raw = rawInput.trim()
            if (raw.contains(" ") || raw.contains("\t") || raw.contains("\n")) return null
            val lower = raw.lowercase(Locale.US)
            if (lower.startsWith("about:") ||
                lower.startsWith("chrome://") ||
                lower.startsWith("edge://") ||
                lower.startsWith("firefox://") ||
                lower.startsWith("file://") ||
                lower.startsWith("content://") ||
                lower.startsWith("javascript:")
            ) {
                return null
            }
            // Prefer Android Uri when available, falling back to pure-Kotlin DomainExtractorCore
            val withScheme = if (raw.contains("://")) raw else "https://$raw"
            val androidHost = try {
                Uri.parse(withScheme).host?.lowercase(Locale.US)?.takeIf { it.isNotBlank() }
            } catch (_: Exception) {
                null
            }
            return DomainExtractorCore.extractCleanHost(androidHost ?: rawInput)
        }
    }

    // Feature 20: Package Alias Mapping Dictionary (delegates to pure-Kotlin core)
    object PackageAliasMap {
        fun getDomainsForPackage(packageName: String): List<String> =
            PackageAliasMapCore.getDomainsForPackage(packageName)
    }

    companion object {
        fun isUrlBarNode(idEntry: String?): Boolean = UrlBarDetector.isUrlBarNode(idEntry)
    }

    override fun onFillRequest(
        request: FillRequest,
        cancellationSignal: CancellationSignal,
        callback: FillCallback,
    ) {
        val contexts = request.fillContexts
        if (contexts.isEmpty()) {
            callback.onSuccess(null)
            return
        }

        // Active context (current visible step)
        val structure = contexts.last().structure
        val pkgName = structure.activityComponent?.packageName?.lowercase(Locale.US) ?: ""
        val isBrowser = AndroidBrowserVerifier.isVerifiedBrowserPackage(applicationContext, pkgName)
        val parsed = ParsedFields()
        traverseStructure(structure, parsed, isBrowser)

        if (parsed.splitOtpBoxes.isEmpty() && parsed.candidateSingleCharBoxes.size in 4..8) {
            parsed.candidateSingleCharBoxes.distinct().forEachIndexed { idx, id ->
                parsed.splitOtpBoxes.add(SplitOtpBox(id, idx))
            }
        }

        // Feature 18: Fallback to URL bar extracted domains if node.webDomain was not present (browsers only)
        if (isBrowser && parsed.webDomains.isEmpty() && parsed.fallbackDomains.isNotEmpty()) {
            parsed.webDomains.addAll(parsed.fallbackDomains)
        }

        val validSplitOtpBoxes = parsed.splitOtpBoxes
            .distinctBy { it.id }
            .sortedBy { it.index }
            .takeIf { it.size >= 2 }
            ?: emptyList()

        if (parsed.usernameIds.isEmpty() &&
            parsed.passwordIds.isEmpty() &&
            parsed.singleOtpIds.isEmpty() &&
            validSplitOtpBoxes.isEmpty()
        ) {
            callback.onSuccess(null)
            return
        }

        val isVaultUnlocked = AutofillLockPolicy.canServeCredentials(
            AutofillCryptoStore.isVaultUnlocked(),
        )
        val allEntries = if (isVaultUnlocked) {
            AutofillCryptoStore.loadEntries(applicationContext)
        } else {
            emptyList()
        }

        // Feature 16: Multi-step context aggregation in onFillRequest
        // If current step is password-only (Step 2), look backwards across prior contexts for Step 1 username
        var step1Username: String? = null
        if (parsed.usernameIds.isEmpty() && contexts.size > 1) {
            for (i in contexts.size - 2 downTo 0) {
                step1Username = extractEnteredUsername(contexts[i].structure)
                if (!step1Username.isNullOrBlank()) break
            }
        }

        val ranked = if (allEntries.isNotEmpty()) {
            rankEntries(allEntries, parsed.webDomains, pkgName, step1Username)
        } else {
            emptyList()
        }

        val responseBuilder = FillResponse.Builder()
        var addedDatasets = 0

        // Feature 14: Inspect Android 11+ InlineSuggestionsRequest
        val inlineRequest: InlineSuggestionsRequest? =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                request.inlineSuggestionsRequest
            } else {
                null
            }

        val inlineSpecs = inlineRequest?.inlinePresentationSpecs ?: emptyList()
        val maxInlineCount = inlineRequest?.maxSuggestionCount ?: 0
        val supportsInline = Build.VERSION.SDK_INT >= Build.VERSION_CODES.R &&
            inlineRequest != null &&
            inlineSpecs.isNotEmpty() &&
            maxInlineCount > 0

        for ((index, entry) in ranked.take(10).withIndex()) {
            val totpCode = generateTotpIfPresent(entry.totpSecret)
            val titleText = entry.title.ifEmpty { entry.website.ifEmpty { "MultiPad" } }
            val subtitle = buildString {
                if (entry.username.isNotEmpty()) append(entry.username)
                if (totpCode != null) {
                    if (isNotEmpty()) append(" • ")
                    append("2FA: $totpCode")
                }
                if (isEmpty() && entry.website.isNotEmpty()) append(entry.website)
            }.ifEmpty { "MultiPad" }

            // Feature 15: Custom branded RemoteViews matching Material 3 slate/indigo tokens
            val presentation = RemoteViews(packageName, R.layout.autofill_dataset_item).apply {
                setImageViewResource(R.id.autofill_item_icon, R.mipmap.ic_launcher)
                setTextViewText(R.id.autofill_item_title, titleText)
                setTextViewText(R.id.autofill_item_subtitle, subtitle)
                if (totpCode != null) {
                    setViewVisibility(R.id.autofill_item_badge, View.VISIBLE)
                    setTextViewText(R.id.autofill_item_badge, "2FA: $totpCode")
                } else {
                    setViewVisibility(R.id.autofill_item_badge, View.GONE)
                }
            }

            val datasetBuilder = Dataset.Builder(presentation)

            // Feature 14: Build InlinePresentation if supported and within max suggestion capacity
            if (supportsInline && index < maxInlineCount) {
                val specIndex = minOf(index, inlineSpecs.size - 1)
                val spec = inlineSpecs[specIndex]

                val attributionIntent = PendingIntent.getActivity(
                    applicationContext,
                    0,
                    Intent(),
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0,
                )

                val contentBuilder = InlineSuggestionUi.newContentBuilder(attributionIntent)
                    .setTitle(titleText)

                if (entry.username.isNotEmpty()) {
                    contentBuilder.setSubtitle(entry.username)
                }

                val brandIcon = Icon.createWithResource(applicationContext, R.mipmap.ic_launcher)
                contentBuilder.setStartIcon(brandIcon)

                val slice = contentBuilder.build().slice
                val inlinePresentation = InlinePresentation(slice, spec, false)
                datasetBuilder.setInlinePresentation(inlinePresentation)
            }

            var hasValue = false

            // Set username fields
            if (entry.username.isNotEmpty()) {
                for (id in parsed.usernameIds) {
                    datasetBuilder.setValue(id, AutofillValue.forText(entry.username))
                    hasValue = true
                }
            }

            // Set password fields
            if (entry.password.isNotEmpty()) {
                for (id in parsed.passwordIds) {
                    datasetBuilder.setValue(id, AutofillValue.forText(entry.password))
                    hasValue = true
                }
            }

            // Feature 17: Split-field multi-box OTP distribution vs single OTP field
            if (totpCode != null) {
                // A. Split Multi-Box OTP fields: require at least 2 boxes before distributing 1 character per box
                if (validSplitOtpBoxes.size >= 2) {
                    val fillCount = minOf(validSplitOtpBoxes.size, totpCode.length)
                    for (i in 0 until fillCount) {
                        datasetBuilder.setValue(validSplitOtpBoxes[i].id, AutofillValue.forText(totpCode[i].toString()))
                        hasValue = true
                    }
                }

                // B. Single OTP field: fill full 6-digit TOTP string
                for (id in parsed.singleOtpIds) {
                    datasetBuilder.setValue(id, AutofillValue.forText(totpCode))
                    hasValue = true
                }
            }

            if (hasValue) {
                responseBuilder.addDataset(datasetBuilder.build())
                addedDatasets++
            }
        }

        // Fallback authentication dataset when cache is empty or no entry matched the current screen
        if (addedDatasets == 0) {
            val allFieldIds = (
                parsed.usernameIds +
                    parsed.passwordIds +
                    parsed.singleOtpIds +
                    validSplitOtpBoxes.map { it.id }
                ).distinct()

            if (allFieldIds.isNotEmpty()) {
                val isLockedOrEmpty = !isVaultUnlocked || allEntries.isEmpty()
                val promptTitle = if (isLockedOrEmpty) "MultiPad'i Aç" else "MultiPad'de Ara"
                val promptSubtitle = if (isLockedOrEmpty) {
                    "Kasa kilidini açın ve doldurun"
                } else {
                    "Eşleşen kayıt seçin"
                }

                val authPresentation = RemoteViews(packageName, R.layout.autofill_dataset_item).apply {
                    setImageViewResource(R.id.autofill_item_icon, R.mipmap.ic_launcher)
                    setTextViewText(R.id.autofill_item_title, promptTitle)
                    setTextViewText(R.id.autofill_item_subtitle, promptSubtitle)
                    setViewVisibility(R.id.autofill_item_badge, View.GONE)
                }

                val authIntent = Intent(
                    applicationContext,
                    InternalAutofillTrampolineActivity::class.java,
                ).apply {
                    putExtra(MainActivity.EXTRA_MULTIPAD_ACTION, MainActivity.ACTION_QUICK_SEARCH)
                    putExtra(MainActivity.EXTRA_FILTER_PACKAGE, pkgName)
                    parsed.webDomains.firstOrNull()?.let {
                        putExtra(MainActivity.EXTRA_FILTER_DOMAIN, it)
                    }
                    putExtra(MainActivity.EXTRA_QUICK_FILL_PENDING, true)
                    putExtra(MainActivity.EXTRA_HAS_PASSWORD_FIELD, parsed.passwordIds.isNotEmpty())
                    putExtra(
                        MainActivity.EXTRA_HAS_OTP_FIELD,
                        parsed.singleOtpIds.isNotEmpty() || validSplitOtpBoxes.isNotEmpty(),
                    )
                    putExtra(MainActivity.EXTRA_AUTOFILL_AUTH_MODE, true)
                    putParcelableArrayListExtra(
                        MainActivity.EXTRA_AUTOFILL_USERNAME_IDS,
                        ArrayList(parsed.usernameIds),
                    )
                    putParcelableArrayListExtra(
                        MainActivity.EXTRA_AUTOFILL_PASSWORD_IDS,
                        ArrayList(parsed.passwordIds),
                    )
                    putParcelableArrayListExtra(
                        MainActivity.EXTRA_AUTOFILL_SINGLE_OTP_IDS,
                        ArrayList(parsed.singleOtpIds),
                    )
                    putParcelableArrayListExtra(
                        MainActivity.EXTRA_AUTOFILL_SPLIT_OTP_IDS,
                        ArrayList(validSplitOtpBoxes.map { it.id }),
                    )
                }

                val pendingIntent = PendingIntent.getActivity(
                    applicationContext,
                    1001,
                    authIntent,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                )

                val authDatasetBuilder = Dataset.Builder(authPresentation)
                if (supportsInline) {
                    val spec = inlineSpecs[0]
                    val contentBuilder = InlineSuggestionUi.newContentBuilder(pendingIntent)
                        .setTitle(promptTitle)
                        .setSubtitle(promptSubtitle)
                        .setStartIcon(Icon.createWithResource(applicationContext, R.mipmap.ic_launcher))
                    authDatasetBuilder.setInlinePresentation(
                        InlinePresentation(contentBuilder.build().slice, spec, false),
                    )
                }
                for (id in allFieldIds) {
                    authDatasetBuilder.setValue(id, null)
                }
                authDatasetBuilder.setAuthentication(pendingIntent.intentSender)
                responseBuilder.addDataset(authDatasetBuilder.build())
                addedDatasets++
            }
        }

        // Feature 19: SaveInfo Configuration & SPA Flags
        // Build SaveInfo ONLY when password fields exist (prevent premature prompts on Step 1)
        if (parsed.passwordIds.isNotEmpty()) {
            val saveInfoBuilder = SaveInfo.Builder(
                SaveInfo.SAVE_DATA_TYPE_PASSWORD or SaveInfo.SAVE_DATA_TYPE_USERNAME,
                parsed.passwordIds.toTypedArray(),
            )
            if (parsed.usernameIds.isNotEmpty()) {
                saveInfoBuilder.setOptionalIds(parsed.usernameIds.toTypedArray())
            }
            // Enable SPA (Single Page Application) form transition capture on Android 9+
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                saveInfoBuilder.setFlags(SaveInfo.FLAG_SAVE_ON_ALL_VIEWS_INVISIBLE)
            }
            responseBuilder.setSaveInfo(saveInfoBuilder.build())
        }

        // Return FillResponse if we added datasets OR if we configured SaveInfo for a new site login
        if (addedDatasets > 0 || parsed.passwordIds.isNotEmpty()) {
            callback.onSuccess(responseBuilder.build())
        } else {
            callback.onSuccess(null)
        }
    }

    private data class ExtractedSaveData(
        var username: String = "",
        var password: String = "",
        val webDomains: MutableSet<String> = mutableSetOf(),
        val fallbackDomains: MutableSet<String> = mutableSetOf(),
    )

    // Feature 16: Multi-step backward context aggregation in onSaveRequest
    override fun onSaveRequest(request: SaveRequest, callback: SaveCallback) {
        val contexts = request.fillContexts
        if (contexts.isEmpty()) {
            callback.onSuccess()
            return
        }

        val extracted = ExtractedSaveData()
        val latestStructure = contexts.last().structure
        val pkgName = latestStructure.activityComponent?.packageName?.lowercase(Locale.US) ?: ""
        val isBrowser = AndroidBrowserVerifier.isVerifiedBrowserPackage(applicationContext, pkgName)

        // Iterate backwards across all contexts so Step 1 username is recovered if Step 2 only had password
        for (context in contexts.reversed()) {
            val ctxPkg = context.structure.activityComponent?.packageName?.lowercase(Locale.US) ?: pkgName
            val ctxIsBrowser = AndroidBrowserVerifier.isVerifiedBrowserPackage(applicationContext, ctxPkg)
            traverseStructureForSave(context.structure, extracted, ctxIsBrowser)
            if (extracted.password.isNotBlank() && extracted.username.isNotBlank()) {
                break
            }
        }

        if (isBrowser && extracted.webDomains.isEmpty() && extracted.fallbackDomains.isNotEmpty()) {
            extracted.webDomains.addAll(extracted.fallbackDomains)
        }

        if (extracted.password.isNotBlank() && (extracted.username.isNotBlank() || extracted.webDomains.isNotEmpty())) {
            // Feature 20: Use package alias mapping on save
            val aliasDomains = PackageAliasMap.getDomainsForPackage(pkgName)
            val effectiveDomains = if (extracted.webDomains.isNotEmpty()) {
                extracted.webDomains
            } else {
                aliasDomains.toSet()
            }

            val domain = effectiveDomains.firstOrNull() ?: pkgName
            val title = if (effectiveDomains.isNotEmpty()) {
                domain.replaceFirstChar { if (it.isLowerCase()) it.titlecase(Locale.US) else it.toString() }
            } else {
                pkgName
            }

            val pending = PendingCredentialEntry(
                id = java.util.UUID.randomUUID().toString(),
                title = title,
                website = domain,
                username = extracted.username,
                password = extracted.password,
                packageName = pkgName,
                timestamp = System.currentTimeMillis(),
            )
            AutofillCryptoStore.savePendingCredential(applicationContext, pending)
        }
        callback.onSuccess()
    }

    private fun extractEnteredUsername(structure: AssistStructure): String? {
        for (i in 0 until structure.windowNodeCount) {
            val root = structure.getWindowNodeAt(i).rootViewNode ?: continue
            val found = findUsernameValue(root)
            if (!found.isNullOrBlank()) return found
        }
        return null
    }

    private fun findUsernameValue(node: AssistStructure.ViewNode): String? {
        val autofillId = node.autofillId
        if (autofillId != null && node.autofillType != View.AUTOFILL_TYPE_NONE) {
            val parsed = ParsedFields()
            classifyNode(node, autofillId, parsed)
            if (parsed.usernameIds.contains(autofillId)) {
                val textVal = node.autofillValue?.textValue?.toString()
                    ?: node.text?.toString()
                if (!textVal.isNullOrBlank()) {
                    return textVal.trim()
                }
            }
        }
        for (i in 0 until node.childCount) {
            val res = findUsernameValue(node.getChildAt(i))
            if (!res.isNullOrBlank()) return res
        }
        return null
    }

    private fun traverseStructureForSave(
        structure: AssistStructure,
        out: ExtractedSaveData,
        isBrowser: Boolean,
    ) {
        for (i in 0 until structure.windowNodeCount) {
            val root = structure.getWindowNodeAt(i).rootViewNode ?: continue
            traverseNodeForSave(root, out, isBrowser)
        }
    }

    private fun traverseNodeForSave(
        node: AssistStructure.ViewNode,
        out: ExtractedSaveData,
        isBrowser: Boolean,
    ) {
        if (WebDomainPolicy.shouldTrustWebDomain(isBrowser)) {
            val domain = node.webDomain
            if (!domain.isNullOrBlank()) {
                val clean = DomainExtractor.extractCleanHost(domain)
                if (clean != null) {
                    out.webDomains.add(clean)
                }
            }
        }

        // Feature 18: Fallback URL bar host extraction for save (browsers only)
        val idEntry = node.idEntry
        if (isBrowser && isUrlBarNode(idEntry)) {
            val rawText = node.text?.toString() ?: node.autofillValue?.textValue?.toString()
            val host = DomainExtractor.extractCleanHost(rawText)
            if (host != null) {
                out.fallbackDomains.add(host)
            }
        }

        val autofillId = node.autofillId
        if (autofillId != null && node.autofillType != View.AUTOFILL_TYPE_NONE) {
            val parsed = ParsedFields()
            classifyNode(node, autofillId, parsed)
            val textVal = node.autofillValue?.textValue?.toString()
                ?: node.text?.toString()
                ?: ""

            if (textVal.isNotBlank()) {
                if (parsed.passwordIds.contains(autofillId) && out.password.isBlank()) {
                    out.password = textVal
                } else if (parsed.usernameIds.contains(autofillId) && out.username.isBlank()) {
                    out.username = textVal
                }
            }
        }

        for (i in 0 until node.childCount) {
            traverseNodeForSave(node.getChildAt(i), out, isBrowser)
        }
    }

    private fun traverseStructure(
        structure: AssistStructure,
        out: ParsedFields,
        isBrowser: Boolean,
    ) {
        for (i in 0 until structure.windowNodeCount) {
            val root = structure.getWindowNodeAt(i).rootViewNode ?: continue
            traverseNode(root, out, isBrowser)
        }
    }

    private fun traverseNode(
        node: AssistStructure.ViewNode,
        out: ParsedFields,
        isBrowser: Boolean,
    ) {
        if (WebDomainPolicy.shouldTrustWebDomain(isBrowser)) {
            val domain = node.webDomain
            if (!domain.isNullOrBlank()) {
                val clean = DomainExtractor.extractCleanHost(domain)
                if (clean != null) {
                    out.webDomains.add(clean)
                }
            }
        }

        // Feature 18: Fallback URL bar host extraction (browsers only)
        val idEntry = node.idEntry
        if (isBrowser && isUrlBarNode(idEntry)) {
            val rawText = node.text?.toString() ?: node.autofillValue?.textValue?.toString()
            val host = DomainExtractor.extractCleanHost(rawText)
            if (host != null) {
                out.fallbackDomains.add(host)
            }
        }

        val autofillId = node.autofillId
        if (autofillId != null && node.autofillType != View.AUTOFILL_TYPE_NONE) {
            classifyNode(node, autofillId, out)
        }

        for (i in 0 until node.childCount) {
            traverseNode(node.getChildAt(i), out, isBrowser)
        }
    }

    private fun classifyNode(
        node: AssistStructure.ViewNode,
        id: AutofillId,
        out: ParsedFields,
    ) {
        val hints = node.autofillHints?.map { it.lowercase(Locale.US) } ?: emptyList()
        val idEntry = (node.idEntry ?: "").lowercase(Locale.US)
        val hintText = (node.hint ?: "").lowercase(Locale.US)
        val contentDesc = node.contentDescription?.toString()?.lowercase(Locale.US) ?: ""
        val htmlAttrs = node.htmlInfo?.attributes
            ?.map { "${it.first.lowercase(Locale.US)}=${it.second.lowercase(Locale.US)}" }
            ?: emptyList()
        val htmlTag = (node.htmlInfo?.tag ?: "").lowercase(Locale.US)
        val maxTextLength = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            node.maxTextLength
        } else {
            -1
        }

        val meta = FieldClassifier.FieldMetadata(
            idEntry = idEntry,
            hintText = hintText,
            contentDescription = contentDesc,
            autofillHints = hints,
            htmlTag = htmlTag,
            htmlAttributes = htmlAttrs,
            inputType = node.inputType,
            maxTextLength = maxTextLength,
        )

        val result = FieldClassifier.classify(meta, out.splitOtpBoxes.size)
        when (result.role) {
            FieldClassifier.FieldRole.URL_BAR -> return
            FieldClassifier.FieldRole.SPLIT_OTP -> {
                out.splitOtpBoxes.add(SplitOtpBox(id, result.splitOtpIndex))
            }
            FieldClassifier.FieldRole.SINGLE_OTP -> {
                out.singleOtpIds.add(id)
            }
            FieldClassifier.FieldRole.PASSWORD -> {
                out.passwordIds.add(id)
            }
            FieldClassifier.FieldRole.USERNAME -> {
                out.usernameIds.add(id)
            }
            FieldClassifier.FieldRole.NONE -> {
                val inputClass = meta.inputType and FieldClassifier.TYPE_MASK_CLASS
                val isNumericOrPhone = inputClass == FieldClassifier.TYPE_CLASS_NUMBER ||
                    inputClass == FieldClassifier.TYPE_CLASS_PHONE
                val combinedMeta = "$idEntry $hintText $contentDesc ${hints.joinToString(" ")} ${htmlAttrs.joinToString(" ")}"
                if (FieldClassifier.isSingleCharBox(meta) &&
                    isNumericOrPhone &&
                    !FieldClassifier.isSearchField(combinedMeta) &&
                    !FieldClassifier.hasOtpExcludeKeyword(combinedMeta)
                ) {
                    out.candidateSingleCharBoxes.add(id)
                }
            }
        }
    }

    private fun rankEntries(
        entries: List<AutofillCredentialEntry>,
        webDomains: Set<String>,
        packageName: String,
        step1Username: String? = null,
    ): List<AutofillCredentialEntry> {
        return EntryMatcher.matchAndRankEntries(
            entries = entries,
            detectedDomains = webDomains,
            packageName = packageName,
            step1Username = step1Username,
        )
    }

    private fun generateTotpIfPresent(rawSecret: String): String? {
        return TotpGenerator.generateCode(rawSecret)
    }
}
