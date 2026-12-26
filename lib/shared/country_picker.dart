import 'package:flutter/material.dart';
import 'countries_data.dart';

export 'countries_data.dart' show Country, countries;

/// Country lookup and search over the generated CLDR list (same list and
/// names as the WebApp and Ads Manager pickers).
///
/// Profiles and clans store a country as plain text, compared by the Backend
/// after trim + lower-case. The picker saves the CLDR English name, such as
/// "Nepal". Older values such as "NP" or "UK" stay exactly as saved until the
/// person picks a country.

const _accents = {
  'à': 'a',
  'á': 'a',
  'â': 'a',
  'ã': 'a',
  'ä': 'a',
  'å': 'a',
  'ç': 'c',
  'è': 'e',
  'é': 'e',
  'ê': 'e',
  'ë': 'e',
  'ì': 'i',
  'í': 'i',
  'î': 'i',
  'ï': 'i',
  'ñ': 'n',
  'ò': 'o',
  'ó': 'o',
  'ô': 'o',
  'õ': 'o',
  'ö': 'o',
  'ø': 'o',
  'ù': 'u',
  'ú': 'u',
  'û': 'u',
  'ü': 'u',
  'ý': 'y',
  'ÿ': 'y',
};

/// Lower-case, strip accents and punctuation so "cote d'ivoire" finds
/// "Côte d’Ivoire" and "st kitts" finds "St. Kitts & Nevis".
String foldCountry(String text) {
  final lower = text.toLowerCase();
  final buffer = StringBuffer();
  for (final ch in lower.split('')) {
    buffer.write(_accents[ch] ?? ch);
  }
  return buffer
      .toString()
      .replaceAll('&', ' and ')
      .replaceAll(RegExp(r"[’'.,()\-]"), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim()
      .replaceAll(RegExp(r'\bst\b'), 'saint');
}

/// Common other names people type. Search and exact lookup only.
const _aliases = {
  'uk': 'GB',
  'britain': 'GB',
  'great britain': 'GB',
  'england': 'GB',
  'scotland': 'GB',
  'wales': 'GB',
  'usa': 'US',
  'america': 'US',
  'united states of america': 'US',
  'uae': 'AE',
  'turkey': 'TR',
  'ivory coast': 'CI',
  'czech republic': 'CZ',
  'burma': 'MM',
  'holland': 'NL',
  'swaziland': 'SZ',
  'macedonia': 'MK',
  'east timor': 'TL',
  'vatican': 'VA',
  'russian federation': 'RU',
  'democratic republic of the congo': 'CD',
  'drc': 'CD',
  'republic of the congo': 'CG',
  'korea': 'KR',
  'cabo verde': 'CV',
  'hong kong': 'HK',
  'macau': 'MO',
  'palestine': 'PS',
};

final _folded = [
  for (final c in countries)
    (country: c, name: foldCountry(c.name), code: c.code.toLowerCase()),
];

Iterable<String> _aliasesOf(Country c) =>
    _aliases.entries.where((e) => e.value == c.code).map((e) => e.key);

/// True when [value] is exactly one of the list's names (what the picker saves).
bool isListedCountryName(String value) => countries.any((c) => c.name == value);

/// Exact name (any case or accents), two-letter code or common alias.
Country? findCountry(String text) {
  final q = foldCountry(text);
  if (q.isEmpty) return null;
  for (final e in _folded) {
    if (e.name == q || e.code == q) return e.country;
  }
  final code = _aliases[q];
  return code == null ? null : countries.firstWhere((c) => c.code == code);
}

/// Best first: exact name or alias; name starts with the query; exact
/// two-letter code ("ne" lists Nepal before Niger, "np" still finds Nepal);
/// a word starts with it; name contains it.
List<Country> searchCountries(String query) {
  final q = foldCountry(query);
  if (q.isEmpty) return List.of(countries);
  final scored = <(int, int, Country)>[];
  for (var i = 0; i < _folded.length; i++) {
    final e = _folded[i];
    final aliases = _aliasesOf(e.country);
    final score = e.name == q || aliases.contains(q)
        ? 0
        : e.name.startsWith(q)
        ? 1
        : e.code == q
        ? 2
        : e.name.split(' ').any((w) => w.startsWith(q)) ||
              aliases.any((a) => a.startsWith(q))
        ? 3
        : e.name.contains(q)
        ? 4
        : -1;
    if (score >= 0) scored.add((score, i, e.country));
  }
  scored.sort((a, b) => a.$1 != b.$1 ? a.$1 - b.$1 : a.$2 - b.$2);
  return [for (final s in scored) s.$3];
}

/// Opens the searchable country sheet. Returns the chosen country, or null
/// when dismissed.
Future<Country?> showCountryPicker(BuildContext context, {String? selected}) =>
    showModalBottomSheet<Country>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => CountryPickerSheet(selected: selected),
    );

class CountryPickerSheet extends StatefulWidget {
  const CountryPickerSheet({super.key, this.selected});
  final String? selected;
  @override
  State<CountryPickerSheet> createState() => _CountryPickerSheetState();
}

class _CountryPickerSheetState extends State<CountryPickerSheet> {
  String query = '';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final results = searchCountries(query);
    final n = results.length;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.85,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
              child: Semantics(
                header: true,
                child: Text(
                  'Choose a country',
                  style: theme.textTheme.titleLarge,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: TextField(
                key: const Key('country-search'),
                autofocus: true,
                autocorrect: false,
                textInputAction: TextInputAction.search,
                decoration: const InputDecoration(
                  labelText: 'Search countries',
                  prefixIcon: Icon(Icons.search),
                ),
                onChanged: (v) => setState(() => query = v),
                onSubmitted: (text) {
                  final matches = searchCountries(text);
                  if (matches.isNotEmpty) {
                    Navigator.of(context).pop(matches.first);
                  }
                },
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
              child: Semantics(
                liveRegion: true,
                child: Text(
                  n == 0
                      ? 'No country matches “${query.trim()}”.'
                      : '$n ${n == 1 ? 'country' : 'countries'}',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
            Expanded(
              child: ListView.builder(
                key: const Key('country-list'),
                itemCount: n,
                itemBuilder: (context, i) {
                  final c = results[i];
                  final chosen = c.name == widget.selected;
                  return ListTile(
                    key: Key('country-${c.code}'),
                    minTileHeight: 52,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 20),
                    title: Text(c.name),
                    selected: chosen,
                    trailing: chosen
                        ? Icon(
                            Icons.check,
                            color: theme.colorScheme.primary,
                            semanticLabel: 'Selected',
                          )
                        : null,
                    onTap: () => Navigator.of(context).pop(c),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
