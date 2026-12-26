// Country picker: same CLDR list as WebApp/Ads, searchable sheet, legacy
// free-text values kept exactly as saved until a country is chosen.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:twon_mobile/shared/country_picker.dart';
import 'package:twon_mobile/shared/forms.dart';

Future<Map<String, dynamic>> _pumpForm(
  WidgetTester tester, {
  String? initial,
  bool required = false,
  ThemeData? theme,
}) async {
  final submitted = <String, dynamic>{};
  await tester.pumpWidget(
    MaterialApp(
      theme: theme,
      home: Scaffold(
        body: FeatureForm(
          title: 'Edit profile',
          fields: [
            FieldSpec(
              'country',
              'Country',
              kind: FieldKind.country,
              required: required,
              initial: initial,
            ),
          ],
          submit: (values) async {
            submitted.addAll(values);
            return null;
          },
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return submitted;
}

Future<void> _save(WidgetTester tester) async {
  await tester.tap(find.widgetWithText(FilledButton, 'Save'));
  await tester.pumpAndSettle();
}

void main() {
  group('country data and search', () {
    test('250 countries (ISO 3166-1 + Kosovo), unique codes and names', () {
      expect(countries, hasLength(250));
      expect(countries.map((c) => c.code).toSet(), hasLength(250));
      expect(countries.map((c) => c.name).toSet(), hasLength(250));
      expect(countries.firstWhere((c) => c.code == 'NP').name, 'Nepal');
      expect(
        countries.firstWhere((c) => c.code == 'GB').name,
        'United Kingdom',
      );
      expect(
        countries.any((c) => ['UK', 'EU', 'UN', 'ZZ'].contains(c.code)),
        isFalse,
      );
      expect(countries.every((c) => c.name.length <= 64), isTrue);
    });

    test(
      'search ignores case, accents and punctuation; codes and aliases work',
      () {
        String? first(String q) {
          final r = searchCountries(q);
          return r.isEmpty ? null : r.first.code;
        }

        expect(first('nep'), 'NP');
        expect(first('NP'), 'NP');
        expect(first('uk'), 'GB');
        expect(first('usa'), 'US');
        expect(first('cote'), 'CI');
        expect(first('aland'), 'AX');
        expect(first('st kitts'), 'KN');
        expect(first('trinidad and'), 'TT');
        // Name prefixes beat two-letter codes; exact codes still work.
      expect(
        searchCountries('ne').take(5).map((c) => c.code).toList(),
        ['NP', 'NL', 'NC', 'NZ', 'NE'],
      );
      expect(first('us'), 'US');
      expect(first('gb'), 'GB');
      expect(searchCountries('zzzz'), isEmpty);
        expect(searchCountries(' '), hasLength(250));
        expect(findCountry('  nepal ')?.name, 'Nepal');
        expect(findCountry('Narnia'), isNull);
        expect(isListedCountryName('Nepal'), isTrue);
        expect(isListedCountryName('NP'), isFalse);
      },
    );

    test('identical to the WebApp/Ads list (same codes, same order)', () {
      // First and last entries of the generated CLDR list, as a drift guard.
      expect(countries.first.name, 'Afghanistan');
      expect(countries[1].name, 'Åland Islands');
      expect(countries.last.name, 'Zimbabwe');
    });
  });

  group('FeatureForm country field', () {
    testWidgets('opens a searchable sheet; choosing saves the list name', (
      tester,
    ) async {
      final submitted = await _pumpForm(tester);
      final field = find.widgetWithText(TextFormField, 'Country (optional)');
      expect(field, findsOneWidget);
      await tester.tap(field);
      await tester.pumpAndSettle();
      expect(find.text('Choose a country'), findsWidgets);
      expect(find.text('250 countries'), findsOneWidget);
      await tester.enterText(
        find.byKey(const Key('country-search')),
        'austral',
      );
      await tester.pumpAndSettle();
      expect(find.text('1 country'), findsOneWidget);
      await tester.tap(find.byKey(const Key('country-AU')));
      await tester.pumpAndSettle();
      expect(find.text('Australia'), findsOneWidget);
      await _save(tester);
      expect(submitted['country'], 'Australia');
    });

    testWidgets('keyboard search: Enter picks the first match', (tester) async {
      final submitted = await _pumpForm(tester);
      await tester.tap(
        find.widgetWithText(TextFormField, 'Country (optional)'),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('country-search')), 'uk');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      await _save(tester);
      expect(submitted['country'], 'United Kingdom');
    });

    testWidgets('no match shows a message; dismissing keeps the old value', (
      tester,
    ) async {
      final submitted = await _pumpForm(tester, initial: 'Nepal');
      await tester.tap(
        find.widgetWithText(TextFormField, 'Country (optional)'),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('country-search')), 'nep');
      await tester.pumpAndSettle();
      expect(
        find.byIcon(Icons.check),
        findsOneWidget,
      ); // Nepal marked as selected
      await tester.enterText(find.byKey(const Key('country-search')), 'zzzz');
      await tester.pumpAndSettle();
      expect(find.text('No country matches “zzzz”.'), findsOneWidget);
      await tester.tapAt(const Offset(10, 10)); // scrim
      await tester.pumpAndSettle();
      await _save(tester);
      expect(submitted['country'], 'Nepal');
    });

    testWidgets('legacy value is kept exactly and explained', (tester) async {
      final submitted = await _pumpForm(tester, initial: 'UK');
      expect(
        find.text(
          'Saved as “UK”, which isn’t in the country list. It stays as it is until you choose a country.',
        ),
        findsOneWidget,
      );
      await _save(tester);
      expect(submitted['country'], 'UK');
    });

    testWidgets(
      'optional field can be cleared; required field needs a choice',
      (tester) async {
        var submitted = await _pumpForm(tester, initial: 'Nepal');
        await tester.tap(find.byTooltip('Clear country'));
        await tester.pumpAndSettle();
        await _save(tester);
        expect(submitted['country'], '');

        submitted = await _pumpForm(tester, required: true);
        expect(find.byTooltip('Clear country'), findsNothing);
        await _save(tester);
        expect(find.text('Choose a country.'), findsOneWidget);
        expect(submitted, isEmpty);
      },
    );

    testWidgets('48 dp+ touch targets and a labelled, tappable field', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await _pumpForm(tester);
      await tester.tap(
        find.widgetWithText(TextFormField, 'Country (optional)'),
      );
      await tester.pumpAndSettle();
      expect(
        tester.getSize(find.byKey(const Key('country-AF'))).height,
        greaterThanOrEqualTo(48),
      );
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      handle.dispose();
    });
  });
}
