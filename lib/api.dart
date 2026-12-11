import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

class ApiFailure implements Exception {
  final int status;
  final Map<String, dynamic> data;
  ApiFailure(this.status, this.data);
  @override
  String toString() => data['message'] is List
      ? (data['message'] as List).join(', ')
      : '${data['message'] ?? 'Error de conexión'}';
}

class DriverApi {
  final String baseUrl;
  DriverApi(String base) : baseUrl = base.replaceAll(RegExp(r'/+$'), '') {
    final u = Uri.tryParse(baseUrl);
    if (u == null ||
        u.host.isEmpty ||
        u.userInfo.isNotEmpty ||
        u.hasQuery ||
        u.hasFragment ||
        !u.path.endsWith('/api') ||
        !(u.scheme == 'https' ||
            (kDebugMode &&
                u.scheme == 'http' &&
                ['127.0.0.1', 'localhost', '10.0.2.2'].contains(u.host)))) {
      throw ArgumentError(
        'Usa HTTPS o loopback de depuración y termina en /api.',
      );
    }
  }
  Future<Map<String, dynamic>> request(
    String path, {
    String? token,
    Map<String, dynamic>? body,
  }) async {
    final client = http.Client();
    try {
      final url = Uri.parse('$baseUrl/driver/$path');
      final headers = {
        'Content-Type': 'application/json',
        if (token != null) 'Authorization': 'Bearer $token',
      };
      final r =
          await (body == null
                  ? client.get(url, headers: headers)
                  : client.post(url, headers: headers, body: jsonEncode(body)))
              .timeout(const Duration(seconds: 30));
      final decoded = jsonDecode(r.body);
      final data = decoded is Map<String, dynamic>
          ? decoded
          : <String, dynamic>{'message': 'Respuesta inválida'};
      if (r.statusCode < 200 || r.statusCode >= 300) {
        throw ApiFailure(r.statusCode, data);
      }
      return data;
    } finally {
      client.close();
    }
  }
}
