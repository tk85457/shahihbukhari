import 'package:flutter/material.dart';

/// Renders long text as several small paragraphs instead of ONE huge one.
///
/// Why: laying out a single very long Arabic/Urdu paragraph makes Skia's
/// HarfBuzz shaper allocate big glyph/cluster buffers in one go. On low-RAM
/// 32-bit (armeabi-v7a) phones that allocation fails and the process dies with
/// `std::bad_alloc` -> SIGABRT in `ParagraphImpl::layout`. Small chunks keep
/// each allocation (and each layout pass) bounded.
class ChunkedText extends StatelessWidget {
  final String text;
  final TextStyle? style;
  final TextAlign? textAlign;
  final TextDirection? textDirection;
  final int maxChunkChars;

  const ChunkedText(
    this.text, {
    super.key,
    this.style,
    this.textAlign,
    this.textDirection,
    this.maxChunkChars = 400,
  });

  static List<String> split(String text, int maxChars) {
    final out = <String>[];
    for (final para in text.split('\n')) {
      if (para.isEmpty) {
        out.add(' '); // keep the blank line
        continue;
      }
      var rest = para;
      while (rest.length > maxChars) {
        var cut = rest.lastIndexOf(' ', maxChars);
        if (cut < maxChars ~/ 2) {
          cut = maxChars;
          // never split a surrogate pair
          final unit = rest.codeUnitAt(cut - 1);
          if (unit >= 0xD800 && unit <= 0xDBFF) cut--;
        }
        out.add(rest.substring(0, cut));
        rest = rest.substring(cut).trimLeft();
      }
      if (rest.isNotEmpty) out.add(rest);
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final chunks = split(text, maxChunkChars);
    if (chunks.length <= 1) {
      return Text(
        text,
        style: style,
        textAlign: textAlign,
        textDirection: textDirection,
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final c in chunks)
          Text(
            c,
            style: style,
            textAlign: textAlign,
            textDirection: textDirection,
          ),
      ],
    );
  }
}
