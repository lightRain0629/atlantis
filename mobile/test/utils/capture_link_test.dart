import 'package:flutter_test/flutter_test.dart';
import 'package:sure_mobile/utils/capture_link.dart';

void main() {
  test('recognizes sureapp://capture without text', () {
    final link = CaptureLink.parse(Uri.parse('sureapp://capture'));
    expect(link, isNotNull);
    expect(link!.text, isNull);
  });

  test('reads and decodes the text prefill', () {
    final link = CaptureLink.parse(
      Uri.parse('sureapp://capture?text=%D0%BA%D0%BE%D1%84%D0%B5%2025%20manat'),
    );
    expect(link!.text, 'кофе 25 manat');
  });

  test('treats blank text as no prefill', () {
    expect(CaptureLink.parse(Uri.parse('sureapp://capture?text=%20'))!.text,
        isNull);
  });

  test('ignores other links', () {
    expect(CaptureLink.parse(Uri.parse('sureapp://oauth/callback')), isNull);
    expect(CaptureLink.parse(Uri.parse('https://capture/x')), isNull);
  });
}
