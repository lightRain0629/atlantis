import 'package:http/http.dart' as http;

/// The browser has no connect timeout to set.
http.Client createCaptureHttpClient({
  Duration connectTimeout = const Duration(seconds: 4),
}) =>
    http.Client();
