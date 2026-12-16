import 'package:enough_mail/enough_mail.dart' show MessageBuilder, MailAddress, MimeMessage;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_widget_from_html_core/flutter_widget_from_html_core.dart';
import 'package:mail_client/widgets/mail_body.dart';

void main() {
  testWidgets('MailBody rendert HTML-mail en toont privacy-melding', (tester) async {
    final builder = MessageBuilder.prepareMultipartAlternativeMessage(
      plainText: 'Hallo',
      htmlText: '<h1>Nieuwsbrief</h1><p>Lees <a href="https://a.nl/?utm_source=x">meer</a></p>'
          '<img src="https://t.nl/open.php" width="1" height="1">'
          '<img src="https://cdn.nl/foto.jpg" alt="Foto">'
          '<table><tr><td>Cel</td></tr></table>',
    )
      ..from = [MailAddress('A', 'a@a.nl')]
      ..to = [MailAddress('B', 'b@b.nl')]
      ..subject = 'Test';
    final msg = builder.buildMimeMessage();

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: SingleChildScrollView(child: MailBody(message: msg, onMailto: (_) {}))),
    ));
    await tester.pumpAndSettle();

    expect(find.textContaining('Nieuwsbrief', findRichText: true), findsOneWidget);
    expect(find.textContaining('tracker(s) verwijderd'), findsOneWidget);
    expect(find.text('Afbeeldingen laden'), findsOneWidget);

    await tester.tap(find.text('Afbeeldingen laden'));
    await tester.pump();
    expect(find.text('Afbeeldingen laden'), findsNothing);
  });

  MimeMessage withImage() => (MessageBuilder.prepareMultipartAlternativeMessage(
        plainText: 'Hallo',
        htmlText: '<p>Aanbieding</p><img src="https://cdn.nl/foto.jpg" alt="Foto">',
      )
        ..from = [MailAddress('Winkel', 'info@winkel.nl')]
        ..subject = 'Actie')
      .buildMimeMessage();

  Future<void> pumpBody(WidgetTester tester, Widget body) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: body))));
    await tester.pumpAndSettle();
  }

  testWidgets('vertrouwde afzender / instelling "altijd": afbeeldingen meteen geladen',
      (tester) async {
    await pumpBody(tester,
        MailBody(message: withImage(), onMailto: (_) {}, autoLoadImages: true));
    expect(find.text('Afbeeldingen laden'), findsNothing);
  });

  testWidgets('"Altijd laden van deze afzender" roept de callback aan', (tester) async {
    var trusted = 0;
    await pumpBody(tester,
        MailBody(message: withImage(), onMailto: (_) {}, onTrustSender: () => trusted++));
    await tester.tap(find.byTooltip('Meer opties'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Altijd laden van deze afzender'));
    await tester.pumpAndSettle();
    expect(trusted, 1);
    expect(find.text('Afbeeldingen laden'), findsNothing);
  });

  testWidgets('lettergrootte schaalt de tekst', (tester) async {
    await pumpBody(tester, MailBody(message: withImage(), onMailto: (_) {}, textScale: 1.5));
    final w = tester.widget<HtmlWidget>(find.byType(HtmlWidget));
    expect(w.textStyle!.fontSize, 15 * 1.5);
  });
}
