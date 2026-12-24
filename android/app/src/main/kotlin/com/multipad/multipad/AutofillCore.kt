package com.multipad.multipad

import java.net.URI
import java.net.URLDecoder
import java.nio.ByteBuffer
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Locale
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

data class AutofillCredentialEntry(
    val id: String,
    val title: String,
    val website: String,
    val username: String,
    val password: String,
    val totpSecret: String,
)

object UrlBarDetector {
    private val URL_BAR_ID_PATTERNS = listOf(
        "url_bar",
        "mozac_browser_toolbar_url_view",
        "mozac_browser_toolbar_edit_url_view",
        "toolbar_url",
        "url_view",
        "omnibox",
        "location_bar",
        "address_bar",
        "url_field",
        "search_box",
        "display_url",
    )

    fun isUrlBarNode(idEntry: String?): Boolean {
        if (idEntry == null) return false
        val cleanId = idEntry.lowercase(Locale.US)
        return URL_BAR_ID_PATTERNS.any { cleanId.contains(it) }
    }
}

object DomainExtractorCore {
    private val DOMAIN_REGEX =
        Regex("^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)+$")
    private val IPV4_REGEX = Regex("^(\\d{1,3}\\.){3}\\d{1,3}$")

    val PUBLIC_SUFFIXES: Set<String> = setOf(
        // United Kingdom (.uk)
        "co.uk", "org.uk", "me.uk", "net.uk", "ltd.uk", "plc.uk", "ac.uk", "sch.uk", "gov.uk", "nhs.uk", "police.uk",
        // Australia (.au)
        "com.au", "net.au", "org.au", "edu.au", "gov.au", "asn.au", "id.au",
        // New Zealand (.nz)
        "co.nz", "net.nz", "org.nz", "govt.nz", "ac.nz", "school.nz", "geek.nz",
        // Japan (.jp)
        "co.jp", "ne.jp", "or.jp", "ac.jp", "ed.jp", "go.jp", "gr.jp", "lg.jp",
        // Brazil (.br)
        "com.br", "net.br", "org.br", "gov.br", "edu.br", "mil.br", "art.br",
        // Turkey (.tr)
        "com.tr", "net.tr", "org.tr", "edu.tr", "gov.tr", "bel.tr", "gen.tr", "biz.tr", "info.tr", "av.tr", "dr.tr", "pol.tr",
        // India (.in)
        "co.in", "net.in", "org.in", "gen.in", "firm.in", "ind.in", "ac.in", "edu.in", "res.in", "gov.in", "mil.in",
        // South Africa (.za)
        "co.za", "org.za", "net.za", "web.za", "gov.za", "ac.za", "edu.za",
        // Canada (.ca)
        "gc.ca", "ab.ca", "bc.ca", "mb.ca", "nb.ca", "nl.ca", "ns.ca", "nt.ca", "nu.ca", "on.ca", "pe.ca", "qc.ca", "sk.ca", "yk.ca",
        // United States (.us)
        "fed.us", "dni.us",
        // Europe & Russia
        "com.es", "nom.es", "org.es", "gob.es", "edu.es",
        "com.pt", "org.pt", "gov.pt", "edu.pt",
        "com.pl", "net.pl", "org.pl",
        "com.ru", "net.ru", "org.ru", "pp.ru",
        // Israel (.il)
        "co.il", "org.il", "net.il", "ac.il", "gov.il", "muni.il", "idf.il",
        // South Korea (.kr)
        "co.kr", "ne.kr", "or.kr", "re.kr", "pe.kr", "go.kr", "mil.kr", "ac.kr",
        // Singapore (.sg)
        "com.sg", "net.sg", "org.sg", "gov.sg", "edu.sg", "per.sg",
        // Hong Kong (.hk)
        "com.hk", "net.hk", "org.hk", "gov.hk", "edu.hk", "idv.hk",
        // Taiwan (.tw)
        "com.tw", "org.tw", "net.tw", "gov.tw", "edu.tw", "idv.tw",
        // Malaysia (.my)
        "com.my", "net.my", "org.my", "gov.my", "edu.my", "mil.my",
        // Mexico (.mx)
        "com.mx", "net.mx", "org.mx", "edu.mx", "gob.mx",
        // Argentina (.ar)
        "com.ar", "net.ar", "org.ar", "gob.ar", "edu.ar",
        // Colombia (.co)
        "com.co", "net.co", "nom.co", "org.co", "gov.co", "edu.co",
        // Philippines (.ph)
        "com.ph", "net.ph", "org.ph", "gov.ph", "edu.ph",
        // China (.cn)
        "com.cn", "net.cn", "org.cn", "gov.cn", "edu.cn",
        // Shared Developer & Multi-Tenant Platforms (PSL Private Domains)
        "github.io", "gitlab.io", "pages.dev", "workers.dev", "vercel.app", "now.sh",
        "netlify.app", "web.app", "firebaseapp.com", "herokuapp.com", "azurewebsites.net",
        "azurestaticapps.net", "cloudfront.net", "s3.amazonaws.com", "appspot.com",
        "myshopify.com", "wordpress.com", "blogspot.com", "fastly.net", "fly.dev",
        "onrender.com", "render.com", "glitch.me", "supabase.co",
    )

    fun isPublicSuffix(host: String): Boolean = PUBLIC_SUFFIXES.contains(host.lowercase(Locale.US))

    fun extractETldPlusOne(rawUrlOrHost: String?): String? {
        val host = extractCleanHost(rawUrlOrHost) ?: return null
        if (host == "localhost" || IPV4_REGEX.matches(host)) return host

        val labels = host.split('.')
        if (labels.size <= 1) return null

        var suffixLength = 1
        if (labels.size >= 3) {
            val candidate3 = labels.takeLast(3).joinToString(".")
            if (PUBLIC_SUFFIXES.contains(candidate3)) {
                suffixLength = 3
            }
        }
        if (suffixLength == 1 && labels.size >= 2) {
            val candidate2 = labels.takeLast(2).joinToString(".")
            if (PUBLIC_SUFFIXES.contains(candidate2)) {
                suffixLength = 2
            }
        }

        if (labels.size < suffixLength + 1) {
            return null
        }

        return labels.takeLast(suffixLength + 1).joinToString(".")
    }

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

        val withScheme = if (raw.contains("://")) raw else "https://$raw"
        val host = try {
            URI(withScheme).host?.lowercase(Locale.US)?.takeIf { it.isNotBlank() }
        } catch (_: Exception) {
            null
        } ?: run {
            val cleanRaw = if (raw.contains("://")) raw.substringAfter("://") else raw
            val authority = cleanRaw.substringBefore('#').substringBefore('?').substringBefore('/')
            val hostPort = authority.substringAfterLast('@')
            if (hostPort.startsWith('[')) {
                hostPort.substringAfter('[').substringBefore(']')
            } else {
                hostPort.substringBefore(':')
            }.trim().lowercase(Locale.US)
        }

        if (host.isBlank()) return null

        val cleanHost = host.removePrefix("www.").trim('.')

        if (cleanHost == "localhost") return "localhost"
        if (IPV4_REGEX.matches(cleanHost)) return cleanHost

        if (DOMAIN_REGEX.matches(cleanHost)) {
            val tld = cleanHost.substringAfterLast('.')
            if (tld.length >= 2 && tld.all { it in 'a'..'z' }) {
                if (isPublicSuffix(cleanHost)) {
                    return null
                }
                return cleanHost
            }
        }

        return null
    }
}

object PackageAliasMapCore {
    private val ALIASES: Map<String, List<String>> = mapOf(
        // Social, Chat & Streaming
        "com.twitter.android" to listOf("twitter.com", "x.com"),
        "com.twitter.android.lite" to listOf("twitter.com", "x.com"),
        "com.instagram.android" to listOf("instagram.com"),
        "com.facebook.katana" to listOf("facebook.com"),
        "com.facebook.lite" to listOf("facebook.com"),
        "com.facebook.orca" to listOf("messenger.com", "facebook.com"),
        "com.zhiliaoapp.musically" to listOf("tiktok.com"),
        "com.zhiliaoapp.musically.go" to listOf("tiktok.com"),
        "com.ss.android.ugc.trill" to listOf("tiktok.com"),
        "com.snapchat.android" to listOf("snapchat.com"),
        "com.reddit.frontpage" to listOf("reddit.com"),
        "com.linkedin.android" to listOf("linkedin.com"),
        "com.pinterest" to listOf("pinterest.com"),
        "org.telegram.messenger" to listOf("telegram.org"),
        "org.telegram.messenger.web" to listOf("telegram.org"),
        "org.thunderdog.challegram" to listOf("telegram.org"),
        "com.whatsapp" to listOf("whatsapp.com"),
        "com.whatsapp.w4b" to listOf("whatsapp.com"),
        "com.discord" to listOf("discord.com"),
        "tv.twitch.android.app" to listOf("twitch.tv"),
        "com.spotify.music" to listOf("spotify.com"),
        "com.spotify.music.lite" to listOf("spotify.com"),
        "com.netflix.mediaclient" to listOf("netflix.com"),
        "com.google.android.youtube" to listOf("youtube.com", "google.com"),
        "com.disney.disneyplus" to listOf("disneyplus.com"),
        "com.amazon.avod.thirdpartyclient" to listOf("primevideo.com", "amazon.com"),
        "com.hulu.plus" to listOf("hulu.com"),

        // Mobility, Delivery & Travel
        "com.ubercab" to listOf("uber.com"),
        "com.ubercab.eats" to listOf("ubereats.com", "uber.com"),
        "com.ubercab.driver" to listOf("uber.com"),
        "me.lyft.android" to listOf("lyft.com"),
        "com.dd.doordash" to listOf("doordash.com"),
        "com.dd.driver" to listOf("doordash.com"),
        "com.deliveroo.orderapp" to listOf("deliveroo.com"),
        "com.grubhub.android" to listOf("grubhub.com"),
        "com.airbnb.android" to listOf("airbnb.com"),
        "com.booking" to listOf("booking.com"),
        "com.tripadvisor.tripadvisor" to listOf("tripadvisor.com"),

        // E-Commerce & Payments
        "com.amazon.mshop.android.shopping" to listOf("amazon.com"),
        "com.amazon.kindle" to listOf("amazon.com"),
        "com.ebay.mobile" to listOf("ebay.com"),
        "com.alibaba.aliexpresshd" to listOf("aliexpress.com"),
        "com.paypal.android.p2pmobile" to listOf("paypal.com"),
        "com.stripe.android" to listOf("stripe.com"),
        "com.squareup.cash" to listOf("cash.app"),
        "com.coinbase.android" to listOf("coinbase.com"),
        "com.binance.dev" to listOf("binance.com"),

        // Productivity, Developer & Gaming
        "com.github.android" to listOf("github.com"),
        "com.valvesoftware.android.steam.community" to listOf("steampowered.com", "steamcommunity.com"),
        "com.epicgames.portal" to listOf("epicgames.com"),
        "com.scee.psxandroid" to listOf("playstation.com", "sony.com"),
        "com.microsoft.xboxone.smartglass" to listOf("xbox.com"),
        "us.zoom.videomeetings" to listOf("zoom.us"),
        "com.slack" to listOf("slack.com"),
        "com.trello" to listOf("trello.com"),
        "notion.id" to listOf("notion.so"),
        "com.asana.app" to listOf("asana.com"),
        "com.dropbox.android" to listOf("dropbox.com"),
        "com.microsoft.office.outlook" to listOf("outlook.com", "live.com", "office.com"),
        "com.microsoft.teams" to listOf("teams.microsoft.com"),
        "com.microsoft.skydrive" to listOf("onedrive.live.com"),
        "ch.protonmail.android" to listOf("proton.me", "protonmail.com"),
        "ch.protonvpn.android" to listOf("proton.me"),
        "com.fastmail.app" to listOf("fastmail.com"),
        "com.duolingo" to listOf("duolingo.com"),
        "com.google.android.apps.docs" to listOf("drive.google.com"),
        "com.google.android.gm" to listOf("gmail.com", "google.com"),
    ).mapKeys { it.key.lowercase(Locale.US) }

    fun getDomainsForPackage(packageName: String): List<String> {
        val cleanPkg = packageName.trim().lowercase(Locale.US)
        return ALIASES[cleanPkg] ?: emptyList()
    }
}

object TotpGenerator {
    private const val BASE32_ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"

    data class ParsedTotpUri(
        val secret: String,
        val period: Int = 30,
        val digits: Int = 6,
        val algorithm: String = "HmacSHA1",
    )

    fun normalizeBase32(input: String): String {
        return input.uppercase(Locale.US).replace(Regex("[\\s\\-=]"), "")
    }

    fun decodeBase32(input: String): ByteArray? {
        val cleaned = normalizeBase32(input)
        if (cleaned.isEmpty()) return null

        val out = ArrayList<Byte>(cleaned.length * 5 / 8)
        var buffer = 0
        var bitsLeft = 0

        for (ch in cleaned) {
            val value = BASE32_ALPHABET.indexOf(ch)
            if (value < 0) return null
            buffer = (buffer shl 5) or value
            bitsLeft += 5
            if (bitsLeft >= 8) {
                bitsLeft -= 8
                out.add(((buffer shr bitsLeft) and 0xff).toByte())
            }
        }
        return if (out.isEmpty()) null else out.toByteArray()
    }

    fun mapAlgorithm(raw: String?): String {
        val norm = (raw ?: "")
            .trim()
            .uppercase(Locale.US)
            .replace("-", "")
            .replace("_", "")
        return when (norm) {
            "SHA256", "HMACSHA256" -> "HmacSHA256"
            "SHA512", "HMACSHA512" -> "HmacSHA512"
            else -> "HmacSHA1"
        }
    }

    fun parseOtpAuthUri(raw: String): ParsedTotpUri? {
        val trimmed = raw.trim()
        if (!trimmed.lowercase(Locale.US).startsWith("otpauth://")) return null

        val uri = try {
            URI(trimmed)
        } catch (_: Exception) {
            try {
                URI(trimmed.replace(" ", "%20"))
            } catch (_: Exception) {
                null
            }
        }

        val rawQuery = if (uri != null) {
            if (!"totp".equals(uri.host, ignoreCase = true)) return null
            uri.rawQuery
        } else {
            val withoutScheme = trimmed.substringAfter("://", "")
            val type = withoutScheme.substringBefore('/').substringBefore('?')
            if (!"totp".equals(type, ignoreCase = true)) return null
            if (trimmed.contains('?')) trimmed.substringAfter('?').substringBefore('#') else null
        }

        val queryParams = parseQuery(rawQuery)
        val secret = normalizeBase32(queryParams["secret"] ?: "")
        if (secret.isEmpty() || decodeBase32(secret) == null) return null

        val rawPeriod = queryParams["period"]?.toIntOrNull() ?: 30
        val period = if (rawPeriod in 1..3600) rawPeriod else 30

        val rawDigits = queryParams["digits"]?.toIntOrNull() ?: 6
        val digits = if (rawDigits in 4..10) rawDigits else 6

        val algorithm = mapAlgorithm(queryParams["algorithm"])
        return ParsedTotpUri(
            secret = secret,
            period = period,
            digits = digits,
            algorithm = algorithm,
        )
    }

    private fun parseQuery(rawQuery: String?): Map<String, String> {
        if (rawQuery.isNullOrBlank()) return emptyMap()
        val result = LinkedHashMap<String, String>()
        for (pair in rawQuery.split('&')) {
            if (pair.isEmpty()) continue
            val idx = pair.indexOf('=')
            val key = try {
                URLDecoder.decode(if (idx >= 0) pair.substring(0, idx) else pair, "UTF-8")
            } catch (_: Exception) {
                if (idx >= 0) pair.substring(0, idx) else pair
            }
            val value = try {
                URLDecoder.decode(if (idx >= 0) pair.substring(idx + 1) else "", "UTF-8")
            } catch (_: Exception) {
                if (idx >= 0) pair.substring(idx + 1) else ""
            }
            if (key.isNotEmpty() && !result.containsKey(key)) {
                result[key] = value
            }
        }
        return result
    }

    fun generateCode(rawSecret: String, nowMs: Long = System.currentTimeMillis()): String? {
        val trimmed = rawSecret.trim()
        if (trimmed.isEmpty()) return null

        val isUri = trimmed.lowercase(Locale.US).startsWith("otpauth://")
        val parsed = if (isUri) parseOtpAuthUri(trimmed) ?: return null else null

        val secret = parsed?.secret ?: trimmed
        val period = parsed?.period ?: 30
        val digits = parsed?.digits ?: 6
        val algorithm = parsed?.algorithm ?: "HmacSHA1"

        return generateCodeWithAlgorithm(
            secret = secret,
            period = period,
            digits = digits,
            algorithm = algorithm,
            nowMs = nowMs,
        )
    }

    fun generateCodeWithAlgorithm(
        secret: String,
        period: Int = 30,
        digits: Int = 6,
        algorithm: String = "HmacSHA1",
        nowMs: Long = System.currentTimeMillis(),
    ): String? {
        if (period <= 0 || digits !in 4..10) return null
        val keyBytes = decodeBase32(secret) ?: return null
        val resolvedAlgorithm = mapAlgorithm(algorithm)

        return try {
            val counter = (nowMs / 1000L) / period.toLong()
            val counterBytes = ByteBuffer.allocate(8).putLong(counter).array()
            val mac = Mac.getInstance(resolvedAlgorithm)
            mac.init(SecretKeySpec(keyBytes, resolvedAlgorithm))
            val hash = mac.doFinal(counterBytes)
            val offset = hash[hash.size - 1].toInt() and 0x0f
            val binary = ((hash[offset].toInt() and 0x7f) shl 24) or
                ((hash[offset + 1].toInt() and 0xff) shl 16) or
                ((hash[offset + 2].toInt() and 0xff) shl 8) or
                (hash[offset + 3].toInt() and 0xff)

            var mod = 1L
            repeat(digits) { mod *= 10L }
            val otp = (binary.toLong() and 0x7fffffffL) % mod
            otp.toString().padStart(digits, '0')
        } catch (_: Exception) {
            null
        }
    }
}

object FieldClassifier {
    // Standard Android InputType constants (kept Android-import-free for JVM unit tests)
    const val TYPE_MASK_CLASS = 0x0000000f
    const val TYPE_MASK_VARIATION = 0x00000ff0
    const val TYPE_CLASS_TEXT = 0x00000001
    const val TYPE_CLASS_NUMBER = 0x00000002
    const val TYPE_CLASS_PHONE = 0x00000003
    const val TYPE_TEXT_FLAG_MULTI_LINE = 0x00020000
    const val TYPE_TEXT_VARIATION_EMAIL_ADDRESS = 0x00000020
    const val TYPE_TEXT_VARIATION_PASSWORD = 0x00000080
    const val TYPE_TEXT_VARIATION_VISIBLE_PASSWORD = 0x00000090
    const val TYPE_TEXT_VARIATION_WEB_EMAIL_ADDRESS = 0x000000d0
    const val TYPE_TEXT_VARIATION_WEB_PASSWORD = 0x000000e0
    const val TYPE_NUMBER_VARIATION_PASSWORD = 0x00000010

    enum class FieldRole {
        URL_BAR,
        SPLIT_OTP,
        SINGLE_OTP,
        PASSWORD,
        USERNAME,
        NONE,
    }

    data class FieldMetadata(
        val idEntry: String = "",
        val hintText: String = "",
        val contentDescription: String = "",
        val autofillHints: List<String> = emptyList(),
        val htmlTag: String = "",
        val htmlAttributes: List<String> = emptyList(),
        val inputType: Int = 0,
        val maxTextLength: Int = -1,
        val isPasswordFlag: Boolean = false,
        val isMultiline: Boolean = false,
    )

    data class FieldClassification(
        val role: FieldRole,
        val splitOtpIndex: Int = -1,
        val isExplicitUsername: Boolean = false,
    )

    private val INDEXED_OTP_REGEX =
        Regex("(?:^|[^a-z0-9])(?:otp|pin|digit|code|box|char)[-_.\\[]?([0-9]+)\\]?$", RegexOption.IGNORE_CASE)

    private val OTP_EXCLUDE_KEYWORDS = listOf(
        "zip",
        "postal",
        "postcode",
        "country_code",
        "countrycode",
        "area_code",
        "areacode",
        "promo",
        "coupon",
        "discount",
        "voucher",
        "referral",
        "invite",
        "currency",
        "iban",
        "cvv",
        "cvc",
        "barcode",
        "decode",
        "encode",
    )

    private val SEARCH_WORD_REGEX =
        Regex("(?:^|[^a-z0-9çğıöşü])(search|query|filter|ara|arama|arayın|arayin|web address|web adresi)(?:$|[^a-z0-9çğıöşü])", RegexOption.IGNORE_CASE)

    private val GENERIC_OTP_WORD_REGEX =
        Regex("(?:^|[^a-z0-9])(code|token|kod(u)?)(?:$|[^a-z0-9])", RegexOption.IGNORE_CASE)

    private val HESAP_WORD_REGEX =
        Regex("(?:^|[^a-z0-9çğıöşü])hesap(?:$|[^a-z0-9çğıöşü])", RegexOption.IGNORE_CASE)

    private val FINANCIAL_HESAP_EXCLUDE_KEYWORDS = listOf(
        "tutar",
        "tutarı",
        "tutari",
        "bakiye",
        "amount",
        "balance",
        "iban",
        "hesap_no",
        "hesap no",
        "hesapno",
    )

    private val EXPLICIT_CREDENTIAL_HINTS = setOf(
        "username",
        "emailaddress",
        "password",
        "newusername",
        "newpassword",
        "smsotpcode",
        "2fa",
        "otp",
        "one-time-code",
        "one_time_code",
    )

    private fun normalizeMeta(raw: String): String =
        raw.replace('\u0130', 'i').lowercase(Locale.US).replace("\u0307", "")

    fun isSingleCharBox(meta: FieldMetadata): Boolean {
        if (meta.maxTextLength == 1) return true
        return meta.htmlAttributes.any { rawAttr ->
            val attr = normalizeMeta(rawAttr)
            attr == "maxlength=1" || attr == "size=1" || attr.contains("maxlength=1")
        }
    }

    fun isSearchField(combinedMeta: String): Boolean {
        val lower = normalizeMeta(combinedMeta)
        return SEARCH_WORD_REGEX.containsMatchIn(lower) ||
            lower.contains("search_bar") ||
            lower.contains("search_field") ||
            lower.contains("search_input") ||
            lower.contains("searchbox") ||
            lower.contains("web address") ||
            lower.contains("web adresi") ||
            lower.contains("arayın") ||
            lower.contains("arayin")
    }

    fun hasOtpExcludeKeyword(combinedMeta: String): Boolean {
        return OTP_EXCLUDE_KEYWORDS.any { combinedMeta.contains(it) }
    }

    fun classify(meta: FieldMetadata, currentSplitBoxCount: Int = 0): FieldClassification {
        val hints = meta.autofillHints.map { normalizeMeta(it) }
        val idEntry = normalizeMeta(meta.idEntry)
        val hintText = normalizeMeta(meta.hintText)
        val contentDesc = normalizeMeta(meta.contentDescription)
        val htmlTag = normalizeMeta(meta.htmlTag)
        val htmlAttrs = meta.htmlAttributes.map { normalizeMeta(it) }
        val htmlAttrsText = htmlAttrs.joinToString(" ")
        val combinedMeta = "$idEntry $hintText $contentDesc ${hints.joinToString(" ")} $htmlAttrsText"

        val inputClass = meta.inputType and TYPE_MASK_CLASS
        val inputVariation = meta.inputType and TYPE_MASK_VARIATION

        val isPasswordVariation = meta.isPasswordFlag ||
            (inputClass == TYPE_CLASS_TEXT && (
                inputVariation == TYPE_TEXT_VARIATION_PASSWORD ||
                    inputVariation == TYPE_TEXT_VARIATION_WEB_PASSWORD ||
                    inputVariation == TYPE_TEXT_VARIATION_VISIBLE_PASSWORD
                )) ||
            (inputClass == TYPE_CLASS_NUMBER &&
                inputVariation == TYPE_NUMBER_VARIATION_PASSWORD)

        val hasExplicitCredentialHint = hints.any { h ->
            EXPLICIT_CREDENTIAL_HINTS.contains(h) ||
                h.contains("password") ||
                h.contains("username") ||
                h.contains("email") ||
                h.contains("otp") ||
                h.contains("2fa")
        }

        // 1. URL bar exclusion FIRST (even when isEditable and autofillHints are non-empty)
        if (UrlBarDetector.isUrlBarNode(idEntry) && !isPasswordVariation && !hasExplicitCredentialHint) {
            return FieldClassification(FieldRole.URL_BAR)
        }

        val singleChar = isSingleCharBox(meta)
        val isNumericOrPhone = inputClass == TYPE_CLASS_NUMBER || inputClass == TYPE_CLASS_PHONE
        val otpExcluded = hasOtpExcludeKeyword(combinedMeta)

        val isHtmlPassword = htmlTag == "input" && htmlAttrs.any {
            it == "type=password" ||
                it.contains("autocomplete=current-password") ||
                it.contains("autocomplete=new-password")
        }

        val hasPasswordKeyword = hints.any { it == "password" || it.contains("password") } ||
            combinedMeta.contains("password") ||
            combinedMeta.contains("parola") ||
            combinedMeta.contains("sifre") ||
            combinedMeta.contains("şifre") ||
            combinedMeta.contains("passcode")

        val isPasswordSignal = isPasswordVariation || isHtmlPassword || hasPasswordKeyword

        val hasUnambiguousOtpToken = hints.any {
            it.contains("otp") ||
                it.contains("2fa") ||
                it.contains("totp") ||
                it.contains("mfa") ||
                it.contains("one_time_code") ||
                it == "one-time-code"
        } ||
            htmlAttrs.any { it.contains("autocomplete=one-time-code") } ||
            combinedMeta.contains("totp") ||
            combinedMeta.contains("otp") ||
            combinedMeta.contains("2fa") ||
            combinedMeta.contains("mfa") ||
            combinedMeta.contains("one-time") ||
            combinedMeta.contains("one_time") ||
            combinedMeta.contains("onetime") ||
            combinedMeta.contains("tek kullanımlık") ||
            combinedMeta.contains("tek kullanimlik") ||
            combinedMeta.contains("tek_kullanimlik") ||
            combinedMeta.contains("auth_code") ||
            combinedMeta.contains("verification_code") ||
            combinedMeta.contains("verification code") ||
            combinedMeta.contains("security_code") ||
            combinedMeta.contains("security code") ||
            combinedMeta.contains("authenticator")

        val hasPasswordConfirmationKeyword = combinedMeta.contains("confirm") ||
            combinedMeta.contains("tekrar") ||
            combinedMeta.contains("retype") ||
            combinedMeta.contains("re-enter") ||
            combinedMeta.contains("newpassword") ||
            combinedMeta.contains("new-password") ||
            combinedMeta.contains("new_password") ||
            combinedMeta.contains("current-password") ||
            combinedMeta.contains("current_password") ||
            (hasPasswordKeyword && (
                combinedMeta.contains("doğrula") ||
                    combinedMeta.contains("dogrula") ||
                    combinedMeta.contains("verify")
                ))

        val otpAllowedOverPassword = !isPasswordSignal ||
            (hasUnambiguousOtpToken && !hasPasswordConfirmationKeyword)

        val hasExplicitOtpSignal = hasUnambiguousOtpToken ||
            combinedMeta.contains("doğrulama kodu") ||
            combinedMeta.contains("dogrulama kodu") ||
            combinedMeta.contains("doğrulama_kodu") ||
            combinedMeta.contains("dogrulama_kodu") ||
            combinedMeta.contains("sms doğrulama") ||
            combinedMeta.contains("sms dogrulama") ||
            combinedMeta.contains("iki adımlı doğrulama") ||
            combinedMeta.contains("iki adimli dogrulama") ||
            combinedMeta.contains("iki faktörlü doğrulama") ||
            combinedMeta.contains("iki faktorlu dogrulama") ||
            combinedMeta.contains("güvenlik doğrulama") ||
            combinedMeta.contains("guvenlik dogrulama")

        // 2. Split-OTP detection
        val indexedMatch = INDEXED_OTP_REGEX.find(idEntry) ?: INDEXED_OTP_REGEX.find(hintText)
        val smsOtpPosHint = hints.firstOrNull { it.startsWith("smsotpcode:") || it.startsWith("otp:") }
            ?.substringAfter(":")
            ?.toIntOrNull()

        val isSplitOtpCandidate = otpAllowedOverPassword &&
            (!otpExcluded || hasExplicitOtpSignal) &&
            (indexedMatch != null || smsOtpPosHint != null) &&
            (singleChar || isNumericOrPhone)

        if (isSplitOtpCandidate) {
            val detectedIndex = smsOtpPosHint
                ?: (indexedMatch?.groupValues?.getOrNull(1)?.toIntOrNull() ?: currentSplitBoxCount)
            return FieldClassification(FieldRole.SPLIT_OTP, splitOtpIndex = detectedIndex)
        }

        // 3. Single-OTP detection (explicit signals or unexcluded code/token/kod)
        val hasGenericCodeSignal = !otpExcluded && GENERIC_OTP_WORD_REGEX.containsMatchIn(combinedMeta)

        if (otpAllowedOverPassword && (hasExplicitOtpSignal || hasGenericCodeSignal)) {
            return if (singleChar) {
                FieldClassification(FieldRole.SPLIT_OTP, splitOtpIndex = currentSplitBoxCount)
            } else {
                FieldClassification(FieldRole.SINGLE_OTP)
            }
        }

        // 4. Password detection
        if (isPasswordSignal) {
            return FieldClassification(FieldRole.PASSWORD)
        }

        // 5. Username detection (NO || !isPassword catch-all; search fields excluded)
        val isEmailVariation = inputClass == TYPE_CLASS_TEXT && (
            inputVariation == TYPE_TEXT_VARIATION_EMAIL_ADDRESS ||
                inputVariation == TYPE_TEXT_VARIATION_WEB_EMAIL_ADDRESS
            )

        val isHtmlUsername = htmlTag == "input" && htmlAttrs.any {
            it == "type=email" ||
                it.contains("autocomplete=username") ||
                it.contains("autocomplete=email")
        }

        val hasExplicitUsernameAutofillHint = hints.any {
            it == "username" ||
                it == "email" ||
                it == "emailaddress" ||
                it == "newusername"
        }

        if (isSearchField(combinedMeta) &&
            !isEmailVariation &&
            !isHtmlUsername &&
            !hasExplicitUsernameAutofillHint
        ) {
            return FieldClassification(FieldRole.NONE)
        }

        val hasExplicitLoginUserEmailContext = isEmailVariation ||
            isHtmlUsername ||
            hasExplicitUsernameAutofillHint ||
            combinedMeta.contains("login") ||
            combinedMeta.contains("user") ||
            combinedMeta.contains("email") ||
            combinedMeta.contains("e-posta") ||
            combinedMeta.contains("eposta") ||
            combinedMeta.contains("kullanıcı") ||
            combinedMeta.contains("kullanici")

        val hasFinancialExclude = FINANCIAL_HESAP_EXCLUDE_KEYWORDS.any { combinedMeta.contains(it) }
        val hasHesapSignal = HESAP_WORD_REGEX.containsMatchIn(combinedMeta) &&
            !hasFinancialExclude &&
            (inputClass != TYPE_CLASS_NUMBER || hasExplicitLoginUserEmailContext)

        val hasExplicitUsernameSignal = hasExplicitLoginUserEmailContext ||
            hints.any { it.contains("user") || it.contains("email") } ||
            combinedMeta.contains("account") ||
            hasHesapSignal ||
            combinedMeta.contains("phone") ||
            combinedMeta.contains("telefon") ||
            combinedMeta.contains("identifier")

        if (hasExplicitUsernameSignal) {
            return FieldClassification(FieldRole.USERNAME, isExplicitUsername = true)
        }

        return FieldClassification(FieldRole.NONE)
    }
}

object EntryMatcher {
    val BROWSER_PACKAGES: Set<String> = setOf(
        "com.android.chrome",
        "com.chrome.beta",
        "com.chrome.dev",
        "com.chrome.canary",
        "org.mozilla.firefox",
        "org.mozilla.firefox_beta",
        "org.mozilla.fenix",
        "org.mozilla.focus",
        "com.brave.browser",
        "com.microsoft.emmx",
        "com.opera.browser",
        "com.opera.mini.native",
        "com.sec.android.app.sbrowser",
        "com.duckduckgo.mobile.android",
        "com.vivaldi.browser",
        "com.kiwibrowser.browser",
        "mark.via.gp",
        "org.cromite.cromite",
    )

    val NOISE_TOKENS: Set<String> = setOf(
        "com", "org", "net", "io", "co", "uk", "tr", "de",
        "dev", "release", "beta", "alpha", "prod", "staging", "debug",
        "app", "android", "client", "mobile", "shopping", "music",
        "media", "apps", "free", "lite", "pro", "plus", "web",
        "browser", "chrome", "firefox", "fenix", "focus", "edge",
        "emmx", "opera", "brave", "vivaldi", "kiwi", "sbrowser",
        "samsung", "duckduckgo", "mozilla", "google",
    )

    fun isBrowserPackage(packageName: String): Boolean {
        return packageName.trim().lowercase(Locale.US) in BROWSER_PACKAGES
    }

    fun matchAndRankEntries(
        entries: List<AutofillCredentialEntry>,
        detectedDomains: Set<String>,
        packageName: String,
        step1Username: String? = null,
    ): List<AutofillCredentialEntry> {
        if (entries.isEmpty()) return emptyList()

        val cleanPkg = packageName.trim().lowercase(Locale.US)
        val isBrowser = cleanPkg in BROWSER_PACKAGES

        val sanitizedDetectedDomains = detectedDomains
            .mapNotNull { DomainExtractorCore.extractCleanHost(it) }
            .toSet()

        val aliasDomains = if (!isBrowser && cleanPkg.isNotEmpty()) {
            PackageAliasMapCore.getDomainsForPackage(cleanPkg)
        } else {
            emptyList()
        }

        val effectiveDomains = (sanitizedDetectedDomains + aliasDomains).toSet()
        val expectedAndroidAppUri = if (cleanPkg.isNotEmpty()) "androidapp://$cleanPkg" else ""

        fun score(entry: AutofillCredentialEntry): Int {
            var s = 0
            val rawWebsite = entry.website.trim().lowercase(Locale.US)
            if (expectedAndroidAppUri.isNotEmpty() && rawWebsite == expectedAndroidAppUri) {
                s += 100
            }

            val host = DomainExtractorCore.extractCleanHost(entry.website) ?: ""

            if (host.isNotEmpty()) {
                for (wd in effectiveDomains) {
                    if (host == wd) {
                        s += 100
                    } else if (!DomainExtractorCore.isPublicSuffix(host) && !DomainExtractorCore.isPublicSuffix(wd)) {
                        if (host.endsWith(".$wd") || wd.endsWith(".$host")) {
                            s += 80
                        } else {
                            val hostRoot = DomainExtractorCore.extractETldPlusOne(host)
                            val wdRoot = DomainExtractorCore.extractETldPlusOne(wd)
                            if (hostRoot != null && hostRoot == wdRoot) {
                                s += 60
                            }
                        }
                    }
                }
            }

            // Tie-breaker boost only when the entry already matched the active domain/app
            if (s > 0 && !step1Username.isNullOrBlank() && entry.username.equals(step1Username, ignoreCase = true)) {
                s += 500
            }

            return s
        }

        return entries
            .map { it to score(it) }
            .filter { it.second > 0 }
            .sortedByDescending { it.second }
            .map { it.first }
    }
}

data class QuickSearchLaunchContext(
    val packageName: String? = null,
    val domain: String? = null,
    val quickFillPending: Boolean = false,
    val hasPasswordField: Boolean = false,
    val hasOtpField: Boolean = false,
) {
    fun toMap(): Map<String, Any?> = mapOf(
        "packageName" to packageName,
        "domain" to domain,
        "quickFillPending" to quickFillPending,
        "hasPasswordField" to hasPasswordField,
        "hasOtpField" to hasOtpField,
    )

    companion object {
        fun fromMap(raw: Map<*, *>?): QuickSearchLaunchContext? {
            if (raw == null) return null
            val pkg = raw["packageName"]?.toString()?.trim()?.takeIf { it.isNotEmpty() }
            val dom = raw["domain"]?.toString()?.trim()?.takeIf { it.isNotEmpty() }
            return QuickSearchLaunchContext(
                packageName = pkg,
                domain = dom,
                quickFillPending = raw["quickFillPending"] == true,
                hasPasswordField = raw["hasPasswordField"] == true,
                hasOtpField = raw["hasOtpField"] == true,
            )
        }
    }
}

data class PendingQuickFillPayload(
    val username: String = "",
    val password: String = "",
    val totpSecret: String = "",
    val otpCode: String = "",
    val targetPackage: String? = null,
    val targetDomain: String? = null,
    val createdAtMs: Long = System.currentTimeMillis(),
) {
    val hasAnyCredential: Boolean
        get() = username.isNotEmpty() ||
            password.isNotEmpty() ||
            totpSecret.isNotEmpty() ||
            otpCode.isNotEmpty()

    fun isExpired(nowMs: Long = System.currentTimeMillis(), ttlMs: Long = DEFAULT_TTL_MS): Boolean {
        return nowMs < createdAtMs || (nowMs - createdAtMs) > ttlMs
    }

    private fun domainMatches(candidate: String, target: String): Boolean {
        val cleanCandidate = DomainExtractorCore.extractCleanHost(candidate)
            ?: candidate.trim().lowercase(Locale.US)
        val cleanTarget = DomainExtractorCore.extractCleanHost(target)
            ?: target.trim().lowercase(Locale.US)
        if (cleanCandidate.isEmpty() || cleanTarget.isEmpty()) return false
        if (cleanCandidate.equals(cleanTarget, ignoreCase = true)) return true
        val candRoot = DomainExtractorCore.extractETldPlusOne(cleanCandidate)
        val targetRoot = DomainExtractorCore.extractETldPlusOne(cleanTarget)
        return candRoot != null && targetRoot != null && candRoot.equals(targetRoot, ignoreCase = true)
    }

    fun matchesTarget(activePackage: String, activeDomains: Set<String>): Boolean {
        val isBrowser = EntryMatcher.isBrowserPackage(activePackage)
        if (!targetPackage.isNullOrBlank()) {
            if (activePackage.equals(targetPackage, ignoreCase = true)) {
                if (isBrowser && !targetDomain.isNullOrBlank()) {
                    return activeDomains.any { domainMatches(it, targetDomain) }
                }
                return true
            }
            if (isBrowser &&
                EntryMatcher.isBrowserPackage(targetPackage) &&
                !targetDomain.isNullOrBlank() &&
                activeDomains.any { domainMatches(it, targetDomain) }
            ) {
                return true
            }
            return false
        }
        if (!targetDomain.isNullOrBlank()) {
            return isBrowser && activeDomains.any { domainMatches(it, targetDomain) }
        }
        return true
    }

    companion object {
        const val DEFAULT_TTL_MS = 60_000L

        fun fromMap(raw: Map<*, *>?, nowMs: Long = System.currentTimeMillis()): PendingQuickFillPayload? {
            if (raw == null) return null
            val payload = PendingQuickFillPayload(
                username = raw["username"]?.toString() ?: "",
                password = raw["password"]?.toString() ?: "",
                totpSecret = raw["totpSecret"]?.toString() ?: "",
                otpCode = raw["otpCode"]?.toString() ?: "",
                targetPackage = raw["targetPackage"]?.toString()?.trim()?.takeIf { it.isNotEmpty() },
                targetDomain = raw["targetDomain"]?.toString()?.trim()?.takeIf { it.isNotEmpty() },
                createdAtMs = nowMs,
            )
            return if (payload.hasAnyCredential) payload else null
        }
    }
}

class PendingQuickFillQueue(private val ttlMs: Long = PendingQuickFillPayload.DEFAULT_TTL_MS) {
    @Volatile
    private var pending: PendingQuickFillPayload? = null

    @Synchronized
    fun enqueue(payload: PendingQuickFillPayload?) {
        pending = if (payload != null && payload.hasAnyCredential) payload else null
    }

    @Synchronized
    fun peekValid(nowMs: Long = System.currentTimeMillis()): PendingQuickFillPayload? {
        val current = pending ?: return null
        if (current.isExpired(nowMs, ttlMs)) {
            pending = null
            return null
        }
        return current
    }

    @Synchronized
    fun consume(nowMs: Long = System.currentTimeMillis()): PendingQuickFillPayload? {
        val current = pending ?: return null
        pending = null
        return if (current.isExpired(nowMs, ttlMs)) null else current
    }

    @Synchronized
    fun clear() {
        pending = null
    }
}

/**
 * Pure Kotlin policy gating AccessibilityService eventTypes for zero idle battery drain.
 * - Idle / no valid pending Quick Fill payload -> eventTypes = 0
 * - Active pending Quick Fill payload -> activeEventMask (WINDOW_STATE_CHANGED | WINDOW_CONTENT_CHANGED)
 */
class AccessibilityEventGate(
    private val queue: PendingQuickFillQueue,
    private val activeEventMask: Int,
) {
    @Volatile
    private var currentEventTypes: Int = 0

    fun getCurrentEventTypes(): Int = currentEventTypes

    @Synchronized
    fun computeDesiredEventTypes(nowMs: Long = System.currentTimeMillis()): Int {
        return if (queue.peekValid(nowMs) != null) activeEventMask else 0
    }

    @Synchronized
    fun sync(
        nowMs: Long = System.currentTimeMillis(),
        applyEventTypes: (Int) -> Unit,
    ): Int {
        val desired = computeDesiredEventTypes(nowMs)
        if (currentEventTypes != desired) {
            currentEventTypes = desired
            applyEventTypes(desired)
        }
        return desired
    }

    @Synchronized
    fun forceIdle(applyEventTypes: (Int) -> Unit) {
        if (currentEventTypes != 0) {
            currentEventTypes = 0
            applyEventTypes(0)
        }
    }
}

object AutofillLockPolicy {
    fun canServeCredentials(isVaultUnlocked: Boolean): Boolean = isVaultUnlocked
}

object AutofillAadSpec {
    const val INDEX_V2 = "multipad:autofill:index:v2"
    const val PENDING_V2 = "multipad:autofill:pending:v2"
    const val BIOMETRIC_MK_V1 = "multipad:biometric:mk:v1"
}

/**
 * Policy gating AssistStructure ViewNode.webDomain extraction.
 * Non-browser apps can spoof webDomain on custom views/WebViews, so webDomain
 * is ONLY trusted when the foreground package is a certificate-verified browser.
 */
object WebDomainPolicy {
    fun shouldTrustWebDomain(isVerifiedBrowser: Boolean): Boolean = isVerifiedBrowser
}

/**
 * Verifies Android browser APK signing certificate SHA-256 digests so a malicious
 * sideloaded APK cannot spoof a browser package name to abuse webDomain or URL-bar extraction.
 */
object BrowserSignatureVerifier {
    // Official release signing certificate SHA-256 fingerprints (lowercase hex, no colons).
    val TRUSTED_BROWSER_CERT_SHA256: Map<String, Set<String>> = mapOf(
        // Google Chrome (Google LLC release signing key)
        "com.android.chrome" to setOf(
            "f0fd6c5b410f25cb25c3b53346c8972fae30f8ee7411df910480ad6b2d60db83",
        ),
        "com.chrome.beta" to setOf(
            "f0fd6c5b410f25cb25c3b53346c8972fae30f8ee7411df910480ad6b2d60db83",
        ),
        "com.chrome.dev" to setOf(
            "f0fd6c5b410f25cb25c3b53346c8972fae30f8ee7411df910480ad6b2d60db83",
        ),
        "com.chrome.canary" to setOf(
            "f0fd6c5b410f25cb25c3b53346c8972fae30f8ee7411df910480ad6b2d60db83",
        ),
        // Mozilla Firefox family
        "org.mozilla.firefox" to setOf(
            "a78b62a5165b4494b2fead9e76a280d22d937fee6251aece599446b2ea319b04",
        ),
        "org.mozilla.firefox_beta" to setOf(
            "a78b62a5165b4494b2fead9e76a280d22d937fee6251aece599446b2ea319b04",
            "f562c08f30778686d2a47b858f45e9ef357083085cb2891a96c409f360e9cab9",
        ),
        "org.mozilla.fenix" to setOf(
            "5004779088e7f988d5bc5cc5f8798febf4f8cd084a1b2a46efd4c8ee4aeaf211",
            "77eac4ceed36afefba76179931dd4cc195ab0cd54baf355d215e7bbdd28e402a",
            "f562c08f30778686d2a47b858f45e9ef357083085cb2891a96c409f360e9cab9",
        ),
        "org.mozilla.focus" to setOf(
            "6203a473be36d64ee37f87fa500edbc79eab930610ab9b9fa4ca7d5c1f1b4ffc",
        ),
        // Brave Browser
        "com.brave.browser" to setOf(
            "9c2db70513515fdbfbbc585b3edf3d7123d4dc67c94ffd306361c1d79bbf18ac",
        ),
        // Microsoft Edge
        "com.microsoft.emmx" to setOf(
            "f6a17139956be7c7dd0e537710025dd21690ae805b20b619eed9d6678ac46b28",
            "01e1999710a82c2749b4d50c445dc85d670b6136089d0a766a73827c82a1eac9",
        ),
        // Samsung Internet
        "com.sec.android.app.sbrowser" to setOf(
            "34df0e7a9f1cf1892e45c056b4973cd81ccf148a4050d11aea4ac5a65f900a42",
        ),
        // Opera
        "com.opera.browser" to setOf(
            "5d6afbf87f652af04647ada0df634cf22370900b164b09d50bd23aa2cb5285b8",
        ),
        // DuckDuckGo
        "com.duckduckgo.mobile.android" to setOf(
            "bb7bb31c573c46a1da7fc5c528a6acf432108456feec50810c7f33694eb3d2d4",
        ),
        // Vivaldi
        "com.vivaldi.browser" to setOf(
            "e8a78544655ba8c09817f732768f5689b1662ec4b2bc5a0bc0ec138d33ca3d1e",
        ),
    )

    fun normalizeDigest(raw: String): String =
        raw.trim().lowercase(Locale.US).replace(":", "").replace(" ", "")

    fun sha256Hex(certBytes: ByteArray): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(certBytes)
        val sb = StringBuilder(digest.size * 2)
        for (b in digest) {
            sb.append(String.format(Locale.US, "%02x", b.toInt() and 0xff))
        }
        return sb.toString()
    }

    fun isVerifiedBrowser(packageName: String, installedCertSha256s: Set<String>): Boolean {
        val cleanPkg = packageName.trim().lowercase(Locale.US)
        val expected = TRUSTED_BROWSER_CERT_SHA256[cleanPkg] ?: return false
        if (installedCertSha256s.isEmpty()) return false
        return installedCertSha256s.any { normalizeDigest(it) in expected }
    }
}

/**
 * Cryptographic in-process single-use nonce registry used to authenticate internal
 * quick-search / autofill-auth intents dispatched to exported MainActivity.
 */
object InternalIntentAuthenticator {
    const val DEFAULT_TTL_MS = 60_000L
    private const val MAX_ACTIVE_NONCES = 32
    private val secureRandom = SecureRandom()
    private val lock = Any()
    private val nonces = LinkedHashMap<String, Long>()

    fun issueNonce(nowMs: Long = System.currentTimeMillis()): String = synchronized(lock) {
        pruneExpiredLocked(nowMs)
        while (nonces.size >= MAX_ACTIVE_NONCES) {
            val oldest = nonces.keys.firstOrNull() ?: break
            nonces.remove(oldest)
        }
        val bytes = ByteArray(32)
        secureRandom.nextBytes(bytes)
        val sb = StringBuilder(bytes.size * 2)
        for (b in bytes) {
            sb.append(String.format(Locale.US, "%02x", b.toInt() and 0xff))
        }
        val token = sb.toString()
        nonces[token] = nowMs
        token
    }

    fun consumeAndVerify(
        token: String?,
        nowMs: Long = System.currentTimeMillis(),
        ttlMs: Long = DEFAULT_TTL_MS,
    ): Boolean = synchronized(lock) {
        pruneExpiredLocked(nowMs, ttlMs)
        if (token.isNullOrBlank() || token.length != 64) return false
        val candidateBytes = token.toByteArray(Charsets.UTF_8)
        var matchedKey: String? = null
        for ((stored, issuedAt) in nonces) {
            if (nowMs >= issuedAt && (nowMs - issuedAt) <= ttlMs) {
                if (MessageDigest.isEqual(stored.toByteArray(Charsets.UTF_8), candidateBytes)) {
                    matchedKey = stored
                }
            }
        }
        if (matchedKey != null) {
            nonces.remove(matchedKey)
            return true
        }
        return false
    }

    fun clearAll() = synchronized(lock) {
        nonces.clear()
    }

    private fun pruneExpiredLocked(nowMs: Long, ttlMs: Long = DEFAULT_TTL_MS) {
        val it = nonces.entries.iterator()
        while (it.hasNext()) {
            val entry = it.next()
            if (nowMs < entry.value || (nowMs - entry.value) > ttlMs) {
                it.remove()
            }
        }
    }
}
