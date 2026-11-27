/// Short, single-line preview of a long hadith for list/search rows.
///
/// `maxLines` only limits what is drawn; the text engine may still shape the
/// whole string, which can run out of memory on low-RAM 32-bit phones.
/// With a [query], the window is taken around the first match.
String previewText(String text, {String query = '', int max = 200}) {
  final flat = text.replaceAll('\n', ' ');
  if (flat.length <= max) return flat;

  var start = 0;
  if (query.isNotEmpty) {
    final match = flat.toLowerCase().indexOf(query.toLowerCase());
    if (match > 40) start = match - 40;
  }
  var end = start + max;
  if (end > flat.length) end = flat.length;

  // Never cut a surrogate pair in half.
  bool isLowSurrogate(int i) =>
      i < flat.length && (flat.codeUnitAt(i) & 0xFC00) == 0xDC00;
  if (isLowSurrogate(start)) start--;
  if (isLowSurrogate(end)) end--;

  final prefix = start > 0 ? '…' : '';
  final suffix = end < flat.length ? '…' : '';
  return '$prefix${flat.substring(start, end)}$suffix';
}
