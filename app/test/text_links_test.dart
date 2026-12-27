/// Addresses in plain text: a channel's description, a video's, a post's.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:rill/domain/text_links.dart';

void main() {
  List<(String, String)> found(String text) =>
      [for (final link in textLinks(text)) (text.substring(link.start, link.end), link.target)];

  test('an email opens the mail program', () {
    expect(found('Contact us at hola@example.test\nor a.b+c@mail.example.test.'), [
      ('hola@example.test', 'mailto:hola@example.test'),
      ('a.b+c@mail.example.test', 'mailto:a.b+c@mail.example.test'),
    ]);
  });

  test('an address with or without its scheme', () {
    expect(found('https://example.test/a?b=c#d www.example.test/x example.com linktr.ee/synthetic Example.com'), [
      ('https://example.test/a?b=c#d', 'https://example.test/a?b=c#d'),
      ('www.example.test/x', 'https://www.example.test/x'),
      ('example.com', 'https://example.com'),
      ('linktr.ee/synthetic', 'https://linktr.ee/synthetic'),
      ('Example.com', 'https://Example.com'),
    ]);
  });

  test('the punctuation around an address is not part of it', () {
    expect(found('See https://example.test/a. (https://example.test/b), "example.com"!').map((l) => l.$1),
        ['https://example.test/a', 'https://example.test/b', 'example.com']);
    expect(found('https://example.test/wiki/Name_(film)').single.$1, 'https://example.test/wiki/Name_(film)');
    expect(found('見る https://example.test/a。次').single.$1, 'https://example.test/a');
  });

  test('ordinary text is not an address', () {
    for (final text in [
      'Andrew Example, Ph.D., is a professor',
      'e.g. this, i.e. that',
      'I give it 7.5/10',
      'done.It works, and.so does this',
      'version 1.2.3 of node.js',
      'a @handle and a #tag',
      'https://',
      '...',
    ]) {
      expect(found(text), isEmpty, reason: text);
    }
  });
}
