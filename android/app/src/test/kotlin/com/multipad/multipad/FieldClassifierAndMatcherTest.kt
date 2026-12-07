package com.multipad.multipad

import org.junit.Assert.*
import org.junit.Test

class FieldClassifierAndMatcherTest {

    @Test
    fun testUrlBarExclusion_evenWithAutofillHintsAndNonPassword() {
        val chromeBar = FieldClassifier.FieldMetadata(
            idEntry = "com.android.chrome:id/url_bar",
            hintText = "Search or type web address",
            autofillHints = listOf("url"),
            inputType = FieldClassifier.TYPE_CLASS_TEXT,
            isPasswordFlag = false,
        )
        assertEquals(FieldClassifier.FieldRole.URL_BAR, FieldClassifier.classify(chromeBar).role)

        val firefoxBar = FieldClassifier.FieldMetadata(
            idEntry = "org.mozilla.fenix:id/mozac_browser_toolbar_edit_url_view",
            autofillHints = listOf("text"),
            isPasswordFlag = false,
        )
        assertEquals(FieldClassifier.FieldRole.URL_BAR, FieldClassifier.classify(firefoxBar).role)
    }

    @Test
    fun testNoCatchAllNotPasswordRegression() {
        // Regression test: an arbitrary non-password field with no login/username signals
        // must classify as NONE, never USERNAME (fixes the old `|| !node.isPassword` bug).
        val genericField = FieldClassifier.FieldMetadata(
            idEntry = "comment_input",
            hintText = "Write a reply",
            inputType = FieldClassifier.TYPE_CLASS_TEXT,
            isPasswordFlag = false,
        )
        assertEquals(FieldClassifier.FieldRole.NONE, FieldClassifier.classify(genericField).role)

        val explicitUser = FieldClassifier.FieldMetadata(
            idEntry = "login_email",
            hintText = "E-posta",
            inputType = FieldClassifier.TYPE_CLASS_TEXT or FieldClassifier.TYPE_TEXT_VARIATION_EMAIL_ADDRESS,
            isPasswordFlag = false,
        )
        val userResult = FieldClassifier.classify(explicitUser)
        assertEquals(FieldClassifier.FieldRole.USERNAME, userResult.role)
        assertTrue(userResult.isExplicitUsername)

        val passField = FieldClassifier.FieldMetadata(
            idEntry = "pass_input",
            inputType = FieldClassifier.TYPE_CLASS_TEXT or FieldClassifier.TYPE_TEXT_VARIATION_PASSWORD,
            isPasswordFlag = true,
        )
        assertEquals(FieldClassifier.FieldRole.PASSWORD, FieldClassifier.classify(passField).role)
    }

    @Test
    fun testSplitOtpDetection_nativeMaxTextLengthAndHtmlAttributes() {
        for (i in 1..6) {
            val box = FieldClassifier.FieldMetadata(
                idEntry = "otp_$i",
                inputType = FieldClassifier.TYPE_CLASS_NUMBER,
                maxTextLength = 1,
            )
            val result = FieldClassifier.classify(box, currentSplitBoxCount = i - 1)
            assertEquals(FieldClassifier.FieldRole.SPLIT_OTP, result.role)
            assertEquals(i, result.splitOtpIndex)
        }

        val htmlSingleChar = FieldClassifier.FieldMetadata(
            idEntry = "",
            hintText = "2FA code",
            htmlTag = "input",
            htmlAttributes = listOf("maxlength=1"),
            inputType = FieldClassifier.TYPE_CLASS_NUMBER,
        )
        assertEquals(FieldClassifier.FieldRole.SPLIT_OTP, FieldClassifier.classify(htmlSingleChar, 2).role)

        // Generic numeric maxTextLength=1 box without keyword is detected via isSingleCharBox helper
        val genericBox = FieldClassifier.FieldMetadata(
            idEntry = "box_a",
            inputType = FieldClassifier.TYPE_CLASS_NUMBER,
            maxTextLength = 1,
        )
        assertTrue(FieldClassifier.isSingleCharBox(genericBox))
        assertEquals(FieldClassifier.FieldRole.NONE, FieldClassifier.classify(genericBox).role)
    }

    @Test
    fun testSingleOtpAndExcludeKeywords() {
        val totpField = FieldClassifier.FieldMetadata(
            idEntry = "two_factor_field",
            hintText = "Tek kullanımlık doğrulama kodu",
            contentDescription = "Authenticator TOTP",
            inputType = FieldClassifier.TYPE_CLASS_NUMBER,
        )
        assertEquals(FieldClassifier.FieldRole.SINGLE_OTP, FieldClassifier.classify(totpField).role)

        val excludedInputs = listOf(
            FieldClassifier.FieldMetadata(idEntry = "zip_code", hintText = "Postal code"),
            FieldClassifier.FieldMetadata(idEntry = "promo_code", hintText = "Coupon code"),
            FieldClassifier.FieldMetadata(idEntry = "card_cvv", hintText = "Security CVV code"),
            FieldClassifier.FieldMetadata(idEntry = "country_code", hintText = "Country code"),
        )
        for (meta in excludedInputs) {
            assertNotEquals(
                "Excluded field '${meta.idEntry}' must not be classified as SINGLE_OTP",
                FieldClassifier.FieldRole.SINGLE_OTP,
                FieldClassifier.classify(meta).role,
            )
            assertNotEquals(
                "Excluded field '${meta.idEntry}' must not be classified as SPLIT_OTP",
                FieldClassifier.FieldRole.SPLIT_OTP,
                FieldClassifier.classify(meta).role,
            )
        }

        // Non-delimited "code" substrings (barcode/encode/decode) must return NONE
        val nonOtpSubstrings = listOf(
            FieldClassifier.FieldMetadata(idEntry = "barcode", hintText = "Scan barcode"),
            FieldClassifier.FieldMetadata(idEntry = "decode_input", hintText = "Decode text"),
            FieldClassifier.FieldMetadata(idEntry = "encode_payload", hintText = "Encode value"),
        )
        for (meta in nonOtpSubstrings) {
            assertEquals(
                "Substring '${meta.idEntry}' must classify as NONE",
                FieldClassifier.FieldRole.NONE,
                FieldClassifier.classify(meta).role,
            )
        }

        // zip_code must be excluded from OTP and not matched as USERNAME
        val zipMeta = FieldClassifier.FieldMetadata(idEntry = "zip_code", hintText = "Postal code")
        assertTrue(FieldClassifier.hasOtpExcludeKeyword("zip_code postal code"))
        assertEquals(FieldClassifier.FieldRole.NONE, FieldClassifier.classify(zipMeta).role)

        // Word-delimited code/token/kod signals MUST still classify as SINGLE_OTP
        val validOtpSignals = listOf(
            FieldClassifier.FieldMetadata(idEntry = "auth_code"),
            FieldClassifier.FieldMetadata(idEntry = "otp_input", hintText = "verification code"),
            FieldClassifier.FieldMetadata(idEntry = "2fa_kod"),
            FieldClassifier.FieldMetadata(idEntry = "sms_token"),
            FieldClassifier.FieldMetadata(
                idEntry = "dogrulama_kodu",
                hintText = "Doğrulama kodu",
                inputType = FieldClassifier.TYPE_CLASS_NUMBER,
            ),
            FieldClassifier.FieldMetadata(
                idEntry = "masked_otp",
                hintText = "2FA code",
                inputType = FieldClassifier.TYPE_CLASS_NUMBER,
                isPasswordFlag = true,
            ),
        )
        for (meta in validOtpSignals) {
            assertEquals(
                "Delimited OTP field '${meta.idEntry}' must classify as SINGLE_OTP",
                FieldClassifier.FieldRole.SINGLE_OTP,
                FieldClassifier.classify(meta).role,
            )
        }

        // Turkish password confirmation fields MUST classify as PASSWORD, never SINGLE_OTP
        val turkishConfirmPass = FieldClassifier.FieldMetadata(
            idEntry = "confirm_password",
            hintText = "Şifre doğrulama",
            inputType = FieldClassifier.TYPE_CLASS_TEXT or FieldClassifier.TYPE_TEXT_VARIATION_PASSWORD,
            isPasswordFlag = true,
        )
        assertEquals(FieldClassifier.FieldRole.PASSWORD, FieldClassifier.classify(turkishConfirmPass).role)

        val turkishParolaDogrulama = FieldClassifier.FieldMetadata(
            idEntry = "parola_dogrulama",
            hintText = "Parola doğrulama",
            inputType = FieldClassifier.TYPE_CLASS_TEXT or FieldClassifier.TYPE_TEXT_VARIATION_PASSWORD,
            isPasswordFlag = true,
        )
        assertEquals(FieldClassifier.FieldRole.PASSWORD, FieldClassifier.classify(turkishParolaDogrulama).role)

        // Literal OTP phrases ("Tek kullanımlık şifre" / "One-time password") MUST still classify as SINGLE_OTP
        val turkishOneTimePassword = FieldClassifier.FieldMetadata(
            idEntry = "otp_input",
            hintText = "Tek kullanımlık şifre",
            inputType = FieldClassifier.TYPE_CLASS_NUMBER,
        )
        assertEquals(FieldClassifier.FieldRole.SINGLE_OTP, FieldClassifier.classify(turkishOneTimePassword).role)

        val englishOneTimePassword = FieldClassifier.FieldMetadata(
            idEntry = "auth_field",
            hintText = "One-time password",
            inputType = FieldClassifier.TYPE_CLASS_NUMBER,
        )
        assertEquals(FieldClassifier.FieldRole.SINGLE_OTP, FieldClassifier.classify(englishOneTimePassword).role)

        // barcode_1 -> NONE, passcode_1 -> PASSWORD (must NOT match SPLIT_OTP via code_1 substring)
        val barcodeBox = FieldClassifier.FieldMetadata(
            idEntry = "barcode_1",
            hintText = "Barcode digit 1",
            inputType = FieldClassifier.TYPE_CLASS_NUMBER,
            maxTextLength = 1,
        )
        assertEquals(FieldClassifier.FieldRole.NONE, FieldClassifier.classify(barcodeBox).role)

        val passcodeBox = FieldClassifier.FieldMetadata(
            idEntry = "passcode_1",
            hintText = "Passcode",
            inputType = FieldClassifier.TYPE_CLASS_NUMBER,
            maxTextLength = 1,
        )
        assertEquals(FieldClassifier.FieldRole.PASSWORD, FieldClassifier.classify(passcodeBox).role)
    }

    @Test
    fun testLocalizedSearchBarExclusion() {
        val searchInputs = listOf(
            "Search or type web address",
            "Web adresi arayın veya yazın",
            "Arayin veya adres yazin",
            "Arama kutusu",
            "Ara",
            "Filter items",
            "Search user",
            "Kullanıcı ara",
        )
        for (hint in searchInputs) {
            val meta = FieldClassifier.FieldMetadata(
                idEntry = "search_input",
                hintText = hint,
                inputType = FieldClassifier.TYPE_CLASS_TEXT,
            )
            assertTrue("Expected '$hint' to be recognized as search field", FieldClassifier.isSearchField(hint))
            assertEquals(FieldClassifier.FieldRole.NONE, FieldClassifier.classify(meta).role)
        }

        // Financial "Hesap tutarı" must classify as NONE, while login "Hesap adı" classifies as USERNAME
        val hesapTutari = FieldClassifier.FieldMetadata(
            idEntry = "hesap_tutari",
            hintText = "Hesap tutarı",
            inputType = FieldClassifier.TYPE_CLASS_NUMBER,
        )
        assertEquals(FieldClassifier.FieldRole.NONE, FieldClassifier.classify(hesapTutari).role)

        val hesapAdi = FieldClassifier.FieldMetadata(
            idEntry = "hesap_input",
            hintText = "Hesap adı",
            inputType = FieldClassifier.TYPE_CLASS_TEXT,
        )
        assertEquals(FieldClassifier.FieldRole.USERNAME, FieldClassifier.classify(hesapAdi).role)

        // Underscore-joined search resource IDs must classify as NONE (even with empty hints)
        val underscoreSearchIds = listOf(
            "search_user",
            "kullanici_ara",
            "arama_kutusu",
            "user_filter",
        )
        for (id in underscoreSearchIds) {
            val meta = FieldClassifier.FieldMetadata(
                idEntry = id,
                hintText = "",
                inputType = FieldClassifier.TYPE_CLASS_TEXT,
            )
            assertEquals(
                "Underscore search id '$id' must classify as NONE",
                FieldClassifier.FieldRole.NONE,
                FieldClassifier.classify(meta).role,
            )
        }
    }

    @Test
    fun testTurkishAllCapsCaseFoldingAndConfirmationFields() {
        // ALL-CAPS Turkish 'İ' (U+0130) must fold without U+0307 breaking keyword matching
        val allCapsPasswordCases = listOf(
            FieldClassifier.FieldMetadata(
                idEntry = "field_2",
                hintText = "ŞİFRE DOĞRULAMA",
                inputType = FieldClassifier.TYPE_CLASS_TEXT,
                isPasswordFlag = false,
            ),
            FieldClassifier.FieldMetadata(
                idEntry = "field_1",
                hintText = "ŞİFRE",
                inputType = FieldClassifier.TYPE_CLASS_TEXT,
                isPasswordFlag = false,
            ),
            FieldClassifier.FieldMetadata(
                idEntry = "field_1",
                hintText = "YENİ ŞİFRE",
                inputType = FieldClassifier.TYPE_CLASS_TEXT,
                isPasswordFlag = false,
            ),
            FieldClassifier.FieldMetadata(
                idEntry = "field_1",
                hintText = "ŞİFRE TEKRAR",
                inputType = FieldClassifier.TYPE_CLASS_TEXT,
                isPasswordFlag = false,
            ),
            FieldClassifier.FieldMetadata(
                idEntry = "field_1",
                hintText = "GİRİŞ ŞİFRESİ",
                inputType = FieldClassifier.TYPE_CLASS_TEXT,
                isPasswordFlag = false,
            ),
        )
        for (meta in allCapsPasswordCases) {
            assertEquals(
                "ALL-CAPS Turkish password hint '${meta.hintText}' must classify as PASSWORD",
                FieldClassifier.FieldRole.PASSWORD,
                FieldClassifier.classify(meta).role,
            )
        }

        val allCapsOtp = FieldClassifier.FieldMetadata(
            idEntry = "field_1",
            hintText = "DOĞRULAMA KODU",
            inputType = FieldClassifier.TYPE_CLASS_NUMBER,
        )
        assertEquals(FieldClassifier.FieldRole.SINGLE_OTP, FieldClassifier.classify(allCapsOtp).role)

        val allCapsBalance = FieldClassifier.FieldMetadata(
            idEntry = "field_1",
            hintText = "HESAP BAKİYESİ",
            inputType = FieldClassifier.TYPE_CLASS_TEXT,
        )
        assertEquals(FieldClassifier.FieldRole.NONE, FieldClassifier.classify(allCapsBalance).role)

        // Turkish email/phone confirmation fields ("doğrulama" without OTP/code) must classify as USERNAME
        val confirmEmail = FieldClassifier.FieldMetadata(
            idEntry = "confirm_email",
            hintText = "E-posta doğrulama",
            inputType = FieldClassifier.TYPE_CLASS_TEXT or FieldClassifier.TYPE_TEXT_VARIATION_EMAIL_ADDRESS,
        )
        assertEquals(FieldClassifier.FieldRole.USERNAME, FieldClassifier.classify(confirmEmail).role)

        val confirmPhone = FieldClassifier.FieldMetadata(
            idEntry = "confirm_phone",
            hintText = "Telefon doğrulama",
            inputType = FieldClassifier.TYPE_CLASS_PHONE,
        )
        assertEquals(FieldClassifier.FieldRole.USERNAME, FieldClassifier.classify(confirmPhone).role)

        // Explicit Turkish OTP phrases without "kod" (SMS / 2-step / security verification) remain SINGLE_OTP
        val explicitTurkishOtpCases = listOf(
            FieldClassifier.FieldMetadata(
                idEntry = "sms_field",
                hintText = "SMS doğrulama",
                inputType = FieldClassifier.TYPE_CLASS_NUMBER,
            ),
            FieldClassifier.FieldMetadata(
                idEntry = "two_step_field",
                hintText = "İki adımlı doğrulama",
                inputType = FieldClassifier.TYPE_CLASS_NUMBER,
            ),
            FieldClassifier.FieldMetadata(
                idEntry = "otp_allcaps",
                hintText = "TEK KULLANIMLIK ŞİFRE",
                inputType = FieldClassifier.TYPE_CLASS_NUMBER,
            ),
        )
        for (meta in explicitTurkishOtpCases) {
            assertEquals(
                "Explicit Turkish OTP hint '${meta.hintText}' must classify as SINGLE_OTP",
                FieldClassifier.FieldRole.SINGLE_OTP,
                FieldClassifier.classify(meta).role,
            )
        }
    }

    @Test
    fun testEntryMatcher_excludesAppNoiseAndBrowsersAndRanksDomains() {
        val entries = listOf(
            AutofillCredentialEntry("1", "My App Portal", "https://myapp.example.com", "a@b.com", "p1", ""),
            AutofillCredentialEntry("2", "Twitch", "https://twitch.tv", "streamer", "p2", ""),
            AutofillCredentialEntry("3", "Chrome Sync", "https://chrome.example.com", "c@d.com", "p3", ""),
            AutofillCredentialEntry("4", "Bank Main", "https://bank.com", "alice@bank.com", "p4", ""),
            AutofillCredentialEntry("5", "Bank Alt", "https://login.bank.com", "bob@bank.com", "p5", ""),
            AutofillCredentialEntry("6", "User1 Pages", "https://user1.github.io", "u1", "p6", ""),
            AutofillCredentialEntry("7", "User2 Pages", "https://user2.github.io", "u2", "p7", ""),
        )

        // tv.twitch.android.app must NOT match "My App Portal" via ".app", and MUST match Twitch via alias
        val twitchMatches = EntryMatcher.matchAndRankEntries(
            entries = entries,
            detectedDomains = emptySet(),
            packageName = "tv.twitch.android.app",
        )
        assertEquals(listOf("2"), twitchMatches.map { it.id })

        // Browser with no detectedDomains must NOT match "Chrome Sync" via package token
        val chromeNoDomainMatches = EntryMatcher.matchAndRankEntries(
            entries = entries,
            detectedDomains = emptySet(),
            packageName = "com.android.chrome",
        )
        assertTrue(chromeNoDomainMatches.isEmpty())

        // Exact domain beats subdomain, unless step1Username boosts matching user
        val bankMatches = EntryMatcher.matchAndRankEntries(
            entries = entries,
            detectedDomains = setOf("bank.com"),
            packageName = "com.android.chrome",
        )
        assertEquals(listOf("4", "5"), bankMatches.map { it.id })

        val bankStep1Matches = EntryMatcher.matchAndRankEntries(
            entries = entries,
            detectedDomains = setOf("bank.com"),
            packageName = "com.android.chrome",
            step1Username = "bob@bank.com",
        )
        assertEquals(listOf("5", "4"), bankStep1Matches.map { it.id })

        // step1Username must NEVER match an unrelated entry that didn't match the domain
        val unrelatedStep1 = EntryMatcher.matchAndRankEntries(
            entries = entries,
            detectedDomains = setOf("user1.github.io"),
            packageName = "com.android.chrome",
            step1Username = "bob@bank.com",
        )
        assertEquals(listOf("6"), unrelatedStep1.map { it.id })

        // com.binance.dev must match ONLY Binance (must NOT match ".dev" / "Dev Portal" / "Fly Dev")
        val devEntries = listOf(
            AutofillCredentialEntry("1", "Dev Portal", "https://portal.pages.dev", "u1", "p1", ""),
            AutofillCredentialEntry("2", "Fly Dev", "https://app.fly.dev", "u2", "p2", ""),
            AutofillCredentialEntry("3", "Binance", "https://binance.com", "u3", "p3", ""),
        )
        val binanceMatches = EntryMatcher.matchAndRankEntries(
            entries = devEntries,
            detectedDomains = emptySet(),
            packageName = "com.binance.dev",
        )
        assertEquals(listOf("3"), binanceMatches.map { it.id })
    }
}
