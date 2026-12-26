import 'menu_initials.dart';

String _normalizeMenuSearch(String value) {
  return value.toLowerCase().trim().replaceAll(RegExp(r'\s+'), ' ');
}

List<String> menuSearchTokens(String query) {
  final normalized = _normalizeMenuSearch(query);
  if (normalized.isEmpty) return const [];
  return normalized.split(' ').where((t) => t.isNotEmpty).toList();
}

String _menuName(Map<String, dynamic> item) {
  return (item['name'] ?? '').toString();
}

List<String> _menuCategories(Map<String, dynamic> item) {
  final raw = item['categories'];
  final out = <String>[];
  if (raw is List) {
    for (final e in raw) {
      final v = e.toString().trim();
      if (v.isNotEmpty) out.add(v);
    }
  }
  final single = (item['category'] ?? '').toString().trim();
  if (single.isNotEmpty && !out.any((c) => c.toLowerCase() == single.toLowerCase())) {
    out.add(single);
  }
  return out;
}

String _menuPriceText(Map<String, dynamic> item) {
  final raw = item['price'];
  if (raw == null) return '';
  if (raw is num) {
    final i = raw.toInt();
    if (raw == i) return i.toString();
    return raw.toString();
  }
  return raw.toString();
}

int menuSearchScore(Map<String, dynamic> item, String query) {
  final normalizedQuery = _normalizeMenuSearch(query);
  final tokens = menuSearchTokens(normalizedQuery);
  if (tokens.isEmpty) return 0;

  final name = _normalizeMenuSearch(_menuName(item));
  final categories = _menuCategories(item).map(_normalizeMenuSearch).toList();
  final description = _normalizeMenuSearch((item['description'] ?? '').toString());
  final price = _normalizeMenuSearch(_menuPriceText(item));
  final initials = menuItemInitials(_menuName(item)).toLowerCase();

  var score = 0;
  for (final token in tokens) {
    var tokenScore = 0;

    if (name.isNotEmpty) {
      if (name == token) {
        tokenScore = 120;
      } else if (name.startsWith(token)) {
        tokenScore = 100;
      } else if (name.split(' ').any((w) => w.startsWith(token))) {
        tokenScore = 85;
      } else if (name.contains(token)) {
        tokenScore = 70;
      }
    }

    if (tokenScore < 90 && initials.isNotEmpty) {
      if (initials == token) {
        tokenScore = tokenScore < 90 ? 90 : tokenScore;
      } else if (initials.startsWith(token)) {
        tokenScore = tokenScore < 75 ? 75 : tokenScore;
      }
    }

    if (tokenScore < 70) {
      for (final cat in categories) {
        if (cat == token) {
          if (tokenScore < 55) tokenScore = 55;
        } else if (cat.startsWith(token)) {
          if (tokenScore < 45) tokenScore = 45;
        } else if (cat.contains(token)) {
          if (tokenScore < 35) tokenScore = 35;
        }
      }
    }

    if (tokenScore < 35 && description.contains(token) && token.isNotEmpty) {
      tokenScore = 20;
    }
    if (tokenScore < 20 && price.isNotEmpty && price.contains(token)) {
      tokenScore = 15;
    }

    if (tokenScore == 0) return 0;
    score += tokenScore;
  }

  if (name == normalizedQuery) {
    score += 60;
  } else if (name.startsWith(normalizedQuery)) {
    score += 30;
  } else if (name.contains(normalizedQuery)) {
    score += 15;
  }

  return score;
}

bool menuItemMatchesQuery(Map<String, dynamic> item, String query) {
  return menuSearchScore(item, query) > 0;
}

List<Map<String, dynamic>> filterAndRankMenuItems(
  List<Map<String, dynamic>> items,
  String query,
) {
  final tokens = menuSearchTokens(query);
  if (tokens.isEmpty) return List<Map<String, dynamic>>.from(items);
  final ranked = <MapEntry<Map<String, dynamic>, int>>[];
  for (final item in items) {
    final score = menuSearchScore(item, query);
    if (score > 0) ranked.add(MapEntry(item, score));
  }
  ranked.sort((a, b) {
    final byScore = b.value.compareTo(a.value);
    if (byScore != 0) return byScore;
    final an = _menuName(a.key).toLowerCase();
    final bn = _menuName(b.key).toLowerCase();
    return an.compareTo(bn);
  });
  return ranked.map((e) => e.key).toList();
}

List<Map<String, dynamic>> menuSearchSuggestions(
  List<Map<String, dynamic>> items,
  String query, {
  int limit = 6,
}) {
  if (menuSearchTokens(query).isEmpty) return const [];
  final ranked = filterAndRankMenuItems(items, query);
  if (ranked.length <= limit) return ranked;
  return ranked.take(limit).toList();
}
