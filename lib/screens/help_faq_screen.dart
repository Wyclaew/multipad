import 'package:flutter/material.dart';
import '../l10n/app_localizations.dart';

class _HelpEntry {
  final String category; // 'migration' | 'faq'
  final IconData icon;
  final Color color;
  final String titleTr;
  final String titleEn;
  final String bodyTr;
  final String bodyEn;

  const _HelpEntry({
    required this.category,
    required this.icon,
    required this.color,
    required this.titleTr,
    required this.titleEn,
    required this.bodyTr,
    required this.bodyEn,
  });

  String title(AppLocalizations l10n) => l10n.isEnglish ? titleEn : titleTr;
  String body(AppLocalizations l10n) => l10n.isEnglish ? bodyEn : bodyTr;
}

class HelpFaqScreen extends StatefulWidget {
  const HelpFaqScreen({super.key});

  @override
  State<HelpFaqScreen> createState() => _HelpFaqScreenState();
}

class _HelpFaqScreenState extends State<HelpFaqScreen> {
  final _searchCtrl = TextEditingController();

  static const List<_HelpEntry> _entries = [
    // --- 2FA Migration Guides ---
    _HelpEntry(
      category: 'migration',
      icon: Icons.qr_code_2_rounded,
      color: Colors.blueAccent,
      titleTr: 'Google Authenticator Aktarımı',
      titleEn: 'Google Authenticator Migration',
      bodyTr:
          '1. Google Authenticator uygulamasını açın.\n'
          '2. Menü -> "Hesapları aktar" -> "Hesapları dışa aktar" yolunu izleyin.\n'
          '3. Aktaracağınız hesapları seçin; ekranda QR kod(lar)ı oluşacaktır.\n'
          '4. MultiPad -> 2FA Kodları -> Aktar -> "QR Tara" ile QR kodlarını sırayla tarayın. Birden fazla QR parçası varsa otomatik birleştirilir.',
      bodyEn:
          '1. Open Google Authenticator.\n'
          '2. Go to Menu -> Transfer accounts -> Export accounts.\n'
          '3. Select the accounts to generate export QR code(s).\n'
          '4. In MultiPad -> 2FA Authenticator -> Import -> Scan QR sequentially. Multi-QR batches merge automatically.',
    ),
    _HelpEntry(
      category: 'migration',
      icon: Icons.security_rounded,
      color: Colors.teal,
      titleTr: 'Microsoft Authenticator Aktarımı',
      titleEn: 'Microsoft Authenticator Migration',
      bodyTr:
          'Microsoft Authenticator kişisel hesaplar için şifresiz toplu TOTP dışa aktarımına izin vermez.\n\n'
          'Nasıl Taşınır?\n'
          '• İlgili web sitelerinin (Google, GitHub, Discord vb.) güvenlik ayarlarından "Authenticator uygulamasını değiştir / Yeni QR" açın ve çıkan QR kodunu MultiPad ile tarayın.\n'
          '• Kurumsal iş/okul Microsoft 365 hesapları yönetici ilkesi nedeniyle yalnızca Microsoft Authenticator Push isteyebilir.',
      bodyEn:
          'Microsoft Authenticator does not export unencrypted TOTP seeds.\n\n'
          'How to migrate:\n'
          '• Re-enroll via each site\'s 2FA settings ("Change Authenticator App") and scan the new otpauth:// QR with MultiPad before removing the old token.\n'
          '• Enterprise Microsoft 365 accounts may require Microsoft Authenticator Push per admin policy.',
    ),
    _HelpEntry(
      category: 'migration',
      icon: Icons.verified_user_rounded,
      color: Colors.green,
      titleTr: 'Duo Mobile Aktarımı',
      titleEn: 'Duo Mobile Migration',
      bodyTr:
          'Kurumsal Duo Push/SSO hesapları cihaz sertifikasına bağlıdır ve başka uygulamaya taşınamaz.\n\n'
          'Duo içinde eklediğiniz standart 6 haneli (3. parti) hesapları ilgili sitenin 2FA ayarlarından yeni QR / Base32 anahtarı üreterek MultiPad\'e aktarabilirsiniz.',
      bodyEn:
          'Enterprise Duo Push/SSO accounts are device-bound and cannot be exported.\n\n'
          'Standard 6-digit third-party TOTP accounts stored in Duo can be moved cleanly by regenerating the 2FA QR/secret on each website and scanning it into MultiPad.',
    ),
    _HelpEntry(
      category: 'migration',
      icon: Icons.folder_zip_outlined,
      color: Colors.deepPurpleAccent,
      titleTr: 'Aegis / 2FAS / Ente Auth / Bitwarden',
      titleEn: 'Aegis / 2FAS / Ente Auth / Bitwarden',
      bodyTr:
          '• Aegis: Ayarlar -> İçe/Dışa Aktar -> Düz JSON dışa aktarın.\n'
          '• 2FAS: Ayarlar -> Yedek -> Parolasız .2fas dosyası kaydedin.\n'
          '• Ente Auth: Ayarlar -> Veri -> Şifresiz metin (otpauth URI) dışa aktarın.\n'
          '• MultiPad -> 2FA Kodları -> Aktar -> "Dosya" butonuyla içe aktarın ve sonrasında şifresiz yedeği cihazınızdan silin.',
      bodyEn:
          '• Aegis / 2FAS / Ente Auth: Export an unencrypted JSON, .2fas, or .txt file.\n'
          '• Open MultiPad -> 2FA Authenticator -> Import -> File to import.\n'
          '• Permanently delete the unencrypted export file afterward.',
    ),

    // --- FAQ & Troubleshooting ---
    _HelpEntry(
      category: 'faq',
      icon: Icons.fingerprint_rounded,
      color: Colors.indigoAccent,
      titleTr: 'Touch ID / Parmak İzi ile Giriş',
      titleEn: 'Touch ID / Biometric Unlock',
      bodyTr:
          '• Biyometrik girişi Ayarlar -> Biyometrik Kilit Açma üzerinden açtığınızda anahtar donanım anahtarlığına güvenli şekilde kaydedilir.\n'
          '• Sonraki açılışlarda kilit ekranı anında Touch ID / Parmak İzi ister.\n'
          '• Üst üste hatalı deneme olursa biyometrik kilit geçici olarak kapanır; ana parolanızla bir kez giriş yaptığınızda otomatik yeniden açılır.',
      bodyEn:
          '• Enable Biometric Unlock in Settings to store your wrapped key in the hardware keychain/keystore.\n'
          '• On future launches, the lock screen prompts Touch ID / Fingerprint immediately.\n'
          '• Repeated failed attempts temporarily pause biometrics until you unlock once with your master password.',
    ),
    _HelpEntry(
      category: 'faq',
      icon: Icons.desktop_mac_outlined,
      color: Colors.blueGrey,
      titleTr: 'macOS İzinleri, İmzalı Kurulum ve Menü Çubuğu',
      titleEn: 'macOS Permissions, Code Signing & Menu Bar',
      bodyTr:
          '• Veritabanı uygulama destek dizininde (Application Support) saklanır; belgeler klasörüne erişim izni gerekmez.\n'
          '• Pencereyi sol üst çarpıdan kapattığınızda Dock\'tan gizlenip menü çubuğunda düşük güçle çalışmaya devam eder.\n'
          '• Menü çubuğu ikonundan pencereyi tekrar açabilir, kasayı kilitleyebilir veya uygulamadan tamamen çıkabilirsiniz.',
      bodyEn:
          '• Vault data is stored in Application Support, avoiding repeated Documents folder prompts.\n'
          '• Closing the window hides the Dock icon while keeping MultiPad ready in the menu bar with minimal power use.\n'
          '• Use the menu bar icon to reopen, lock, or quit completely.',
    ),
    _HelpEntry(
      category: 'faq',
      icon: Icons.extension_outlined,
      color: Colors.orangeAccent,
      titleTr: 'Tarayıcı Eklentisi Kurulumu (Firefox / Chrome / Edge)',
      titleEn: 'Browser Extension Setup (Firefox / Chrome / Edge)',
      bodyTr:
          '1. Ayarlar -> Tarayıcı Köprüsü kartından tarayıcınız için kurulum butonuna tıklayın.\n'
          '2. Eklenti açıldığında kartta görünen 6 haneli eşleştirme PIN kodunu girip bağlayın.\n'
          '3. Tüm iletişim yalnızca cihaz içi yerel döngü (127.0.0.1) üzerinden gerçekleşir; internete veri gönderilmez.',
      bodyEn:
          '1. Open Settings -> Browser Extension Bridge and install the extension for Firefox, Chrome, or Edge.\n'
          '2. Enter the 6-digit pairing PIN in the extension popup to link.\n'
          '3. Communication runs strictly over local loopback (127.0.0.1); nothing leaves your computer.',
    ),
    _HelpEntry(
      category: 'faq',
      icon: Icons.android_rounded,
      color: Colors.lightGreen,
      titleTr: 'Android Otomatik Doldurma ve Hızlı Ayarlar Kartı',
      titleEn: 'Android Autofill & Quick Settings Tile',
      bodyTr:
          '• Ayarlar -> Otomatik Doldurma Ayarları üzerinden MultiPad\'i sistem sağlayıcısı seçin ve Otomatik Doldurma İndeksini etkinleştirin.\n'
          '• Bildirim paneline "MultiPad" hızlı ayarlar kartını (Quick Tile) ekleyerek herhangi bir uygulamada tek dokunuşla parola veya 2FA kodu doldurabilirsiniz.',
      bodyEn:
          '• Open Settings -> Autofill Settings to choose MultiPad as your system autofill service and enable the encrypted Autofill Index.\n'
          '• Add the MultiPad Quick Settings tile to fill passwords or 2FA codes from anywhere in one tap.',
    ),
    _HelpEntry(
      category: 'faq',
      icon: Icons.devices_other_outlined,
      color: Colors.cyan,
      titleTr: 'Bulut Senkronizasyonu ve Bağlı Cihazlar',
      titleEn: 'Cloud Sync & Connected Devices',
      bodyTr:
          '• Verileriniz cihazdan çıkmadan önce AES-256-GCM ile uçtan uca şifrelenir; bulut sunucusu şifrelerinizi göremez.\n'
          '• Ayarlar -> Bağlı Cihazlar ekranından aktif cihazlarınızı görebilir, belirli bir cihazın veya diğer tüm cihazların oturumunu tek tıkla kapatabilirsiniz.',
      bodyEn:
          '• All vault data is encrypted end-to-end with AES-256-GCM before leaving your device.\n'
          '• Open Settings -> Connected Devices to inspect active sessions and sign out individual devices or all other devices.',
    ),
    _HelpEntry(
      category: 'faq',
      icon: Icons.battery_saver_rounded,
      color: Colors.amber,
      titleTr: 'Güç Tasarrufu Modu ve Pil Optimizasyonu',
      titleEn: 'Power Saving Mode & Battery Optimization',
      bodyTr:
          '• Uygulama arka plana geçtiğinde veya kilitlendiğinde canlı 2FA sayaçları ve arka plan bağlantıları otomatik durdurulur.\n'
          '• Ayarlar -> Güç Tasarrufu Modu açıldığında görsel önbellek küçültülür ve arka plan senkronizasyonu en aza indirilir.',
      bodyEn:
          '• Live 2FA tickers and background realtime channels automatically pause when locked or backgrounded.\n'
          '• Enabling Power Saving Mode in Settings trims image cache and minimizes background wakeups.',
    ),
    _HelpEntry(
      category: 'faq',
      icon: Icons.backup_outlined,
      color: Colors.purpleAccent,
      titleTr: 'Yedekleme, Kurtarma ve Sıfır-Bilgi Güvenliği',
      titleEn: 'Backup, Recovery & Zero-Knowledge Security',
      bodyTr:
          '• Ana parolanız hiçbir sunucuda saklanmaz; unutulursa veriler kurtarılamaz.\n'
          '• Ayarlar -> Yedekleme üzerinden Argon2id + AES-GCM şifreli taşınabilir yedek dosyası oluşturup güvenli bir ortamda saklamanız önerilir.',
      bodyEn:
          '• Your master password is never stored on any server; if lost, encrypted vault data cannot be recovered.\n'
          '• Use Settings -> Backup to export an Argon2id + AES-GCM encrypted portable backup regularly.',
    ),
  ];

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final query = _searchCtrl.text.trim().toLowerCase();

    bool matches(_HelpEntry e) {
      if (query.isEmpty) return true;
      return e.title(l10n).toLowerCase().contains(query) ||
          e.body(l10n).toLowerCase().contains(query);
    }

    final migrationEntries =
        _entries.where((e) => e.category == 'migration' && matches(e)).toList();
    final faqEntries =
        _entries.where((e) => e.category == 'faq' && matches(e)).toList();

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.helpFaq),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 780),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
            children: [
              TextField(
                key: const Key('help_faq_search'),
                controller: _searchCtrl,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  hintText: l10n.tr('Konu veya soru ara...', 'Search topics or questions...'),
                  prefixIcon: const Icon(Icons.search),
                  suffixIcon: _searchCtrl.text.isNotEmpty
                      ? IconButton(
                          icon: const Icon(Icons.clear),
                          onPressed: () {
                            _searchCtrl.clear();
                            setState(() {});
                          },
                        )
                      : null,
                  isDense: true,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              if (migrationEntries.isEmpty && faqEntries.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 48),
                  child: Center(
                    child: Text(
                      l10n.tr('Eşleşen konu bulunamadı.', 'No matching topics found.'),
                      style: TextStyle(color: theme.hintColor),
                    ),
                  ),
                ),
              if (migrationEntries.isNotEmpty) ...[
                _HelpSectionTitle(
                  icon: Icons.phonelink_lock_rounded,
                  title: l10n.tr('2FA Aktarım Rehberi', '2FA Migration Guide'),
                ),
                const SizedBox(height: 6),
                ...migrationEntries.map((e) => _HelpAccordionCard(entry: e)),
                const SizedBox(height: 16),
              ],
              if (faqEntries.isNotEmpty) ...[
                _HelpSectionTitle(
                  icon: Icons.help_outline_rounded,
                  title: l10n.tr('Sık Sorulan Sorular', 'Frequently Asked Questions'),
                ),
                const SizedBox(height: 6),
                ...faqEntries.map((e) => _HelpAccordionCard(entry: e)),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _HelpSectionTitle extends StatelessWidget {
  final IconData icon;
  final String title;

  const _HelpSectionTitle({
    required this.icon,
    required this.title,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
      child: Row(
        children: [
          Icon(icon, size: 16, color: theme.colorScheme.primary),
          const SizedBox(width: 8),
          Text(
            title.toUpperCase(),
            style: theme.textTheme.labelSmall?.copyWith(
              letterSpacing: 1.0,
              fontWeight: FontWeight.bold,
              color: theme.colorScheme.primary,
            ),
          ),
        ],
      ),
    );
  }
}

class _HelpAccordionCard extends StatelessWidget {
  final _HelpEntry entry;

  const _HelpAccordionCard({required this.entry});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      elevation: 0,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: theme.colorScheme.outlineVariant.withValues(alpha: 0.45),
        ),
      ),
      child: Theme(
        data: theme.copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          leading: CircleAvatar(
            radius: 17,
            backgroundColor: entry.color.withValues(alpha: 0.14),
            child: Icon(entry.icon, color: entry.color, size: 18),
          ),
          title: Text(
            entry.title(l10n),
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          expandedCrossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              entry.body(l10n),
              style: theme.textTheme.bodyMedium?.copyWith(
                height: 1.5,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
