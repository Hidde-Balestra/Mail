# Mail

Flutter mailclient waarmee je je eigen (custom) SMTP-server koppelt om mail te versturen, met optioneel IMAP om je inbox te lezen.

## Functies
- Meerdere accounts met eigen SMTP (SSL/TLS, STARTTLS of onversleuteld)
- Verbindingstest voordat je opslaat
- Optioneel IMAP: inbox, bericht lezen, beantwoorden, verwijderen
- Wachtwoorden in secure storage (Android Keystore / Windows Credential Manager)
- Lokale lijst van verzonden berichten (alleen zonder IMAP, in secure storage)
- Trackers verwijderen, externe afbeeldingen blokkeren, waarschuwen bij misleidende links en afzenders
- Echtheid van de afzender (SPF/DKIM/DMARC, volgens je mailserver)
- Metadata (o.a. locatie) uit JPEG-, PNG- en WebP-foto's halen vóór verzending
- PGP-versleuteling (PGP/MIME) met sleutelbeheer
- Afmelden voor nieuwsbrieven met één tik

De PGP-tests hebben de systeembibliotheek nodig en worden overgeslagen tot je een keer
`flutter build windows --debug` hebt gedraaid.

## Release
Push een tag `vX.Y.Z`; de workflow bouwt een APK en zet die in een GitHub Release.
