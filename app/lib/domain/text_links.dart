/// A link found in plain text: where it sits, and the address it opens.
class TextLink {
  const TextLink({required this.start, required this.end, required this.target});

  final int start;
  final int end;

  /// Always with a scheme (`https://`, `mailto:`), whatever the text says: the opener
  /// refuses anything else.
  final String target;
}

// Two-part so that a sentence with no space after its full stop ("done.It works") is not one:
// a bare name needs a common ending, `www.`, or something after a slash.
const _commonEndings = 'com|net|org|edu|gov|io|tv|gg|co|fm|app|dev|info|biz|ai|xyz|uk|de|fr|es|eu|ca|jp|br|au|ch|nl|pl';

// What an address cannot contain: spaces, quotes and full-width punctuation.
const _rest = r'[^\s<>"“”、。，）」』】]';

final RegExp _pattern = RegExp(
  // An email address.
  r'(?<![\w.%+-])(?<mail>[A-Za-z0-9][\w.%+-]*@(?:[A-Za-z0-9-]+\.)+[A-Za-z]{2,})'
  // A whole address.
  '|(?<url>https?://$_rest+)'
  // A bare one: www.example.test, example.com, example.test/page.
  r'|(?<![\w@./-])(?<bare>(?:'
  r'www\.(?:[A-Za-z0-9-]+\.)+[A-Za-z]{2,}'
  '|(?:[A-Za-z0-9-]+\\.)+(?:$_commonEndings)'
  r'|(?:[A-Za-z0-9-]+\.)+[a-z]{2,}(?=/[^\s/])'
  ')(?![\\w@-]|\\.\\w)(?:[/?#]$_rest*)?)',
);

const _trailing = {'.', ',', ';', ':', '!', '?', "'", '…', '*', '_', '~'};
const _closers = {')': '(', ']': '[', '}': '{'};

/// Every address and email in [text], in order. Punctuation that ends the sentence, and a
/// bracket opened before the address, are not part of it.
List<TextLink> textLinks(String text) {
  final links = <TextLink>[];
  for (final match in _pattern.allMatches(text)) {
    final mail = match.namedGroup('mail');
    if (mail != null) {
      links.add(TextLink(start: match.start, end: match.end, target: 'mailto:$mail'));
      continue;
    }
    final whole = match.group(0)!;
    final shown = _trimmed(whole);
    final host = shown.replaceFirst(RegExp(r'^https?://'), '');
    if (host.isEmpty) continue;
    links.add(TextLink(
      start: match.start,
      end: match.start + shown.length,
      target: match.namedGroup('url') != null ? shown : 'https://$shown',
    ));
  }
  return links;
}

String _trimmed(String address) {
  var end = address.length;
  while (end > 0) {
    final last = address[end - 1];
    if (_closers[last] case final opener?) {
      final body = address.substring(0, end);
      if (opener.allMatches(body).length >= last.allMatches(body).length) break;
    } else if (!_trailing.contains(last)) {
      break;
    }
    end--;
  }
  return address.substring(0, end);
}
