import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

class OtaReleaseInfo {
  final String version;
  final String changelog;
  final String downloadUrl;
  final String sha256;
  final String fallbackUrl;
  final String platform;

  const OtaReleaseInfo({
    required this.version,
    required this.changelog,
    required this.downloadUrl,
    required this.sha256,
    required this.fallbackUrl,
    required this.platform,
  });
}

class _DigestSink implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) {
    value = data;
  }

  @override
  void close() {}
}

class CastboxOta {
  CastboxOta._();
  static final CastboxOta instance = CastboxOta._();

  static const String manifestUrl = 'https://dekmir.com/api/version/latest';
  static const String defaultFallbackUrl = 'https://dekmir.com/#download';
  static const MethodChannel _androidChannel = MethodChannel('mChannel');

  final Rxn<OtaReleaseInfo> availableUpdate = Rxn<OtaReleaseInfo>();
  final RxBool dismissed = false.obs;
  final RxBool isDownloading = false.obs;
  final RxBool isCompleted = false.obs;
  final RxDouble progress = 0.0.obs;
  final RxString statusText = ''.obs;
  final RxString errorText = ''.obs;

  http.Client? _activeClient;
  bool _cancelled = false;
  bool _checking = false;

  String? get _platformKey {
    if (kIsWeb) return null;
    if (Platform.isAndroid) return 'android';
    if (Platform.isWindows) return 'windows';
    if (Platform.isLinux) return 'linux';
    return null;
  }

  String _fileExt(String platform) {
    switch (platform) {
      case 'android':
        return 'apk';
      case 'windows':
        return 'exe';
      case 'linux':
        return 'deb';
      default:
        return 'bin';
    }
  }

  /// Compares two semantic version strings (e.g. "1.9.6" > "1.9.5").
  static bool isNewerVersion(String remote, String current) {
    List<int> parse(String v) {
      final clean = v.trim().replaceFirst(RegExp(r'^v'), '').split('+').first.split('-').first;
      return clean.split('.').map((s) => int.tryParse(s) ?? 0).toList();
    }

    final r = parse(remote);
    final c = parse(current);
    final maxLen = r.length > c.length ? r.length : c.length;
    for (var i = 0; i < maxLen; i++) {
      final rv = i < r.length ? r[i] : 0;
      final cv = i < c.length ? c[i] : 0;
      if (rv != cv) return rv > cv;
    }
    return false;
  }

  Future<void> checkForUpdate() async {
    final platform = _platformKey;
    if (platform == null || _checking) return;
    _checking = true;
    try {
      final pkg = await PackageInfo.fromPlatform();
      final resp = await http
          .get(Uri.parse(manifestUrl), headers: {'Accept': 'application/json'})
          .timeout(const Duration(seconds: 10));
      if (resp.statusCode != 200) return;

      final data = jsonDecode(utf8.decode(resp.bodyBytes));
      if (data is! Map<String, dynamic>) return;

      final remoteVersion = (data['version'] ?? '').toString().trim();
      if (remoteVersion.isEmpty || !isNewerVersion(remoteVersion, pkg.version)) {
        availableUpdate.value = null;
        return;
      }

      final platforms = data['platforms'];
      if (platforms is! Map<String, dynamic>) return;
      final platInfo = platforms[platform];
      if (platInfo is! Map<String, dynamic>) return;

      final downloadUrl = (platInfo['url'] ?? '').toString().trim();
      if (downloadUrl.isEmpty) return;

      final sha = (platInfo['sha256'] ?? '').toString().trim().toLowerCase();
      final changelog = (data['changelog'] ?? '').toString().trim();
      final fallback = (data['url'] ?? defaultFallbackUrl).toString().trim();

      availableUpdate.value = OtaReleaseInfo(
        version: remoteVersion,
        changelog: changelog,
        downloadUrl: downloadUrl,
        sha256: sha,
        fallbackUrl: fallback.isEmpty ? defaultFallbackUrl : fallback,
        platform: platform,
      );
      dismissed.value = false;
    } catch (e) {
      debugPrint('CastboxOta checkForUpdate failed: $e');
    } finally {
      _checking = false;
    }
  }

  void dismissBanner() {
    dismissed.value = true;
  }

  void cancelDownload() {
    _cancelled = true;
    _activeClient?.close();
    _activeClient = null;
    isDownloading.value = false;
    statusText.value = translate('dekmir_download_cancelled');
  }

  Future<String> _computeFileSha256(File file) async {
    final sink = _DigestSink();
    final input = sha256.startChunkedConversion(sink);
    await for (final chunk in file.openRead()) {
      input.add(chunk);
    }
    input.close();
    return sink.value?.toString().toLowerCase() ?? '';
  }

  Future<void> startUpdate(BuildContext context) async {
    final info = availableUpdate.value;
    if (info == null) return;

    if (!isDownloading.value) {
      _runUpdateFlow(info);
    }

    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogCtx) {
        return Obx(() {
          final downloading = isDownloading.value;
          final completed = isCompleted.value;
          final err = errorText.value;
          final prog = progress.value;
          final status = statusText.value;

          return AlertDialog(
            title: Text('${translate('dekmir_update')} Dekmir ${info.version}'),
            content: SizedBox(
              width: 380,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (info.changelog.isNotEmpty) ...[
                    Text(
                      info.changelog,
                      style: Theme.of(dialogCtx).textTheme.bodySmall,
                    ),
                    const SizedBox(height: 14),
                  ],
                  if (downloading) ...[
                    LinearProgressIndicator(
                      value: (prog > 0 && prog <= 1) ? prog : null,
                    ),
                    const SizedBox(height: 10),
                  ],
                  if (status.isNotEmpty)
                    Text(
                      status,
                      style: Theme.of(dialogCtx).textTheme.bodyMedium,
                    ),
                  if (err.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text(
                      err,
                      style: const TextStyle(color: Colors.redAccent, fontSize: 13),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              if (downloading)
                TextButton(
                  onPressed: () {
                    cancelDownload();
                    Navigator.of(dialogCtx).pop();
                  },
                  child: Text(translate('Cancel')),
                )
              else ...[
                if (err.isNotEmpty) ...[
                  TextButton(
                    onPressed: () async {
                      await launchUrl(Uri.parse(info.fallbackUrl));
                    },
                    child: Text(translate('dekmir_open_website')),
                  ),
                  ElevatedButton(
                    onPressed: () => _runUpdateFlow(info),
                    child: Text(translate('dekmir_retry')),
                  ),
                ],
                if (!completed && err.isEmpty)
                  ElevatedButton(
                    onPressed: () => _runUpdateFlow(info),
                    child: Text(translate('dekmir_install')),
                  ),
                TextButton(
                  onPressed: () => Navigator.of(dialogCtx).pop(),
                  child: Text(translate('dekmir_close')),
                ),
              ],
            ],
          );
        });
      },
    );
  }

  Future<void> _runUpdateFlow(OtaReleaseInfo info) async {
    _cancelled = false;
    isDownloading.value = true;
    isCompleted.value = false;
    errorText.value = '';
    progress.value = 0.0;
    statusText.value = translate('dekmir_preparing_download');

    try {
      final tmpDir = await getTemporaryDirectory();
      final ext = _fileExt(info.platform);
      final filePath = p.join(tmpDir.path, 'Dekmir-${info.version}.$ext');
      final file = File(filePath);

      bool alreadyValid = false;
      if (await file.exists() && info.sha256.isNotEmpty) {
        statusText.value = translate('dekmir_checking_file');
        final existingHash = await _computeFileSha256(file);
        if (existingHash == info.sha256) {
          alreadyValid = true;
          progress.value = 1.0;
        }
      }

      if (!alreadyValid) {
        await _downloadWithHashCheck(info, file);
      }

      if (_cancelled) return;

      statusText.value = translate('dekmir_starting_install');
      await _installFile(info, file);
    } catch (e) {
      if (!_cancelled) {
        errorText.value = 'Ошибка обновления: $e';
        statusText.value = '';
      }
    } finally {
      _activeClient?.close();
      _activeClient = null;
      isDownloading.value = false;
    }
  }

  Future<void> _downloadWithHashCheck(OtaReleaseInfo info, File targetFile) async {
    final partFile = File('${targetFile.path}.part');
    if (await partFile.exists()) {
      await partFile.delete();
    }

    final client = http.Client();
    _activeClient = client;

    final request = http.Request('GET', Uri.parse(info.downloadUrl));
    final response = await client.send(request).timeout(const Duration(seconds: 20));
    if (response.statusCode != 200) {
      throw Exception('HTTP ${response.statusCode}');
    }

    final totalBytes = response.contentLength ?? 0;
    var receivedBytes = 0;

    final digestSink = _DigestSink();
    final hashInput = sha256.startChunkedConversion(digestSink);
    final fileSink = partFile.openWrite();

    try {
      await for (final chunk in response.stream) {
        if (_cancelled) {
          throw Exception('Cancelled');
        }
        fileSink.add(chunk);
        hashInput.add(chunk);
        receivedBytes += chunk.length;

        final mbDone = (receivedBytes / (1024 * 1024)).toStringAsFixed(1);
        if (totalBytes > 0) {
          final ratio = receivedBytes / totalBytes;
          progress.value = ratio.clamp(0.0, 1.0);
          final mbTotal = (totalBytes / (1024 * 1024)).toStringAsFixed(1);
          final pct = (ratio * 100).toStringAsFixed(0);
          statusText.value = 'Скачивание: $mbDone / $mbTotal МБ ($pct%)';
        } else {
          progress.value = 0.0;
          statusText.value = 'Скачивание: $mbDone МБ...';
        }
      }
      await fileSink.flush();
      await fileSink.close();
      hashInput.close();
    } catch (e) {
      await fileSink.close();
      if (await partFile.exists()) {
        await partFile.delete();
      }
      rethrow;
    }

    if (info.sha256.isNotEmpty) {
      statusText.value = 'Проверка контрольной суммы SHA-256...';
      final actualHash = digestSink.value?.toString().toLowerCase() ?? '';
      if (actualHash != info.sha256) {
        if (await partFile.exists()) {
          await partFile.delete();
        }
        throw Exception('Контрольная сумма SHA-256 не совпадает');
      }
    }

    if (await targetFile.exists()) {
      await targetFile.delete();
    }
    await partFile.rename(targetFile.path);
  }

  Future<void> _installFile(OtaReleaseInfo info, File file) async {
    if (Platform.isAndroid) {
      final res = await _androidChannel.invokeMethod<String>(
        'install_apk',
        {'path': file.path},
      );
      if (res == 'needs_permission') {
        statusText.value =
            'Разрешите установку приложений из Dekmir в открывшихся настройках, затем вернитесь и нажмите «Установить».';
        isCompleted.value = false;
      } else {
        statusText.value = 'Установщик Android запущен. Подтвердите обновление.';
        isCompleted.value = true;
      }
      return;
    }

    if (Platform.isWindows) {
      await Process.start(file.path, const [], mode: ProcessStartMode.detached);
      statusText.value =
          'Установщик Windows запущен. Следуйте инструкциям на экране.';
      isCompleted.value = true;
      return;
    }

    if (Platform.isLinux) {
      final whichPkexec = await Process.run('which', ['pkexec']);
      if (whichPkexec.exitCode == 0) {
        statusText.value =
            'Введите пароль администратора для установки пакета .deb...';
        final res = await Process.run(
          'pkexec',
          ['apt-get', 'install', '-y', file.path],
        );
        if (res.exitCode == 0) {
          statusText.value =
              'Обновление Dekmir ${info.version} установлено! Перезапустите приложение.';
          isCompleted.value = true;
          return;
        }
      }
      // Fallback: open .deb in system software center
      await Process.start('xdg-open', [file.path], mode: ProcessStartMode.detached);
      statusText.value =
          'Пакет .deb открыт в системном установщике. Подтвердите установку и перезапустите Dekmir.';
      isCompleted.value = true;
    }
  }
}
