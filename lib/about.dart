import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'theme.dart';

/// Settings > About: professional app information — Privacy Policy,
/// Security, Terms of Use and Open Source Licences. Pure English.
/// The app is fully offline: no account, no ads, no tracking, and
/// documents never leave the phone unless the user shares them.
class AboutPage extends StatelessWidget {
  const AboutPage({super.key});

  Future<void> _open(String url) async {
    try {
      await launchUrl(Uri.parse(url),
          mode: LaunchMode.externalApplication);
    } catch (_) {}
  }

  Widget _tile(BuildContext context, IconData icon, String title,
      String subtitle, VoidCallback onTap) {
    return Card(
      child: ListTile(
        leading: Icon(icon, color: kPrimary),
        title: Text(title,
            style: const TextStyle(
                fontWeight: FontWeight.w700, color: kInk)),
        subtitle: Text(subtitle),
        trailing: const Icon(Icons.chevron_right, color: kMuted),
        onTap: onTap,
      ),
    );
  }

  void _doc(BuildContext context, String title, String body) {
    Navigator.push(
      context,
      MaterialPageRoute(
          builder: (_) => _LegalDocPage(title: title, body: body)),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('About')),
      body: PastelBackground(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Card(
              child: Padding(
                padding: const EdgeInsets.all(18),
                child: Column(children: [
                  Container(
                    width: 84,
                    height: 84,
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(colors: [
                        Color(0xFF066CFF),
                        Color(0xFF9B5DE5),
                      ]),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: const Center(
                      child: Text('SP',
                          style: TextStyle(
                              color: Colors.white,
                              fontSize: 34,
                              fontWeight: FontWeight.w900)),
                    ),
                  ),
                  const SizedBox(height: 12),
                  const Text('SP Docs Pro',
                      style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w800,
                          color: kInk)),
                  const SizedBox(height: 4),
                  const Text('PDF Reader, Editor & Tools',
                      style: TextStyle(color: kMuted)),
                  const SizedBox(height: 4),
                  const Text('Version 2.0.3',
                      style: TextStyle(color: kMuted)),
                  const SizedBox(height: 10),
                  const Text(
                    'A fast, fully offline document app. Read, edit, '
                    'annotate and convert PDF, PPT, Word and Excel files '
                    '— every tool is free, with no premium plan.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: kInk, height: 1.45),
                  ),
                  const SizedBox(height: 10),
                  const Text('Developed by SHUBHAM KUMAWAT',
                      style: TextStyle(
                          fontWeight: FontWeight.w700, color: kInk)),
                  const Text('Made in India',
                      style: TextStyle(color: kMuted)),
                ]),
              ),
            ),
            const SizedBox(height: 14),
            _tile(context, Icons.privacy_tip_outlined, 'Privacy Policy',
                'Your files stay on your phone', () {
              _doc(context, 'Privacy Policy', kPrivacyPolicy);
            }),
            _tile(context, Icons.shield_outlined, 'Security',
                'App lock, private folder and encryption', () {
              _doc(context, 'Security', kSecurityInfo);
            }),
            _tile(context, Icons.description_outlined, 'Terms of Use',
                'Rules for using SP Docs Pro', () {
              _doc(context, 'Terms of Use', kTermsOfUse);
            }),
            _tile(context, Icons.article_outlined,
                'Open Source Licences',
                'Third-party software used in this app', () {
              showLicensePage(
                context: context,
                applicationName: 'SP Docs Pro',
                applicationVersion: '2.0.3',
                applicationLegalese:
                    '© SHUBHAM KUMAWAT. All rights reserved.',
              );
            }),
            _tile(context, Icons.play_circle_outline, 'Watch demo video',
                '1-minute feature tour on YouTube', () {
              _open('https://youtube.com/shorts/D3V2ThAAchE');
            }),
            _tile(context, Icons.camera_alt_outlined, 'Instagram support',
                '@shubham.kumawat__', () {
              _open('https://ig.me/m/shubham.kumawat__');
            }),
            _tile(context, Icons.email_outlined, 'Email support',
                'Shubhamkmwt68@gmail.com', () {
              _open(
                  'mailto:Shubhamkmwt68@gmail.com?subject=SP%20Docs%20Pro%20support');
            }),
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 22),
              child: Center(
                child: Text('SP Docs Pro · SHUBHAM KUMAWAT',
                    style: TextStyle(
                        color: kMuted,
                        letterSpacing: 2,
                        fontWeight: FontWeight.bold)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _LegalDocPage extends StatelessWidget {
  final String title;
  final String body;
  const _LegalDocPage({required this.title, required this.body});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: PastelBackground(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(18),
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(18),
              child: SelectableText(body,
                  style: const TextStyle(
                      color: kInk, height: 1.55, fontSize: 15)),
            ),
          ),
        ),
      ),
    );
  }
}

const kPrivacyPolicy = '''
Privacy Policy — SP Docs Pro
Last updated: 1 January 2027

SP Docs Pro is developed by SHUBHAM KUMAWAT. This policy explains, in plain language, how the app handles your information.

1. Fully offline by design
SP Docs Pro works without an internet connection. The app has no user accounts, no sign-in, no advertising and no analytics or tracking of any kind. We do not collect, store or sell any personal data, because the app never sends your data to us or to anyone else.

2. Your documents stay on your phone
Every file you open, edit, convert or create is processed on your device only. Documents, photos, signatures, notes and annotations are never uploaded to a server. A file leaves your phone only when you choose to share or save it somewhere yourself (for example, sending it on WhatsApp or saving it to phone storage).

3. Permissions — why they are asked
SP Docs Pro asks for a permission only when you first use the feature that needs it. You can review or change every permission in Settings > Permissions or in your phone settings.
• Camera: only when you scan a page or take a photo for a document.
• Photos: only when you choose photos for Image to PDF, a page, a signature or your account photo.
• Files & documents: Android lets the app read only the file you select in the file picker. The app does not ask for access to all files on your phone.
• Save to phone storage: on Android 10 and newer, saving to Downloads or Gallery needs no storage permission. Older Android versions ask once.
• Fingerprint / phone PIN: only to unlock the app when you turn App lock on.
• Microphone, location, contacts and notifications: not used. Read-aloud uses your phone's text-to-speech voices and does not record you.
You can deny any permission; only the related feature will be unavailable.

4. Data stored inside the app
To make the app convenient, the following stays in the app's private storage on your phone: recent and favourite file references, reading position, bookmarks, settings (such as watermark text, sound and theme), files you save into the app library, and files you place in the Private Folder. Deleting the app deletes this data. You can also clear cache and saved files any time from Settings > Storage.

5. Private Folder
Files in the Private Folder are hidden inside the app, protected by your PIN, and screenshots and screen recording are blocked while you are inside it. These files are stored only on your device.

6. Third-party services
The app does not include advertising networks or analytics services. Optical character recognition (OCR) and text-to-speech run on your device; your phone's system may download language data once for OCR/TTS voices. When you tap Instagram or Email support, that app opens under its own privacy policy.

7. Children
SP Docs Pro is a general document tool and does not knowingly collect information from anyone, including children, because it collects no information at all.

8. Changes to this policy
If this policy changes, the updated version will be included in the app and the date above will change.

9. Contact
Questions about privacy: message us on Instagram @shubham.kumawat__ or email Shubhamkmwt68@gmail.com.
''';

const kSecurityInfo = '''
Security — SP Docs Pro

Your documents are protected by keeping them on your device and by the following built-in safeguards:

• No cloud, no account: there is no server copy of your files to leak, and no password for anyone to steal.
• App lock: optionally require your fingerprint or phone PIN before SP Docs Pro opens.
• Private Folder PIN: files placed in the Private Folder need a 4-digit PIN with a hint you set. Screenshots and screen recording are blocked inside the Private Folder, and its files never appear in the Storage list.
• PDF password protection: the Lock tool encrypts a PDF with a password you choose (AES encryption). Keep that password safe — without it, a locked PDF cannot be opened, including by us.
• Save as copy: editing can always save a new copy, so your original file stays untouched until you choose "Save in Original".
• Permissions stay minimal: the app asks only for what a feature needs, at the moment you use it.

Good habits we recommend: keep a backup of important documents, use a strong and unique password for locked PDFs, and download SP Docs Pro updates only from official listings.

Support: Instagram @shubham.kumawat__ · Email Shubhamkmwt68@gmail.com.
''';

const kTermsOfUse = '''
Terms of Use — SP Docs Pro
Last updated: 1 January 2027

By using SP Docs Pro ("the app"), developed by SHUBHAM KUMAWAT, you agree to these terms.

1. Licence to use
You are granted a free, personal, non-exclusive licence to install and use the app on your own devices. All tools in the app are free; there is no premium plan.

2. Ownership
The app, its name, logo, design and code are the property of SHUBHAM KUMAWAT. You may not copy, modify, redistribute, sell or present the app (or a renamed copy of it) as your own work. Third-party open-source components remain under their own licences — see Settings > About > Open Source Licences.

3. Your documents
Your files belong to you. The app processes them only on your device. You are responsible for having the right to open, edit, convert and share the documents you use with the app, and for keeping your own backups.

4. Acceptable use
Do not use the app for unlawful purposes, including creating forged documents, removing protection from documents you do not own, or infringing anyone's copyright or privacy.

5. No warranty
The app is provided "as is", without warranty of any kind. While we work hard to keep every tool accurate and safe, we cannot guarantee that every file will open or convert perfectly. Always keep the original of an important document.

6. Limitation of liability
To the maximum extent permitted by law, the developer is not liable for loss of data, documents or profits arising from use of the app. Using "Save as copy" and keeping backups protects you against accidental changes.

7. Changes
Features and these terms may be updated in future versions. Continued use of the app after an update means you accept the updated terms.

8. Contact
Support: Instagram @shubham.kumawat__ · Email Shubhamkmwt68@gmail.com.
''';
