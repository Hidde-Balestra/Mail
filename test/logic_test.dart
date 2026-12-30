import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mail_client/models/app_settings.dart';
import 'package:mail_client/services/mail_service.dart';
import 'package:mail_client/services/new_mail.dart';
import 'package:mail_client/services/pending_actions.dart';
import 'package:mail_client/services/settings_controller.dart';
import 'package:mail_client/services/threads.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/fakes.dart';

void main() {
  group('AppSettings', () {
    test('JSON heen en terug', () {
      const s = AppSettings(
        themeMode: ThemeMode.dark,
        accentColor: 0xFF2E7D32,
        mailTextScale: 1.3,
        remoteImages: RemoteImagePolicy.always,
        trustedSenders: {'a@b.nl'},
        confirmDelete: true,
        swipeLeft: SwipeAction.archive,
        fetchCount: 100,
        groupThreads: true,
        notifications: true,
        notificationInterval: 60,
        mutedAccounts: {'acc1'},
        mutedSenders: {'a@b.nl', '@winkel.nl'},
      );
      final back = AppSettings.fromJson(
          jsonDecode(jsonEncode(s.toJson())) as Map<String, dynamic>);
      expect(back.toJson(), s.toJson());
    });

    test('onbekende of foute waarden vallen terug op de standaard', () {
      final s = AppSettings.fromJson({
        'themeMode': 'paars',
        'mailTextScale': 9,
        'fetchCount': 'veel',
        'trustedSenders': [1, 'x@y.nl'],
      });
      expect(s.themeMode, ThemeMode.system);
      expect(s.mailTextScale, 1.6);
      expect(s.fetchCount, 50);
      expect(s.trustedSenders, {'x@y.nl'});
    });

    test('afbeeldingen laden: altijd, of alleen voor vertrouwde afzenders', () {
      const ask = AppSettings(trustedSenders: {'nieuws@winkel.nl'});
      expect(ask.shouldLoadImagesFrom('Nieuws@Winkel.nl'), isTrue);
      expect(ask.shouldLoadImagesFrom('ander@x.nl'), isFalse);
      expect(ask.shouldLoadImagesFrom(null), isFalse);
      expect(const AppSettings(remoteImages: RemoteImagePolicy.always)
          .shouldLoadImagesFrom('ander@x.nl'), isTrue);
    });
  });

  group('afzenders dempen', () {
    test('invoer wordt een adres of @domein', () {
      expect(AppSettings.parseMutedSender(' Info@Winkel.nl '), 'info@winkel.nl');
      expect(AppSettings.parseMutedSender('winkel.nl'), '@winkel.nl');
      expect(AppSettings.parseMutedSender('@winkel.nl'), '@winkel.nl');
      for (final bad in ['', 'winkel', 'a@', 'a@b', 'a b@c.nl', 'a@b@c.nl']) {
        expect(AppSettings.parseMutedSender(bad), isNull, reason: bad);
      }
    });

    test('adres exact, domein inclusief subdomeinen', () {
      const s = AppSettings(mutedSenders: {'jan@x.nl', '@winkel.nl'});
      expect(s.isSenderMuted('Jan@X.nl'), isTrue);
      expect(s.isSenderMuted('piet@x.nl'), isFalse);
      expect(s.isSenderMuted('info@winkel.nl'), isTrue);
      expect(s.isSenderMuted('info@nieuws.Winkel.nl'), isTrue);
      expect(s.isSenderMuted('info@mijnwinkel.nl'), isFalse);
      expect(s.isSenderMuted(null), isFalse);
    });
  });

  group('SettingsController', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('bewaart wijzigingen en laadt ze opnieuw', () async {
      final c = SettingsController();
      var notified = 0;
      c.addListener(() => notified++);
      await c.update((s) => s.copyWith(themeMode: ThemeMode.light, fetchCount: 25));
      await c.trustSender('A@B.nl');
      expect(notified, 2);

      final again = SettingsController();
      await again.load();
      expect(again.value.themeMode, ThemeMode.light);
      expect(again.value.fetchCount, 25);
      expect(again.value.trustedSenders, {'a@b.nl'});

      await again.untrustSender('a@b.nl');
      expect((await SettingsController.read()).trustedSenders, isEmpty);
    });

    test('kapotte opslag geeft standaardinstellingen', () async {
      SharedPreferences.setMockInitialValues({'app_settings': '{kapot'});
      expect((await SettingsController.read()).toJson(), const AppSettings().toJson());
    });
  });

  group('gesprekken', () {
    test('normalizeSubject haalt voorvoegsels weg', () {
      expect(normalizeSubject('Re: Fwd: AW: Vergadering  morgen'), 'vergadering morgen');
      expect(normalizeSubject('Antw: Doorst: Offerte'), 'offerte');
      expect(normalizeSubject('RE[2]: Planning'), 'planning');
      expect(normalizeSubject('Reactie op voorstel'), 'reactie op voorstel');
      expect(normalizeSubject(null), '');
    });

    test('groepeert op onderwerp per account, nieuwste gesprek bovenaan', () {
      final a = account('a'), b = account('b');
      final items = [
        MailItem(a, MailFolder.inbox, message(uid: 5, subject: 'Re: Etentje')),
        MailItem(a, MailFolder.inbox, message(uid: 4, subject: 'Factuur')),
        MailItem(a, MailFolder.inbox, message(uid: 3, subject: 'Etentje', seen: true)),
        MailItem(b, MailFolder.inbox, message(uid: 2, subject: 'Etentje')),
        MailItem(a, MailFolder.inbox, message(uid: 1, subject: '')),
        MailItem(a, MailFolder.inbox, message(uid: 0, subject: '')),
      ];
      final threads = groupThreads(items);
      expect(threads.map((t) => t.items.map((i) => i.uid).toList()).toList(), [
        [5, 3],
        [4],
        [2], // ander account: apart gesprek
        [1], // geen onderwerp: niet samenvoegen
        [0],
      ]);
      expect(threads.first.unread, 1);
      expect(threads.first.latest.uid, 5);
    });

    test('uitgeschakeld: elk bericht apart', () {
      final a = account('a');
      final items = [
        MailItem(a, MailFolder.inbox, message(uid: 2, subject: 'Re: X')),
        MailItem(a, MailFolder.inbox, message(uid: 1, subject: 'X')),
      ];
      expect(groupThreads(items, enabled: false).length, 2);
    });

    test('sortByDate: nieuwste eerst over accounts heen', () {
      final a = account('a'), b = account('b');
      final sorted = sortByDate([
        MailItem(a, MailFolder.inbox, message(uid: 1, date: DateTime(2026, 1, 1))),
        MailItem(b, MailFolder.inbox, message(uid: 2, date: DateTime(2026, 3, 1))),
        MailItem(a, MailFolder.inbox, message(uid: 3, date: DateTime(2026, 2, 1))),
      ]);
      expect(sorted.map((i) => i.uid), [2, 3, 1]);
    });
  });

  group('PendingActions', () {
    test('voert uit na de vertraging', () async {
      final p = PendingActions(delay: const Duration(milliseconds: 20));
      var ran = false;
      p.schedule('x', () async => ran = true);
      expect(p.isPending('x'), isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(ran, isTrue);
      expect(p.isPending('x'), isFalse);
    });

    test('annuleren voorkomt uitvoeren', () async {
      final p = PendingActions(delay: const Duration(milliseconds: 20));
      var ran = false;
      p.schedule('x', () async => ran = true);
      expect(p.cancel('x'), isTrue);
      expect(p.cancel('x'), isFalse);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(ran, isFalse);
    });

    test('flush voert alles direct uit', () async {
      final p = PendingActions(delay: const Duration(hours: 1));
      final done = <String>[];
      p.schedule('a', () async => done.add('a'));
      p.schedule('b', () async => done.add('b'));
      await p.flush();
      expect(done, unorderedEquals(['a', 'b']));
      expect(p.length, 0);
    });

    test('fouten gaan naar onError', () async {
      Object? error;
      final p = PendingActions(
          delay: const Duration(milliseconds: 1), onError: (k, e) => error = e);
      p.schedule('x', () async => throw StateError('kapot'));
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(error, isA<StateError>());
    });
  });

  group('nieuwe mail', () {
    test('eerste controle meldt niets, legt alleen het beginpunt vast', () {
      final r = computeNewMail(
          previous: null, uidValidity: 7, highestUid: 10, unseen: [message(uid: 9)]);
      expect(r.fresh, isEmpty);
      expect(r.state, const InboxState(7, 10));
    });

    test('meldt alleen ongelezen berichten na de vorige controle', () {
      final r = computeNewMail(
        previous: const InboxState(7, 10),
        uidValidity: 7,
        highestUid: 13,
        unseen: [message(uid: 10), message(uid: 12), message(uid: 13)],
      );
      expect(r.fresh.map((m) => m.uid), [13, 12]);
      expect(r.state, const InboxState(7, 13));
    });

    test('nieuwe UIDVALIDITY: opnieuw beginnen zonder meldingen', () {
      final r = computeNewMail(
          previous: const InboxState(7, 10),
          uidValidity: 8,
          highestUid: 3,
          unseen: [message(uid: 3)]);
      expect(r.fresh, isEmpty);
      expect(r.state, const InboxState(8, 3));
    });

    test('lastUid gaat nooit achteruit (bijv. na verwijderen)', () {
      final r = computeNewMail(
          previous: const InboxState(7, 20), uidValidity: 7, highestUid: 15, unseen: []);
      expect(r.state.lastUid, 20);
    });

    test('InboxState JSON', () {
      expect(InboxState.fromJson(const InboxState(1, 2).toJson()), const InboxState(1, 2));
      expect(InboxState.fromJson('rommel'), isNull);
    });

    test('meldingstekst voor één en meerdere berichten', () {
      expect(notificationText('ik@test.nl', [message(uid: 1, subject: 'Hoi', fromName: 'Anna')]),
          ('Anna', 'Hoi'));
      final (title, body) = notificationText('ik@test.nl', [
        message(uid: 2, fromName: 'Anna'),
        message(uid: 1, fromName: 'Bob'),
      ]);
      expect(title, '2 nieuwe berichten');
      expect(body, 'ik@test.nl · Anna, Bob');
    });
  });
}
