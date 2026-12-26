String menuItemInitials(String name) {
  final trimmed = name.trim();
  if (trimmed.isEmpty) return '';
  var cleaned = trimmed.replaceAll(RegExp(r'\([^)]*\)'), '');
  cleaned = cleaned.replaceAll(RegExp(r'[^a-zA-Z\s]'), '').trim();
  final words =
      cleaned.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
  if (words.isEmpty) return '';
  if (words.length == 1) {
    return words[0].substring(0, 1).toUpperCase();
  }
  return words.take(2).map((w) => w[0].toUpperCase()).join('');
}
