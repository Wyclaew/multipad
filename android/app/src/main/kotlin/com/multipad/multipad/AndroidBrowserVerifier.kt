package com.multipad.multipad

import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import java.util.Locale

/**
 * Android runtime helper that reads an installed package's signing certificates
 * and verifies them against [BrowserSignatureVerifier.TRUSTED_BROWSER_CERT_SHA256].
 */
object AndroidBrowserVerifier {
    fun isVerifiedBrowserPackage(context: Context, packageName: String?): Boolean {
        if (packageName.isNullOrBlank()) return false
        val cleanPkg = packageName.trim().lowercase(Locale.US)
        if (!BrowserSignatureVerifier.TRUSTED_BROWSER_CERT_SHA256.containsKey(cleanPkg)) {
            return false
        }
        val certDigests = getInstalledSigningCertSha256s(context.packageManager, cleanPkg)
        return BrowserSignatureVerifier.isVerifiedBrowser(cleanPkg, certDigests)
    }

    private fun getInstalledSigningCertSha256s(
        packageManager: PackageManager,
        packageName: String,
    ): Set<String> {
        return try {
            val certs = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                val info = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    packageManager.getPackageInfo(
                        packageName,
                        PackageManager.PackageInfoFlags.of(
                            PackageManager.GET_SIGNING_CERTIFICATES.toLong(),
                        ),
                    )
                } else {
                    @Suppress("DEPRECATION")
                    packageManager.getPackageInfo(
                        packageName,
                        PackageManager.GET_SIGNING_CERTIFICATES,
                    )
                }
                val signingInfo = info.signingInfo ?: return emptySet()
                if (signingInfo.hasMultipleSigners()) {
                    signingInfo.apkContentsSigners
                } else {
                    signingInfo.signingCertificateHistory
                }
            } else {
                @Suppress("DEPRECATION")
                val info = packageManager.getPackageInfo(
                    packageName,
                    PackageManager.GET_SIGNATURES,
                )
                @Suppress("DEPRECATION")
                info.signatures
            }

            if (certs == null || certs.isEmpty()) return emptySet()
            certs.map { BrowserSignatureVerifier.sha256Hex(it.toByteArray()) }.toSet()
        } catch (_: Exception) {
            emptySet()
        }
    }
}
