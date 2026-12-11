import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

/// A client that gives up connecting after [connectTimeout], so an
/// unreachable server is noticed in seconds and the capture queues.
http.Client createCaptureHttpClient({
  Duration connectTimeout = const Duration(seconds: 4),
}) =>
    IOClient(HttpClient()..connectionTimeout = connectTimeout);
