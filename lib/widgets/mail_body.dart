import 'package:enough_mail/enough_mail.dart' hide MailAccount, ServerConfig;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_widget_from_html_core/flutter_widget_from_html_core.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/html_sanitizer.dart';
import '../services/inline_images.dart';

/// Toont de inhoud van een mail: opgeschoonde HTML of platte tekst met
/// klikbare links. Trackers worden altijd verwijderd; externe afbeeldingen
/// alleen geladen na een tik op "Afbeeldingen laden".
class MailBody extends StatefulWidget {
  final MimeMessage message;

  /// Wordt aangeroepen bij een tik op een mailto:-link.
  final void Function(String address) onMailto;

  /// Externe afbeeldingen meteen laden (instelling of vertrouwde afzender).
  final bool autoLoadImages;

  /// Indien gezet: knop "Altijd voor deze afzender" in de privacybalk.
  final VoidCallback? onTrustSender;

  /// Schaal van de tekst (instelling "Lettergrootte").
  final double textScale;

  const MailBody({
    super.key,
    required this.message,
    required this.onMailto,
    this.autoLoadImages = false,
    this.onTrustSender,
    this.textScale = 1.0,
  });

  @override
  State<MailBody> createState() => _MailBodyState();
}

class _MailBodyState extends State<MailBody> {
  late bool _loadImages = widget.autoLoadImages;
  late final String? _rawHtml = widget.message.decodeTextHtmlPart();
  late final String? _plain = widget.message.decodeTextPlainPart();
  SanitizedHtml? _sanitized;

  /// Of de HTML-versie getoond wordt (anders platte tekst).
  bool _isHtml = false;

  @override
  void initState() {
    super.initState();
    _sanitize();
  }

  void _sanitize() {
    final raw = _rawHtml;
    final plain = (_plain ?? '').trim();
    if (raw != null && raw.trim().isNotEmpty) {
      final s = sanitizeEmailHtml(raw,
          allowRemoteImages: _loadImages,
          inlineImage: (cid) => inlineImageDataUri(widget.message, cid));
      // Blijft er na het opschonen niets zichtbaars over, toon dan de
      // platte-tekstversie in plaats van een leeg vak.
      if (s.hasContent || plain.isEmpty) {
        _isHtml = true;
        _sanitized = s;
        return;
      }
      _isHtml = false;
      _sanitized = SanitizedHtml(plainTextToHtml(plain), s.blockedImages,
          s.removedTrackers, s.cleanedLinks);
      return;
    }
    _isHtml = false;
    _sanitized = SanitizedHtml(plainTextToHtml(plain), 0, 0, 0);
  }

  Future<bool> _onTapUrl(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return true;
    if (uri.isScheme('mailto')) {
      widget.onMailto(uri.path);
      return true;
    }
    if (!(uri.isScheme('http') || uri.isScheme('https') || uri.isScheme('tel'))) {
      return true; // andere schema's negeren
    }
    final cleaned = cleanUrl(url);
    final warning = _sanitized?.suspiciousLinks[url] ??
        _sanitized?.suspiciousLinks[cleaned] ??
        linkHostWarning(cleaned);
    if (!mounted) return true;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Link openen?', style: Theme.of(c).textTheme.titleMedium),
              const SizedBox(height: 8),
              Text(Uri.parse(cleaned).host,
                  style: const TextStyle(fontWeight: FontWeight.bold)),
              const SizedBox(height: 4),
              SelectableText(cleaned,
                  maxLines: 4, style: Theme.of(c).textTheme.bodySmall),
              if (warning != null) ...[
                const SizedBox(height: 12),
                WarningCard([warning]),
              ],
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: cleaned));
                        Navigator.pop(c);
                        ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('Link gekopieerd')));
                      },
                      icon: const Icon(Icons.copy),
                      label: const Text('Kopiëren'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: () {
                        Navigator.pop(c);
                        launchUrl(Uri.parse(cleaned), mode: LaunchMode.externalApplication);
                      },
                      icon: const Icon(Icons.open_in_new),
                      label: const Text('Openen'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final s = _sanitized!;
    final theme = Theme.of(context);
    final html = HtmlWidget(
      s.html,
      onTapUrl: _onTapUrl,
      renderMode: RenderMode.column,
      // HTML-mails gaan uit van een witte achtergrond; platte tekst volgt het thema.
      textStyle: _isHtml
          ? TextStyle(color: Colors.black87, fontSize: 15 * widget.textScale)
          : theme.textTheme.bodyLarge?.copyWith(
              fontSize: (theme.textTheme.bodyLarge?.fontSize ?? 16) * widget.textScale),
      customStylesBuilder: (el) =>
          el.localName == 'a' && !_isHtml ? {'color': _hex(theme.colorScheme.primary)} : null,
      onErrorBuilder: (context, el, err) => const SizedBox.shrink(),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (s.suspiciousLinks.isNotEmpty)
          WarningCard([
            s.suspiciousLinks.length == 1
                ? s.suspiciousLinks.values.first
                : '${s.suspiciousLinks.length} links gaan ergens anders heen dan je zou '
                    'verwachten. Tik op een link om het echte adres te zien.',
            'Nieuwsbrieven doen dit soms ook; vul nergens zomaar gegevens in.',
          ]),
        if (s.blockedImages > 0 || s.removedTrackers > 0 || s.cleanedLinks > 0)
          _PrivacyBanner(
            result: s,
            imagesLoaded: _loadImages,
            onLoadImages: _enableImages,
            onTrustSender: widget.onTrustSender == null
                ? null
                : () {
                    widget.onTrustSender!();
                    _enableImages();
                  },
          ),
        if (_isHtml)
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: Container(
              color: Colors.white,
              padding: const EdgeInsets.all(12),
              child: SelectionArea(child: html),
            ),
          )
        else
          SelectionArea(child: html),
      ],
    );
  }

  void _enableImages() => setState(() {
        _loadImages = true;
        _sanitize();
      });

  static String _hex(Color c) =>
      '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';
}

/// Opvallende kaart met waarschuwingen (phishing).
class WarningCard extends StatelessWidget {
  final List<String> lines;
  const WarningCard(this.lines, {super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      color: scheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: scheme.onErrorContainer),
            const SizedBox(width: 12),
            Expanded(
              child: Text(lines.join('\n'),
                  style: TextStyle(color: scheme.onErrorContainer, fontSize: 13)),
            ),
          ],
        ),
      ),
    );
  }
}

class _PrivacyBanner extends StatelessWidget {
  final SanitizedHtml result;
  final bool imagesLoaded;
  final VoidCallback onLoadImages;
  final VoidCallback? onTrustSender;

  const _PrivacyBanner({
    required this.result,
    required this.imagesLoaded,
    required this.onLoadImages,
    this.onTrustSender,
  });

  @override
  Widget build(BuildContext context) {
    final parts = [
      if (result.removedTrackers > 0) '${result.removedTrackers} tracker(s) verwijderd',
      if (result.cleanedLinks > 0) '${result.cleanedLinks} link(s) opgeschoond',
      if (result.blockedImages > 0) '${result.blockedImages} externe afbeelding(en) geblokkeerd',
    ];
    final scheme = Theme.of(context).colorScheme;
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      color: scheme.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
        child: Row(
          children: [
            Icon(Icons.shield_outlined, color: scheme.onSecondaryContainer),
            const SizedBox(width: 12),
            Expanded(
              child: Text(parts.join(' · '),
                  style: TextStyle(color: scheme.onSecondaryContainer, fontSize: 13)),
            ),
            if (result.blockedImages > 0 && !imagesLoaded) ...[
              TextButton(onPressed: onLoadImages, child: const Text('Afbeeldingen laden')),
              if (onTrustSender != null)
                PopupMenuButton<void>(
                  tooltip: 'Meer opties',
                  icon: Icon(Icons.more_vert, color: scheme.onSecondaryContainer),
                  itemBuilder: (_) => [
                    PopupMenuItem(
                      onTap: onTrustSender,
                      child: const Text('Altijd laden van deze afzender'),
                    ),
                  ],
                ),
            ],
          ],
        ),
      ),
    );
  }
}
