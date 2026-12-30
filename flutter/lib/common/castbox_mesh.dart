import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_hbb/models/platform_model.dart';

/// Castbox Mesh P2P helper (userspace WireGuard via local castbox-mesh agent).
/// - Auto-starts bundled castbox-mesh sidecar on desktop if not already running.
/// - Registers local Dekmir 9-digit ID -> Headscale 100.64.x.y IP on dekmir.com.
/// - Transparently resolves target 9-digit IDs into local P2P tunnel addresses (127.0.0.1:<port>)
///   with instant fallback to standard relay if mesh is unavailable.
class CastboxMesh {
  static const String _localApi = 'http://127.0.0.1:21120';
  static const String _remoteApi = 'https://dekmir.com';

  static bool _started = false;

  static void ensureStarted() {
    if (_started || kIsWeb) return;
    _started = true;
    _bootAndRegister();
    Timer.periodic(const Duration(minutes: 5), (_) {
      _registerSelf();
    });
  }

  static Future<void> _bootAndRegister() async {
    try {
      final alive = await _isAgentAlive();
      if (!alive) {
        await _trySpawnSidecar();
        await Future.delayed(const Duration(seconds: 4));
      }
      // The agent holds no secrets: it needs our HWID to request a short-lived
      // mesh key from the server (after the server-side licence check).
      for (var i = 0; i < 6; i++) {
        if (await _pushIdentity()) break;
        await Future.delayed(const Duration(seconds: 5));
      }
      await _registerSelf();
    } catch (_) {}
  }

  static Future<String> _localHwid() async {
    try {
      final raw = await bind.mainGetPeerOption(id: '__castbox_access_status__', key: '');
      if (raw.trim().startsWith('{')) {
        final parsed = jsonDecode(raw);
        if (parsed is Map) return (parsed['hwid'] ?? '').toString().trim();
      }
    } catch (_) {}
    return '';
  }

  static Future<bool> _pushIdentity() async {
    final hwid = await _localHwid();
    if (hwid.isEmpty) return false;
    final myId = (await bind.mainGetMyId()).replaceAll(' ', '').trim();
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 2);
    try {
      final req = await client.postUrl(Uri.parse('$_localApi/identity'));
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode({'hwid': hwid, 'id': myId}));
      final resp = await req.close().timeout(const Duration(seconds: 3));
      await resp.drain<void>();
      return resp.statusCode == 200;
    } catch (_) {
      return false;
    } finally {
      client.close(force: true);
    }
  }

  static Future<bool> _isAgentAlive() async {
    final client = HttpClient()..connectionTimeout = const Duration(milliseconds: 600);
    try {
      final req = await client.getUrl(Uri.parse('$_localApi/status'));
      final resp = await req.close().timeout(const Duration(milliseconds: 800));
      await resp.drain<void>();
      return resp.statusCode == 200;
    } catch (_) {
      return false;
    } finally {
      client.close(force: true);
    }
  }

  static Future<void> _trySpawnSidecar() async {
    if (!(Platform.isWindows || Platform.isLinux)) return;
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final candidates = Platform.isWindows
        ? <String>[
            '$exeDir\\castbox-mesh.exe',
            'C:\\ProgramData\\Dekmir\\castbox-mesh.exe',
            'C:\\ProgramData\\Castbox\\castbox-mesh.exe',
          ]
        : <String>[
            '$exeDir/castbox-mesh',
            '/usr/lib/dekmir/castbox-mesh',
            '/usr/lib/castbox/castbox-mesh',
            '/usr/local/bin/castbox-mesh',
          ];
    for (final path in candidates) {
      try {
        if (File(path).existsSync()) {
          await Process.start(
            path,
            const [],
            mode: ProcessStartMode.detached,
          );
          return;
        }
      } catch (_) {}
    }
  }

  static Future<void> _registerSelf() async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 2);
    try {
      // 1. Read local mesh_ip from castbox-mesh
      final stReq = await client.getUrl(Uri.parse('$_localApi/status'));
      final stResp = await stReq.close().timeout(const Duration(seconds: 2));
      if (stResp.statusCode != 200) return;
      final stBody = await stResp.transform(utf8.decoder).join();
      final stJson = jsonDecode(stBody);
      if (stJson is! Map) return;
      final meshIp = (stJson['mesh_ip'] ?? '').toString().trim();
      final hostname = (stJson['hostname'] ?? '').toString().trim();
      if (meshIp.isEmpty) return;

      // 2. Read local Castbox 9-digit ID
      final myId = (await bind.mainGetMyId()).replaceAll(' ', '').trim();
      if (myId.isEmpty) return;

      // 3. Register Dekmir ID -> mesh_ip on dekmir.com
      final regReq = await client.postUrl(Uri.parse('$_remoteApi/api/mesh/register'));
      regReq.headers.contentType = ContentType.json;
      regReq.write(jsonEncode({
        'castbox_id': myId,
        'mesh_ip': meshIp,
        'hostname': hostname,
        'hwid': await _localHwid(),
      }));
      final regResp = await regReq.close().timeout(const Duration(seconds: 4));
      await regResp.drain<void>();
    } catch (_) {
    } finally {
      client.close(force: true);
    }
  }

  /// Resolves a normal Castbox ID (e.g. "849210344") to a local P2P tunnel "127.0.0.1:<port>".
  /// Returns null on any error or timeout so caller falls back seamlessly to relay.
  static Future<String?> resolveDirectAddr(String rawId) async {
    if (kIsWeb) return null;
    final cid = rawId.replaceAll(' ', '').trim();
    // Skip if already an IP/hostname/port
    if (cid.isEmpty || cid.contains('.') || cid.contains(':')) return null;

    final client = HttpClient()..connectionTimeout = const Duration(milliseconds: 800);
    try {
      final uri = Uri.parse('$_localApi/connect?id=${Uri.encodeQueryComponent(cid)}');
      final req = await client.getUrl(uri);
      final resp = await req.close().timeout(const Duration(milliseconds: 1800));
      if (resp.statusCode != 200) return null;
      final body = await resp.transform(utf8.decoder).join();
      final data = jsonDecode(body);
      if (data is Map && data['ok'] == true) {
        final localAddr = (data['local_addr'] ?? '').toString().trim();
        if (localAddr.isNotEmpty) {
          debugPrint('[CastboxMesh] Direct P2P tunnel for $cid -> $localAddr (${data['peer_ip']})');
          return localAddr;
        }
      }
      return null;
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }
}
