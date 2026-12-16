import 'dart:io';

import 'package:enough_mail/enough_mail.dart' show MessageBuilder, MailAddress;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mail_client/widgets/mail_body.dart';

/// Echte mailtemplates (geanonimiseerd) die eerder leeg werden weergegeven.
void main() {
  nieuwsbriefTests();
  testWidgets('inlogmail met <td style="display:block"> toont de inhoud', (tester) async {
    final b = MessageBuilder()
      ..from = [MailAddress('A', 'a@a.nl')]
      ..subject = 'Inloggen';
    b.addTextHtml(File('test/fixtures/salsa_login.html').readAsStringSync());
    final msg = b.buildMimeMessage();

    await tester.binding.setSurfaceSize(const Size(400, 800));
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(child: MailBody(message: msg, onMailto: (_) {})))));
    await tester.pumpAndSettle();

    expect(find.textContaining('Klik op de knop', findRichText: true), findsOneWidget);
    expect(find.textContaining('Inloggen bij Salsa4Fun Salsa Dansschool', findRichText: true),
        findsWidgets);
    expect(find.textContaining('This email has been sent from', findRichText: true),
        findsOneWidget);
    // Tekstkolom moet het grootste deel van de breedte gebruiken (was ~30px).
    expect(tester.getSize(find.textContaining('Klik op de knop', findRichText: true)).width,
        greaterThan(250));
  });
}

void nieuwsbriefTests() {
  testWidgets('nieuwsbrief: tekst gebruikt de schermbreedte, koppen niet afgekapt',
      (tester) async {
    final b = MessageBuilder()
      ..from = [MailAddress('Nieuws', 'nieuws@nieuws.nl')]
      ..subject = 'Nieuwsbrief';
    b.addTextHtml(File('test/fixtures/nieuwsbrief.html').readAsStringSync());
    final msg = b.buildMimeMessage();

    await tester.binding.setSurfaceSize(const Size(400, 1600));
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(
                child: MailBody(message: msg, onMailto: (_) {}, autoLoadImages: false)))));
    await tester.pumpAndSettle();

    final intro = find.textContaining('Kabinet stelt strengere', findRichText: true);
    expect(intro, findsOneWidget);
    expect(tester.getSize(intro).width, greaterThan(300),
        reason: 'tekstkolom moet bijna de hele breedte gebruiken');

    final kop = find.textContaining('Europese vissers verliezen terrein', findRichText: true);
    expect(kop, findsOneWidget);
    expect(tester.getSize(kop).width, greaterThan(300),
        reason: 'kop naast de foto moet eronder komen, niet in een smalle kolom');
    expect(find.textContaining('Verborgen preheadertekst', findRichText: true), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
