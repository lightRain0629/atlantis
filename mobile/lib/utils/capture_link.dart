/// The quick-capture deep link: `sureapp://capture`, optionally with
/// `?text=...` to prefill the field (e.g. from a Shortcut or widget).
class CaptureLink {
  const CaptureLink({this.text});

  /// Prefill for the capture field; null when the link has none.
  final String? text;

  static const scheme = 'sureapp';
  static const host = 'capture';

  /// The link's contents, or null when [uri] isn't a capture link.
  static CaptureLink? parse(Uri uri) {
    if (uri.scheme != scheme || uri.host != host) return null;
    final text = uri.queryParameters['text']?.trim();
    return CaptureLink(text: (text == null || text.isEmpty) ? null : text);
  }
}
