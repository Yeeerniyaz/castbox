import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_hbb/common/castbox_license_api.dart';
import 'package:http/http.dart' as http;

http.Response _jsonResp(int status, Object body) => http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

void main() {
  group('CbxResult.fromResponse', () {
    test('HTTP 200 with ok=true parses as success', () {
      final r = CbxResult.fromResponse(_jsonResp(200, {
        'ok': true,
        'tariffs': [
          {'plan': 'personal', 'duration_days': 31, 'amount': 3000}
        ],
      }));
      expect(r.ok, isTrue);
      expect(r.code, isEmpty);
      expect(r.data['tariffs'], isA<List>());
    });

    test('HTTP 200 valid JSON without ok key is accepted (no ERR_HTTP_200)', () {
      final r = CbxResult.fromResponse(_jsonResp(200, {
        'tariffs': [
          {'plan': 'personal', 'duration_days': 31, 'amount': 3000}
        ],
        'currency': 'KZT',
      }));
      expect(r.ok, isTrue);
      expect(r.code, isEmpty);
      expect(r.data['currency'], 'KZT');
    });

    test('HTTP 200 with ok=false and custom message exposes server message', () {
      final r = CbxResult.fromResponse(_jsonResp(200, {
        'ok': false,
        'message': 'Сервис оплаты временно на техобслуживании',
      }));
      expect(r.ok, isFalse);
      expect(r.code, 'ERR_BAD_RESPONSE');
      expect(cbxErrorText(r), 'Сервис оплаты временно на техобслуживании');
    });

    test('HTTP 200 with HTML/non-JSON body returns readable ERR_BAD_RESPONSE', () {
      final r = CbxResult.fromResponse(http.Response.bytes(
        utf8.encode('<html><body>Gateway page</body></html>'),
        200,
      ));
      expect(r.ok, isFalse);
      expect(r.code, 'ERR_BAD_RESPONSE');
      expect(cbxErrorText(r), contains('Некорректный ответ сервера'));
      expect(cbxErrorText(r), isNot(contains('ERR_HTTP_200')));
    });

    test('HTTP 400 LicenseError maps code and error text', () {
      final r = CbxResult.fromResponse(_jsonResp(400, {
        'ok': false,
        'code': 'ERR_KEY_INVALID',
        'error': 'Неверный ключ',
      }));
      expect(r.ok, isFalse);
      expect(r.code, 'ERR_KEY_INVALID');
      expect(cbxErrorText(r), 'Неверный ключ. Проверьте правильность ввода.');
    });

    test('HTTP 200 manual order response contains order_code', () {
      final r = CbxResult.fromResponse(_jsonResp(200, {
        'ok': true,
        'order_code': 'ORD-AB12',
        'plan': 'personal',
        'duration_days': 31,
        'amount': 3000,
      }));
      expect(r.ok, isTrue);
      expect(r.data['order_code'], 'ORD-AB12');
    });
  });
}
