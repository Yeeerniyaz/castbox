import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

/// Клиент API лицензий Castbox. Источник истины — сервер; локальный кэш не используется.
class CastboxLicenseApi {
  static const String base = 'https://castbox.yeee.kz';
  static const Duration _timeout = Duration(seconds: 12);

  static Future<CbxResult> _get(String path, [Map<String, String>? q]) async {
    try {
      final uri = Uri.parse('$base$path').replace(queryParameters: q);
      final r = await http.get(uri).timeout(_timeout);
      return CbxResult._from(r);
    } catch (_) {
      return CbxResult.network();
    }
  }

  static Future<CbxResult> _post(String path, Map<String, dynamic> body) async {
    try {
      final r = await http
          .post(Uri.parse('$base$path'),
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode(body))
          .timeout(_timeout);
      return CbxResult._from(r);
    } catch (_) {
      return CbxResult.network();
    }
  }

  static Future<CbxResult> billingConfig() => _get('/api/billing/config');

  static Future<CbxResult> appVersion() => _get('/api/app/version');

  static Future<CbxResult> licenseStatus(String hwid) =>
      _get('/api/license/status', {'hwid': hwid});

  /// Отправляет heartbeat мобильного контроллера с `active_target_id`,
  /// чтобы сервер продлевал слот входящей сессии `in:<HWID>` на платном Host-ПК.
  static Future<void> sendMobileHeartbeat({
    required String id,
    required String hwid,
    required String activeTargetId,
    String platform = '',
  }) async {
    if (activeTargetId.trim().isEmpty) return;
    if (id.trim().isEmpty && hwid.trim().isEmpty) return;
    try {
      await _post('/api/heartbeat', {
        if (id.isNotEmpty) 'id': id,
        if (hwid.isNotEmpty) 'hwid': hwid,
        if (platform.isNotEmpty) 'platform': platform,
        'active_target_id': activeTargetId.trim(),
      });
    } catch (_) {}
  }

  static Future<CbxResult> orderStatus(String code) =>
      _get('/api/orders/${Uri.encodeComponent(code)}/status');

  static Future<CbxResult> createOrder({
    required String plan,
    required int durationDays,
    required String contact,
    String? hwid,
  }) =>
      _post('/api/orders/manual', {
        'plan': plan,
        'duration_days': durationDays,
        'customer_contact': contact,
        if (hwid != null && hwid.isNotEmpty) 'hwid': hwid,
      });

  static Future<CbxResult> redeem(String key, String hwid, String deviceName) =>
      _post('/api/license/redeem',
          {'key': key, 'hwid': hwid, 'device_name': deviceName});

  static Future<CbxResult> rebind(String key, String hwid, String deviceName) =>
      _post('/api/license/rebind',
          {'key': key, 'hwid': hwid, 'device_name': deviceName});

  /// Форматирует ввод в CBX-XXXX-XXXX-XXXX.
  static String formatKey(String input) {
    var s = input.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
    if (s.startsWith('CBX')) s = s.substring(3);
    if (s.length > 12) s = s.substring(0, 12);
    final parts = <String>['CBX'];
    for (var i = 0; i < s.length; i += 4) {
      parts.add(s.substring(i, i + 4 > s.length ? s.length : i + 4));
    }
    return s.isEmpty ? '' : parts.join('-');
  }
}

class CbxResult {
  final bool ok;
  final int statusCode;
  final String code;
  final String message;
  final Map<String, dynamic> data;

  CbxResult(this.ok, this.statusCode, this.code, this.message, this.data);

  factory CbxResult.network() =>
      CbxResult(false, 0, 'ERR_NETWORK', '', const {});

  factory CbxResult._from(http.Response r) {
    Map<String, dynamic> d = {};
    try {
      final j = jsonDecode(utf8.decode(r.bodyBytes));
      if (j is Map<String, dynamic>) d = j;
    } catch (_) {}
    final ok = d['ok'] == true && r.statusCode >= 200 && r.statusCode < 300;
    // Сервер отдаёт код в 'code' (лицензии) либо в 'error' (rate limit, ERR_*).
    var code = (d['code'] ?? '').toString();
    final err = (d['error'] ?? '').toString();
    if (code.isEmpty && err.startsWith('ERR_')) code = err;
    if (!ok && code.isEmpty) code = 'ERR_HTTP_${r.statusCode}';
    final msg = (d['message'] ?? (err.startsWith('ERR_') ? '' : err)).toString();
    return CbxResult(ok, r.statusCode, ok ? '' : code, msg, d);
  }

  bool get canRebind => data['can_rebind'] == true;
  String get nextRebindAt => (data['next_rebind_at'] ?? '').toString();
  int get retryAfterSec => (data['retry_after_sec'] is num)
      ? (data['retry_after_sec'] as num).toInt()
      : 0;
}

/// Человекочитаемое сообщение об ошибке по коду.
String cbxErrorText(CbxResult r) {
  switch (r.code) {
    case 'ERR_KEY_INVALID':
      return 'Неверный ключ. Проверьте правильность ввода.';
    case 'ERR_KEY_USED':
      return 'Ключ уже использован.';
    case 'ERR_KEY_REVOKED':
      return 'Ключ отозван.';
    case 'ERR_KEY_EXPIRED':
      return 'Срок действия ключа истёк.';
    case 'ERR_DEVICE_LIMIT':
      return 'Ключ уже привязан к другому устройству.';
    case 'ERR_ALREADY_BOUND':
      return 'Ключ уже привязан к этому устройству.';
    case 'ERR_REBIND_LIMIT':
      return 'Перенос сейчас недоступен.';
    case 'ERR_RATE_LIMIT':
      return r.retryAfterSec > 0
          ? 'Слишком много попыток. Повторите через ${(r.retryAfterSec / 60).ceil()} мин.'
          : 'Слишком много попыток. Повторите позже.';
    case 'ERR_NO_HWID':
      return 'Не удалось определить код устройства (HWID).';
    case 'ERR_SESSION_LIMIT':
      final n = r.data['max_sessions'];
      return 'Достигнут лимит одновременных сессий${n != null ? ' ($n)' : ''}.';
    case 'ERR_BAD_CONTACT':
      return 'Укажите контакт (Telegram/WhatsApp/телефон).';
    case 'ERR_TARIFF_NOT_FOUND':
      return 'Тариф не найден. Обновите список.';
    case 'ERR_ORDER_NOT_FOUND':
      return 'Заявка не найдена.';
    case 'ERR_HOST_LICENSE_REQUIRED':
      return 'Для подключения со смартфона на удалённом ПК должна быть активная подписка.';
    case 'ERR_DEVICE_ID_REQUIRED':
      return 'Не удалось определить идентификатор устройства. Перезапустите приложение.';
    case 'ERR_NETWORK':
      return 'Нет связи с сервером. Проверьте интернет.';
  }
  return r.message.isNotEmpty ? r.message : 'Ошибка: ${r.code}';
}
