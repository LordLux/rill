/// One helper for every place that logs a stream URL (todo 119, Task 42).
///
/// A signed `googlevideo` URL carries the address of whoever resolved it, and an engine
/// failure quotes the URL it was opening — so [text] gets its `ip=` values struck before they
/// reach a log: `ip=203.0.113.7` becomes `ip=<redacted>`. The rest of the URL stays (the itag,
/// the expiry, the refusal), because that is the diagnostic; only the address goes.
///
/// A live stream's address is a `data:` playlist whose base64 holds signed URLs, `ip=` included
/// and out of sight (`architecture.md` F69), so its whole payload goes.
///
/// The sidecar's `src/redact.ts` does the same job for cookies on the other side of the RPC
/// boundary, and the release launcher strikes registered secrets again on its own — this is the
/// app's half, and it runs where the log line is written, not where the pipe is.
String redactStreamIp(String text) => text
    .replaceAllMapped(_ipParam, (m) => '${m[1]}<redacted>')
    .replaceAllMapped(_inlinePayload, (m) => '${m[1]}<redacted>');

/// The payload of a `data:` address, base64.
final _inlinePayload = RegExp('(data:[^,\\s]*;base64,)[A-Za-z0-9+/=_-]+');

/// `?ip=` or `&ip=` plus everything up to the next `&`, whitespace, quote or angle bracket.
///
/// Not a raw string: the class must exclude both quote characters, and a Dart raw string
/// cannot hold the quote that starts it, escaped or not.
final _ipParam = RegExp('([?&]ip=)[^&\\s"\'<>]+');