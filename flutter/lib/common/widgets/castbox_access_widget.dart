import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'dart:io' show Platform;
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/castbox_license_api.dart';
import 'package:flutter_hbb/common/castbox_mesh.dart';
import 'package:flutter_hbb/common/formatter/id_formatter.dart';
import 'package:flutter_hbb/mobile/pages/scan_page.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:get/get.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:url_launcher/url_launcher_string.dart';

/// Сравнение semver-версий (a < b -> -1, a == b -> 0, a > b -> 1).
int compareSemver(String a, String b) {
  List<int> parse(String v) {
    final clean = v.trim().split('+').first.split('-').first;
    final parts = clean.split('.');
    return List<int>.generate(
      3,
      (i) => i < parts.length ? (int.tryParse(parts[i]) ?? 0) : 0,
    );
  }

  final pa = parse(a);
  final pb = parse(b);
  for (var i = 0; i < 3; i++) {
    if (pa[i] != pb[i]) return pa[i] < pb[i] ? -1 : 1;
  }
  return 0;
}

class CastboxAccessController extends GetxController {
  final status = <String, dynamic>{}.obs;
  final loading = false.obs;
  final nowSec = (DateTime.now().millisecondsSinceEpoch ~/ 1000).obs;
  final currentVersion = ''.obs;
  final appUpdate = <String, dynamic>{}.obs;
  final updateDismissed = false.obs;

  Timer? _tickTimer;
  Timer? _syncTimer;
  bool _started = false;
  bool _forcedDialogShown = false;

  @override
  void onInit() {
    super.onInit();
    ensureStarted();
  }

  void ensureStarted() {
    if (_started) return;
    _started = true;
    CastboxMesh.ensureStarted();
    _initAppVersion();
    refreshStatus(force: false);
    _tickTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      nowSec.value = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    });
    _syncTimer = Timer.periodic(const Duration(seconds: 45), (_) {
      refreshStatus(force: false);
    });
  }

  Future<void> _initAppVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      if (info.version.trim().isNotEmpty) {
        currentVersion.value = info.version.trim();
      }
    } catch (_) {}
    await checkAppVersion();
  }

  Future<void> checkAppVersion() async {
    try {
      final res = await CastboxLicenseApi.appVersion();
      if (res.ok && res.data.isNotEmpty) {
        _applyAppUpdate(res.data);
      }
    } catch (_) {}
  }

  void _applyAppUpdate(Map<String, dynamic> info) {
    final latest = (info['latest_version'] ?? '').toString().trim();
    final minVer = (info['min_version'] ?? '').toString().trim();
    final url = (info['download_url'] ?? '').toString().trim();
    final changelog = (info['changelog'] ?? '').toString().trim();
    if (latest.isEmpty && minVer.isEmpty) return;
    appUpdate.value = {
      'latest_version': latest,
      'min_version': minVer,
      'download_url': url.isNotEmpty ? url : 'https://dekmir.com/#download',
      'changelog': changelog,
    };
    _maybeShowForcedUpdateDialog();
  }

  String get latestVersion => (appUpdate['latest_version'] ?? '').toString().trim();
  String get minVersion => (appUpdate['min_version'] ?? '').toString().trim();
  String get downloadUrl =>
      (appUpdate['download_url'] ?? 'https://dekmir.com/#download').toString().trim();
  String get changelog => (appUpdate['changelog'] ?? '').toString().trim();

  bool get isForceUpdateRequired {
    final cur = currentVersion.value.trim();
    final minV = minVersion;
    if (cur.isEmpty || minV.isEmpty) return false;
    return compareSemver(cur, minV) < 0;
  }

  bool get isSoftUpdateAvailable {
    if (updateDismissed.value) return false;
    final cur = currentVersion.value.trim();
    final lat = latestVersion;
    if (cur.isEmpty || lat.isEmpty) return false;
    if (isForceUpdateRequired) return false;
    return compareSemver(cur, lat) < 0;
  }

  void _maybeShowForcedUpdateDialog() {
    if (isWeb || _forcedDialogShown || !isForceUpdateRequired) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_forcedDialogShown || !isForceUpdateRequired) return;
      final ctx = Get.overlayContext ?? Get.context;
      if (ctx == null) return;
      _forcedDialogShown = true;
      showDialog<void>(
        context: ctx,
        barrierDismissible: false,
        builder: (dCtx) => PopScope(
          canPop: false,
          child: AlertDialog(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
            title: Row(
              children: [
                Icon(Icons.system_update_rounded, color: MyTheme.accent),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    translate('dekmir_update_required'),
                    style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
                  ),
                ),
              ],
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Установлена версия ${currentVersion.value}. Для продолжения работы требуется версия не ниже $minVersion (актуальная: $latestVersion).',
                  style: const TextStyle(fontSize: 13.5, height: 1.35),
                ),
                if (changelog.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Text(
                    changelog,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: Theme.of(dCtx).textTheme.bodySmall?.color?.withOpacity(0.85),
                    ),
                  ),
                ],
              ],
            ),
            actions: [
              ElevatedButton.icon(
                onPressed: () {
                  final u = downloadUrl;
                  if (u.isNotEmpty) {
                    launchUrlString(u, mode: LaunchMode.externalApplication);
                  }
                },
                icon: const Icon(Icons.download_rounded, size: 18),
                label: Text(translate('dekmir_download_update')),
              ),
            ],
          ),
        ),
      );
    });
  }

  @override
  void onClose() {
    _tickTimer?.cancel();
    _syncTimer?.cancel();
    super.onClose();
  }

  static bool _mobileDeviceIdSynced = false;

  static Future<void> _ensureMobileDeviceIdSynced() async {
    if (_mobileDeviceIdSynced) return;
    if (!(Platform.isAndroid || Platform.isIOS)) {
      _mobileDeviceIdSynced = true;
      return;
    }
    try {
      const ch = MethodChannel('castbox/device_id');
      final deviceId = (await ch.invokeMethod<String>('getDeviceId') ?? '').trim();
      if (deviceId.length >= 6) {
        await bind.mainGetPeerOption(
          id: '__castbox_set_mobile_id__',
          key: deviceId,
        );
        _mobileDeviceIdSynced = true;
      }
    } catch (_) {}
  }

  Future<void> refreshStatus({bool force = false}) async {
    if (loading.value && force) return;
    if (force) loading.value = true;
    try {
      await _ensureMobileDeviceIdSynced();
      final raw = await bind.mainGetPeerOption(
        id: '__castbox_access_status__',
        key: force ? 'refresh' : '',
      );
      if (raw.trim().startsWith('{')) {
        final parsed = jsonDecode(raw);
        if (parsed is Map<String, dynamic>) {
          status.value = parsed;
          nowSec.value = DateTime.now().millisecondsSinceEpoch ~/ 1000;
          final upd = parsed['app_update'];
          if (upd is Map) {
            _applyAppUpdate(Map<String, dynamic>.from(upd));
          }
        }
      }
      if (force) {
        await checkAppVersion();
      }
    } catch (_) {
    } finally {
      if (force) loading.value = false;
    }
  }

  int? currentRemainingSeconds() {
    final s = status;
    final rem = s['access_remaining_sec'];
    final fetched = s['fetched_at_ts'];
    if (rem is num && fetched is num) {
      final elapsed = nowSec.value - fetched.toInt();
      final left = rem.toInt() - (elapsed > 0 ? elapsed : 0);
      return left > 0 ? left : 0;
    }
    return null;
  }

  String formatRemainingRu(int sec) {
    if (sec <= 0) return '0 мин';
    final d = sec ~/ 86400;
    final h = (sec % 86400) ~/ 3600;
    final m = (sec % 3600) ~/ 60;
    final parts = <String>[];
    if (d > 0) parts.add('$d д');
    if (h > 0 || d > 0) parts.add('$h ч');
    parts.add('$m мин');
    return parts.join(' ');
  }
}

CastboxAccessController getCastboxAccessController() {
  if (Get.isRegistered<CastboxAccessController>()) {
    final ctrl = Get.find<CastboxAccessController>();
    ctrl.ensureStarted();
    return ctrl;
  }
  return Get.put(CastboxAccessController(), permanent: true);
}

class CastboxUpdateBanner extends StatelessWidget {
  final EdgeInsetsGeometry? margin;
  const CastboxUpdateBanner({Key? key, this.margin}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    if (isWeb) return const SizedBox.shrink();
    final ctrl = getCastboxAccessController();

    return Obx(() {
      ctrl.currentVersion.value;
      ctrl.appUpdate.length;
      ctrl.updateDismissed.value;
      if (!ctrl.isSoftUpdateAvailable) return const SizedBox.shrink();

      final latest = ctrl.latestVersion;
      final notes = ctrl.changelog;
      final url = ctrl.downloadUrl;
      final tint = MyTheme.accent;

      return Padding(
        padding: margin ??
            EdgeInsets.symmetric(
              horizontal: isMobile ? 2 : 16,
              vertical: isMobile ? 4 : 4,
            ),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
          decoration: BoxDecoration(
            color: tint.withOpacity(0.10),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: tint.withOpacity(0.32)),
          ),
          child: Row(
            children: [
              Icon(Icons.system_update_alt_rounded, size: 18, color: tint),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      translate('dekmir_update_available')
                          .replaceFirst('{}', latest),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.2,
                        fontWeight: FontWeight.w700,
                        color: tint,
                      ),
                    ),
                    if (notes.isNotEmpty)
                      Text(
                        notes,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 10.8,
                          color: Theme.of(context)
                              .textTheme
                              .bodySmall
                              ?.color
                              ?.withOpacity(0.8),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              TextButton(
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: () {
                  if (url.isNotEmpty) {
                    launchUrlString(url, mode: LaunchMode.externalApplication);
                  }
                },
                child: Text(
                  translate('dekmir_update_btn'),
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                ),
              ),
              InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => ctrl.updateDismissed.value = true,
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: Icon(
                    Icons.close_rounded,
                    size: 16,
                    color: Theme.of(context).hintColor,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    });
  }
}

class CastboxAccessBanner extends StatelessWidget {
  final EdgeInsetsGeometry? margin;
  const CastboxAccessBanner({Key? key, this.margin}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    if (isWeb) return const SizedBox.shrink();
    final ctrl = getCastboxAccessController();

    return Obx(() {
      ctrl.nowSec.value;
      final s = ctrl.status;
      if (s.isEmpty) {
        return CastboxUpdateBanner(margin: margin);
      }

      final isMobileDev = s['is_mobile'] == true;
      final banned = s['banned'] == true || s['expired'] == true;
      final mode = (s['access_mode'] ?? 'trial').toString();
      final untilLocal = (s['access_until_local'] ?? '').toString();
      final blockKind = (s['block_kind'] ?? '').toString();
      final remSec = ctrl.currentRemainingSeconds();

      late Color tint;
      late IconData icon;
      late String headline;
      late String subtitle;

      if (isMobileDev) {
        tint = const Color(0xFF059669);
        icon = Icons.smartphone_rounded;
        headline = translate('dekmir_smartphone_unlimited');
        subtitle = translate('dekmir_connect_active_pc');
      } else if (banned) {
        tint = const Color(0xFFDC2626);
        icon = Icons.lock_clock_rounded;
        headline = blockKind == 'manual_ban'
            ? translate('dekmir_access_restricted')
            : translate('dekmir_trial_expired');
        subtitle = translate('dekmir_tap_to_extend');
      } else if (mode == 'unlimited') {
        tint = const Color(0xFF059669);
        icon = Icons.verified_rounded;
        headline = translate('dekmir_unlimited_plan');
        subtitle = translate('dekmir_no_expiry');
      } else if (mode == 'trial' || mode == 'paid') {
        tint = MyTheme.accent;
        icon = Icons.schedule_rounded;
        final leftStr = remSec != null ? ctrl.formatRemainingRu(remSec) : '';
        final prefix = mode == 'trial'
            ? translate('dekmir_trial_prefix')
            : translate('dekmir_access_prefix');
        headline = leftStr.isNotEmpty
            ? '$prefix: $leftStr'
            : '$prefix · ${translate('dekmir_active')}';
        subtitle = untilLocal.isNotEmpty
            ? translate('dekmir_until_date').replaceFirst('{}', untilLocal)
            : translate('dekmir_active');
      } else {
        tint = MyTheme.accent;
        icon = Icons.verified_user_outlined;
        headline = translate('dekmir_service_status');
        subtitle = translate('dekmir_tap_to_check');
      }

      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          CastboxUpdateBanner(margin: margin),
          Padding(
        padding: margin ??
            EdgeInsets.symmetric(
              horizontal: isMobile ? 2 : 16,
              vertical: isMobile ? 4 : 6,
            ),
        child: Material(
          color: tint.withOpacity(0.08),
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => showCastboxAccessDetailsDialog(context),
            child: Container(
              padding:
                  const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: tint.withOpacity(0.28)),
              ),
              child: Row(
                children: [
                  Icon(icon, size: 18, color: tint),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          headline,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.2,
                            fontWeight: FontWeight.w700,
                            color: tint,
                          ),
                        ),
                        if (subtitle.isNotEmpty)
                          Text(
                            subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 10.8,
                              color: Theme.of(context)
                                  .textTheme
                                  .bodySmall
                                  ?.color
                                  ?.withOpacity(0.75),
                            ),
                          ),
                      ],
                    ),
                  ),
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 16,
                    color: tint.withOpacity(0.75),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
        ],
      );
    });
  }
}

void showCastboxAccessDetailsDialog(BuildContext context) {
  final ctrl = getCastboxAccessController();
  ctrl.refreshStatus(force: true);

  showDialog(
    context: context,
    builder: (ctx) => AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      titlePadding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
      contentPadding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
      actionsPadding: const EdgeInsets.fromLTRB(16, 2, 16, 14),
      title: Row(
        children: [
          Icon(Icons.verified_user_rounded, color: MyTheme.accent, size: 22),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              translate('dekmir_access_title'),
              style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w800),
            ),
          ),
          Obx(() {
            final v = ctrl.currentVersion.value.trim();
            if (v.isEmpty) return const SizedBox.shrink();
            return Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                color: Theme.of(ctx).dividerColor.withOpacity(0.14),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                'v$v',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: Theme.of(ctx).hintColor,
                ),
              ),
            );
          }),
        ],
      ),
      content: SizedBox(
        width: 440,
        child: Obx(() {
          ctrl.nowSec.value;
          final s = ctrl.status;
          final isMobileDev = s['is_mobile'] == true;
          final banned = s['banned'] == true || s['expired'] == true;
          final mode = (s['access_mode'] ?? 'trial').toString();
          final untilLocal = (s['access_until_local'] ?? '—').toString();
          final reason = (s['reason'] ?? '').toString();
          final remSec = ctrl.currentRemainingSeconds();
          final hwid = (s['hwid'] ?? '').toString();
          final id = (s['id'] ?? '').toString();
          final tg = (s['contact_telegram'] ?? '@yeeeerniyaz').toString();
          final phone = (s['contact_phone'] ?? '+7 706 606 63 23').toString();
          final wa =
              (s['contact_whatsapp'] ?? 'https://wa.me/77066066323').toString();

          String modeLabel;
          Color badgeColor;
          if (isMobileDev) {
            modeLabel = 'Смартфон · без срока действия';
            badgeColor = const Color(0xFF059669);
          } else if (banned) {
            modeLabel = s['block_kind'] == 'manual_ban'
                ? 'Нет доступа · тариф не активен'
                : 'Пробный период / срок тарифа завершён';
            badgeColor = const Color(0xFFDC2626);
          } else if (mode == 'unlimited') {
            modeLabel = 'Безлимитный доступ ∞';
            badgeColor = const Color(0xFF059669);
          } else if (mode == 'paid') {
            modeLabel = 'Оплаченный доступ';
            badgeColor = const Color(0xFF059669);
          } else {
            modeLabel = 'Пробный период';
            badgeColor = MyTheme.accent;
          }

          Widget compactCopyRow(String label, String value) {
            return Row(
              children: [
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: Theme.of(ctx).hintColor,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: SelectableText(
                    value.isNotEmpty ? value : '—',
                    textAlign: TextAlign.right,
                    maxLines: 1,
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (value.isNotEmpty) ...[
                  const SizedBox(width: 4),
                  InkWell(
                    borderRadius: BorderRadius.circular(6),
                    onTap: () {
                      Clipboard.setData(ClipboardData(text: value));
                      showToast(translate('Copied'));
                    },
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: Icon(
                        Icons.copy_rounded,
                        size: 14,
                        color: Theme.of(ctx).hintColor,
                      ),
                    ),
                  ),
                ],
              ],
            );
          }

          final formattedUntil = untilLocal.isNotEmpty && untilLocal != '—'
              ? _cbxDate(untilLocal)
              : '';

          return SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: double.infinity,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                  decoration: BoxDecoration(
                    color: badgeColor.withOpacity(0.10),
                    borderRadius: BorderRadius.circular(11),
                    border: Border.all(color: badgeColor.withOpacity(0.26)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            banned
                                ? Icons.block_rounded
                                : Icons.check_circle_rounded,
                            size: 17,
                            color: badgeColor,
                          ),
                          const SizedBox(width: 7),
                          Expanded(
                            child: Text(
                              modeLabel,
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w800,
                                color: badgeColor,
                              ),
                            ),
                          ),
                          if (!isMobileDev &&
                              mode != 'unlimited' &&
                              formattedUntil.isNotEmpty)
                            Text(
                              'до $formattedUntil',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: badgeColor.withOpacity(0.9),
                              ),
                            ),
                        ],
                      ),
                      if (!isMobileDev &&
                          !banned &&
                          mode != 'unlimited' &&
                          remSec != null) ...[
                        const SizedBox(height: 4),
                        Text(
                          'Осталось: ${ctrl.formatRemainingRu(remSec)}',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: Theme.of(ctx)
                                .textTheme
                                .bodySmall
                                ?.color
                                ?.withOpacity(0.85),
                          ),
                        ),
                      ],
                      if (banned && reason.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(reason, style: const TextStyle(fontSize: 12)),
                      ],
                    ],
                  ),
                ),
                if (id.isNotEmpty || hwid.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Container(
                    width: double.infinity,
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                    decoration: BoxDecoration(
                      color: Theme.of(ctx).dividerColor.withOpacity(0.07),
                      borderRadius: BorderRadius.circular(11),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (id.isNotEmpty)
                          compactCopyRow('Dekmir ID', formatID(id)),
                        if (id.isNotEmpty && hwid.isNotEmpty)
                          Divider(
                            height: 10,
                            thickness: 0.6,
                            color: Theme.of(ctx).dividerColor.withOpacity(0.35),
                          ),
                        if (hwid.isNotEmpty)
                          compactCopyRow('Код устройства', hwid),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                CastboxSubscriptionCard(
                    hwid: hwid, accessMode: mode, showRefresh: false),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Text(
                      'Поддержка:',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: Theme.of(ctx).hintColor,
                      ),
                    ),
                    const SizedBox(width: 8),
                    if (tg.isNotEmpty)
                      InkWell(
                        borderRadius: BorderRadius.circular(6),
                        onTap: () {
                          final h = tg.replaceFirst('@', '').trim();
                          launchUrlString('https://t.me/$h');
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 6, vertical: 3),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.send_rounded,
                                  size: 13, color: MyTheme.accent),
                              const SizedBox(width: 4),
                              Text(
                                tg,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: MyTheme.accent,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    if (phone.isNotEmpty) ...[
                      const SizedBox(width: 6),
                      InkWell(
                        borderRadius: BorderRadius.circular(6),
                        onTap: () => launchUrlString(wa),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 6, vertical: 3),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.phone_rounded,
                                  size: 13, color: Theme.of(ctx).hintColor),
                              const SizedBox(width: 4),
                              Text(
                                phone,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: Theme.of(ctx)
                                      .textTheme
                                      .bodyMedium
                                      ?.color,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                if (ctrl.loading.value)
                  const Padding(
                    padding: EdgeInsets.only(top: 8),
                    child: LinearProgressIndicator(minHeight: 2),
                  ),
              ],
            ),
          );
        }),
      ),
      actions: [
        TextButton.icon(
          icon: const Icon(Icons.refresh_rounded, size: 17),
          label: Text(translate('Refresh')),
          onPressed: () => ctrl.refreshStatus(force: true),
        ),
        ElevatedButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: Text(translate('Close')),
        ),
      ],
    ),
  );
}

class CastboxBrandEmblem extends StatelessWidget {
  final double size;
  const CastboxBrandEmblem({Key? key, this.size = 34}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(size * 0.24),
      child: loadIcon(size),
    );
  }
}

class CastboxAccessHeaderPill extends StatelessWidget {
  final bool compact;
  const CastboxAccessHeaderPill({Key? key, this.compact = false})
      : super(key: key);

  @override
  Widget build(BuildContext context) {
    if (isWeb) return const SizedBox.shrink();
    final ctrl = getCastboxAccessController();
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Obx(() {
      ctrl.nowSec.value;
      final s = ctrl.status;
      final isMobileDev = s['is_mobile'] == true;
      final banned = s['banned'] == true || s['expired'] == true;
      final mode = (s['access_mode'] ?? 'trial').toString();
      final remSec = ctrl.currentRemainingSeconds();

      late Color tint;
      late IconData icon;
      late String label;

      if (s.isEmpty) {
        tint = MyTheme.accent;
        icon = Icons.verified_user_outlined;
        label = compact ? 'Услуга' : 'Статус услуги';
      } else if (isMobileDev) {
        tint = const Color(0xFF10B981);
        icon = Icons.smartphone_rounded;
        label = compact ? 'Смартфон · ∞' : 'Смартфон · Безлимит';
      } else if (banned) {
        tint = const Color(0xFFEF4444);
        icon = Icons.lock_clock_rounded;
        label = compact ? 'Ограничен' : 'Доступ ограничен';
      } else if (mode == 'unlimited') {
        tint = const Color(0xFF10B981);
        icon = Icons.verified_rounded;
        label = compact ? 'Безлимит ∞' : 'Услуга: Безлимит ∞';
      } else {
        tint = const Color(0xFF8B6EFF);
        icon = Icons.schedule_rounded;
        final leftStr = remSec != null ? ctrl.formatRemainingRu(remSec) : '';
        label = leftStr.isNotEmpty
            ? (compact ? leftStr : 'Доступ: $leftStr')
            : 'Доступ активен';
      }

      return Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(999),
          onTap: () => showCastboxAccessDetailsDialog(context),
          child: Container(
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 10 : 13,
              vertical: compact ? 5 : 7,
            ),
            decoration: BoxDecoration(
              color: tint.withOpacity(isDark ? 0.14 : 0.10),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: tint.withOpacity(isDark ? 0.38 : 0.28),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: compact ? 14 : 15, color: tint),
                const SizedBox(width: 6),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: compact ? 11.5 : 12.5,
                    fontWeight: FontWeight.w700,
                    color: isDark ? Colors.white.withOpacity(0.94) : tint,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    });
  }
}


// ---------------------------------------------------------------------------
// Подписка: карточка, активация/продление, перенос, покупка ключа.
// Статус всегда запрашивается с сервера (/api/license/status).
// ---------------------------------------------------------------------------

String _cbxDate(dynamic v) {
  final d = DateTime.tryParse((v ?? '').toString());
  if (d == null) return '—';
  final l = d.toLocal();
  String t(int n) => n.toString().padLeft(2, '0');
  return '${t(l.day)}.${t(l.month)}.${l.year} ${t(l.hour)}:${t(l.minute)}';
}

String _cbxStatusRu(String s) {
  switch (s) {
    case 'active':
      return 'Активна';
    case 'unlimited':
      return 'Безлимит';
    case 'trial':
      return 'Пробный период';
    case 'expired':
      return 'Истекла';
    case 'banned':
      return 'Нет доступа';
    case 'free':
      return 'Нет подписки';
  }
  return s.isEmpty ? '—' : s;
}

class _CbxKeyFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(
      TextEditingValue oldValue, TextEditingValue newValue) {
    final t = CastboxLicenseApi.formatKey(newValue.text);
    return TextEditingValue(
        text: t, selection: TextSelection.collapsed(offset: t.length));
  }
}

class CastboxSubscriptionCard extends StatefulWidget {
  final String hwid;
  final String accessMode;
  final bool showRefresh;
  const CastboxSubscriptionCard({
    Key? key,
    required this.hwid,
    this.accessMode = '',
    this.showRefresh = true,
  }) : super(key: key);

  @override
  State<CastboxSubscriptionCard> createState() =>
      _CastboxSubscriptionCardState();
}

class _CastboxSubscriptionCardState extends State<CastboxSubscriptionCard> {
  CbxResult? _res;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant CastboxSubscriptionCard old) {
    super.didUpdateWidget(old);
    if (old.hwid != widget.hwid) _load();
  }

  Future<void> _load() async {
    if (widget.hwid.isEmpty) return;
    setState(() => _loading = true);
    final r = await CastboxLicenseApi.licenseStatus(widget.hwid);
    if (!mounted) return;
    setState(() {
      _res = r;
      _loading = false;
    });
  }

  Widget _row(String l, String v, {bool copy = false, Widget? trailing}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(children: [
        Text(l,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
                fontSize: 12, color: Theme.of(context).hintColor)),
        const SizedBox(width: 10),
        Expanded(
            child: SelectableText(v.isEmpty ? '—' : v,
                textAlign: TextAlign.right,
                style: const TextStyle(
                    fontSize: 12.5, fontWeight: FontWeight.w600))),
        if (trailing != null) ...[
          const SizedBox(width: 6),
          trailing,
        ],
        if (copy && v.isNotEmpty)
          InkWell(
            onTap: () {
              Clipboard.setData(ClipboardData(text: v));
              showToast(translate('Copied'));
            },
            child: const Padding(
                padding: EdgeInsets.all(4),
                child: Icon(Icons.copy_rounded, size: 15)),
          ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final r = _res;
    final d = r?.data ?? const <String, dynamic>{};
    final lic = d['license'] is Map ? d['license'] as Map : null;
    final rawStatus = (d['status'] ?? '').toString();
    final trialMode =
        (d['trial'] is Map ? (d['trial'] as Map)['access_mode'] : null)
                ?.toString() ??
            '';
    final status = (rawStatus == 'free' &&
            (trialMode == 'unlimited' || widget.accessMode == 'unlimited'))
        ? 'unlimited'
        : rawStatus;
    final bool isMobileUi = isAndroid || isIOS;
    final Color statusBadgeColor = (status == 'active' ||
            status == 'unlimited' ||
            status == 'paired_phone')
        ? const Color(0xFF059669)
        : (status == 'banned'
            ? const Color(0xFFDC2626)
            : const Color(0xFFD97706));
    final String statusBadgeText =
        status.isNotEmpty ? _cbxStatusRu(status) : '';

    final children = <Widget>[
      Row(children: [
        const Icon(Icons.workspace_premium_rounded, size: 17),
        const SizedBox(width: 6),
        const Expanded(
            child: Text('Подписка',
                style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800))),
        if (!isMobileUi && r != null && r.ok && statusBadgeText.isNotEmpty)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
            decoration: BoxDecoration(
              color: statusBadgeColor.withOpacity(0.12),
              borderRadius: BorderRadius.circular(20),
            ),
            child: Text(
              statusBadgeText,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: statusBadgeColor,
              ),
            ),
          ),
        if (_loading) ...[
          const SizedBox(width: 8),
          const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2)),
        ] else if (widget.showRefresh) ...[
          const SizedBox(width: 6),
          InkWell(
              onTap: _load,
              child: const Icon(Icons.refresh_rounded, size: 17)),
        ],
      ]),
      const SizedBox(height: 6),
    ];
    if (widget.hwid.isEmpty) {
      children.add(const Text('Код устройства ещё не определён.',
          style: TextStyle(fontSize: 12)));
    } else if (r == null) {
      children.add(const Text('Проверка статуса на сервере…',
          style: TextStyle(fontSize: 12)));
    } else if (!r.ok) {
      children.add(Text(cbxErrorText(r),
          style: const TextStyle(fontSize: 12, color: Color(0xFFDC2626))));
    } else {
      final pairedPc = (d['paired_pc_hwid'] ?? '').toString();
      final pairedPhone = d['paired_phone'] is Map ? d['paired_phone'] as Map : null;
      final shortPc = pairedPc.length > 10 ? '${pairedPc.substring(0, 10)}…' : pairedPc;
      final planName = (lic?['plan'] ?? '').toString().toLowerCase();
      final planRu = planName == 'mobile'
          ? 'Смартфон'
          : (planName == 'custom'
              ? 'Индивидуальный'
              : (planName == 'personal'
                  ? 'Personal'
                  : (planName == 'pro'
                      ? 'Pro'
                      : (planName == 'business' ? 'Business' : planName))));

      if (isMobileUi) {
        final bool isPaired = status == 'paired_phone';
        final bool isActive = status == 'active';
        final Color accent = (isPaired || isActive)
            ? const Color(0xFF16A34A)
            : (status == 'banned'
                ? const Color(0xFFDC2626)
                : const Color(0xFFD97706));
        final IconData badgeIcon = isPaired
            ? Icons.phonelink_rounded
            : (isActive
                ? Icons.verified_rounded
                : (status == 'banned'
                    ? Icons.block_rounded
                    : Icons.smartphone_rounded));
        final String headline = isPaired
            ? 'Телефон привязан к ПК'
            : (isActive
                ? 'Подписка активна${planRu.isNotEmpty ? ' ($planRu)' : ''}'
                : (status == 'banned' ? 'Нет доступа' : 'Нет активного тарифа'));
        final String subtitle = isPaired
            ? (shortPc.isNotEmpty
                ? 'ПК: $shortPc · 1 сессия${lic?['expires_at'] != null ? ' · до ${_cbxDate(lic!['expires_at'])}' : ''}'
                : 'Доступ по лицензии ПК · 1 сессия')
            : (isActive
                ? '1 смартфон · 1 сессия${lic?['expires_at'] != null ? ' · до ${_cbxDate(lic!['expires_at'])}' : ''}'
                : 'Привяжите к ПК по QR бесплатно или купите тариф «Смартфон» (1 000 ₸/мес)');
        children.add(Container(
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: accent.withOpacity(0.10),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: accent.withOpacity(0.35)),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(badgeIcon, color: accent, size: 22),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      headline,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: accent,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(subtitle, style: const TextStyle(fontSize: 12)),
                  ],
                ),
              ),
            ],
          ),
        ));
        final fq = d['free_quota'] is Map ? d['free_quota'] as Map : null;
        if (fq != null && !isPaired && !isActive && status != 'unlimited') {
          final dailyRemMin = (((fq['daily_remaining_sec'] as num?)?.toInt() ?? 0) / 60).ceil();
          final weeklyRemMin = (((fq['weekly_remaining_sec'] as num?)?.toInt() ?? 0) / 60).ceil();
          children.add(const SizedBox(height: 6));
          children.add(Text(
            'Бесплатно: $dailyRemMin мин/день · $weeklyRemMin мин/нед',
            style: const TextStyle(fontSize: 12),
          ));
        }
        if (status == 'banned' && (d['reason'] ?? '').toString().isNotEmpty) {
          children.add(const SizedBox(height: 4));
          children.add(_row('Причина', d['reason'].toString()));
        }
      } else {
        if (lic != null) {
          final maxDev = (lic['max_devices'] ?? '—').toString();
          final maxSess = (lic['max_sessions'] ?? '—').toString();
          final activeSess = (d['sessions_active'] ?? 0).toString();
          children.addAll([
            _row('Тариф', planRu),
            _row('Ключ',
                (lic['key_masked'] ?? lic['key_prefix'] ?? '').toString()),
            _row('Действует до', _cbxDate(lic['expires_at'])),
            _row('Лимиты', '$maxDev ПК · $activeSess/$maxSess сессий'),
          ]);
        } else if (status == 'trial' && d['trial'] is Map) {
          children.add(_row('Пробный до',
              _cbxDate((d['trial'] as Map)['access_until'])));
        }
        final fq = d['free_quota'] is Map ? d['free_quota'] as Map : null;
        if (fq != null &&
            lic == null &&
            status != 'paired_phone' &&
            status != 'active' &&
            status != 'unlimited') {
          final dailyRemSec = (fq['daily_remaining_sec'] as num?)?.toInt() ?? 0;
          final weeklyRemSec =
              (fq['weekly_remaining_sec'] as num?)?.toInt() ?? 0;
          final dailyRemMin = (dailyRemSec / 60).ceil();
          final weeklyRemMin = (weeklyRemSec / 60).ceil();
          children.add(_row(
            'Бесплатно',
            '$dailyRemMin/20 мин в день · $weeklyRemMin/90 в нед',
          ));
        }
        if (pairedPhone != null) {
          final pName = (pairedPhone['phone_name'] ??
                  pairedPhone['phone_hwid'] ??
                  'Телефон')
              .toString();
          children.add(_row(
            'Телефон',
            pName,
            trailing: Tooltip(
              message: 'Отвязать телефон',
              child: InkWell(
                borderRadius: BorderRadius.circular(6),
                onTap: widget.hwid.isEmpty
                    ? null
                    : () async {
                        final res =
                            await CastboxLicenseApi.unpairPhone(widget.hwid);
                        if (res.ok) {
                          showToast('Телефон отвязан');
                          _load();
                        } else {
                          showToast(cbxErrorText(res));
                        }
                      },
                child: const Padding(
                  padding: EdgeInsets.all(3),
                  child: Icon(Icons.link_off_rounded,
                      size: 15, color: Color(0xFFDC2626)),
                ),
              ),
            ),
          ));
        }
        if (status == 'banned' && (d['reason'] ?? '').toString().isNotEmpty) {
          children.add(_row('Причина', d['reason'].toString()));
        }
      }
    }
    children.add(const SizedBox(height: 10));
    if (isMobileUi) {
      children.add(SizedBox(
        width: double.infinity,
        child: ElevatedButton.icon(
          icon: const Icon(Icons.qr_code_scanner_rounded, size: 18),
          label: Text(status == 'paired_phone'
              ? 'Перепривязать к ПК (QR)'
              : 'Привязать к ПК (QR)'),
          onPressed: widget.hwid.isEmpty
              ? null
              : () async {
                  await showCastboxPairPhoneMobileDialog(context, widget.hwid);
                  _load();
                  getCastboxAccessController().refreshStatus(force: true);
                },
        ),
      ));
      children.add(const SizedBox(height: 8));
      children.add(Row(children: [
        Expanded(
          child: OutlinedButton.icon(
            icon: const Icon(Icons.vpn_key_rounded, size: 16),
            label: Text(status == 'active' ? 'Продлить' : 'Ввести ключ'),
            onPressed: widget.hwid.isEmpty
                ? null
                : () async {
                    await showCastboxActivationDialog(context, widget.hwid);
                    _load();
                    getCastboxAccessController().refreshStatus(force: true);
                  },
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: OutlinedButton.icon(
            icon: const Icon(Icons.open_in_new_rounded, size: 16),
            label: const Text('Тарифы'),
            onPressed: () => launchUrlString(
              'https://dekmir.com/#pricing',
              mode: LaunchMode.externalApplication,
            ),
          ),
        ),
      ]));
    } else {
      children.add(Row(children: [
        Expanded(
          child: ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
            ),
            icon: const Icon(Icons.vpn_key_rounded, size: 15),
            label: Text(
              status == 'active' ? 'Продлить' : 'Ввести ключ',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            onPressed: widget.hwid.isEmpty
                ? null
                : () async {
                    await showCastboxActivationDialog(context, widget.hwid);
                    _load();
                    getCastboxAccessController().refreshStatus(force: true);
                  },
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
            ),
            icon: const Icon(Icons.qr_code_2_rounded, size: 15),
            label: const Text(
              'Телефон',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            onPressed: widget.hwid.isEmpty
                ? null
                : () async {
                    await showCastboxPairPhoneDesktopDialog(
                        context, widget.hwid);
                    _load();
                  },
          ),
        ),
        const SizedBox(width: 8),
        OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
          ),
          icon: const Icon(Icons.open_in_new_rounded, size: 15),
          label: const Text('Тарифы'),
          onPressed: () => launchUrlString(
            'https://dekmir.com/#pricing',
            mode: LaunchMode.externalApplication,
          ),
        ),
      ]));
    }
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
            color: Theme.of(context).dividerColor.withOpacity(0.55)),
      ),
      child: Column(
          crossAxisAlignment: CrossAxisAlignment.start, children: children),
    );
  }
}

String _cbxDeviceName() {
  try {
    return 'Dekmir ${isAndroid ? 'Android' : isWindows ? 'Windows' : 'Linux'}';
  } catch (_) {
    return 'Dekmir';
  }
}

Future<void> showCastboxPairPhoneDesktopDialog(
    BuildContext context, String pcHwid) async {
  await showDialog(
    context: context,
    builder: (ctx) => _CastboxPairPhoneDesktopDialog(pcHwid: pcHwid),
  );
}

class _CastboxPairPhoneDesktopDialog extends StatefulWidget {
  final String pcHwid;
  const _CastboxPairPhoneDesktopDialog({required this.pcHwid});

  @override
  State<_CastboxPairPhoneDesktopDialog> createState() =>
      _CastboxPairPhoneDesktopDialogState();
}

class _CastboxPairPhoneDesktopDialogState
    extends State<_CastboxPairPhoneDesktopDialog> {
  bool _loading = true;
  String? _error;
  String _code = '';
  String _qrPayload = '';
  String _pairedPhone = '';
  int _secondsLeft = 0;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _fetchCode();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _fetchCode() async {
    _timer?.cancel();
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    final r = await CastboxLicenseApi.createPhonePairCode(widget.pcHwid);
    if (!mounted) return;
    if (!r.ok) {
      setState(() {
        _loading = false;
        _error = (r.data['message'] ?? r.data['error'] ?? cbxErrorText(r))
            .toString();
      });
      return;
    }
    final code = (r.data['code'] ?? '').toString();
    final qr = (r.data['qr_payload'] ?? 'castbox://pair?code=$code').toString();
    final ttl = (r.data['ttl_seconds'] is num)
        ? (r.data['ttl_seconds'] as num).toInt()
        : 300;
    final paired = r.data['paired_phone'];
    final pairedName = paired is Map
        ? (paired['phone_name'] ?? paired['phone_hwid'] ?? '').toString()
        : '';
    setState(() {
      _loading = false;
      _code = code;
      _qrPayload = qr;
      _pairedPhone = pairedName;
      _secondsLeft = ttl > 0 ? ttl : 300;
    });
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      if (_secondsLeft <= 1) {
        t.cancel();
        _fetchCode();
      } else {
        setState(() => _secondsLeft -= 1);
      }
    });
  }

  String _fmtCode(String c) =>
      c.length == 6 ? '${c.substring(0, 3)} ${c.substring(3)}' : c;

  String _fmtTime(int s) {
    final m = (s ~/ 60).toString().padLeft(2, '0');
    final sec = (s % 60).toString().padLeft(2, '0');
    return '$m:$sec';
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      title: Row(
        children: [
          Icon(Icons.phonelink_rounded, color: MyTheme.accent),
          const SizedBox(width: 9),
          const Expanded(
            child: Text(
              'Привязка телефона к ПК',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 380,
        child: _loading
            ? const Padding(
                padding: EdgeInsets.symmetric(vertical: 28),
                child: Center(child: CircularProgressIndicator()),
              )
            : _error != null
                ? Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(_error!, style: const TextStyle(color: Colors.red)),
                      const SizedBox(height: 10),
                      const Text(
                        'Для привязки телефона нужна активная подписка на этом ПК.',
                        style: TextStyle(fontSize: 12),
                      ),
                    ],
                  )
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text(
                        'Откройте Dekmir на телефоне → «Привязать к ПК» и введите код или отсканируйте QR:',
                        style: TextStyle(fontSize: 12),
                      ),
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: QrImageView(
                          data: _qrPayload,
                          version: QrVersions.auto,
                          size: 168,
                          backgroundColor: Colors.white,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          SelectableText(
                            _fmtCode(_code),
                            style: const TextStyle(
                              fontSize: 26,
                              fontWeight: FontWeight.bold,
                              letterSpacing: 3,
                            ),
                          ),
                          const SizedBox(width: 6),
                          IconButton(
                            tooltip: 'Скопировать код',
                            icon: const Icon(Icons.copy_rounded, size: 18),
                            onPressed: () {
                              Clipboard.setData(ClipboardData(text: _code));
                              showToast('Код скопирован');
                            },
                          ),
                        ],
                      ),
                      Text(
                        'Действителен ещё ${_fmtTime(_secondsLeft)} (обновится автоматически)',
                        style: const TextStyle(
                            fontSize: 12, color: Colors.grey),
                      ),
                      if (_pairedPhone.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Text(
                          'Сейчас привязан: $_pairedPhone',
                          style: const TextStyle(fontSize: 12),
                        ),
                      ],
                      const SizedBox(height: 8),
                      const Text(
                        'Замена привязанного телефона: не чаще 1 раза в день и 5 раз в месяц.',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 11, color: Colors.grey),
                      ),
                    ],
                  ),
      ),
      actions: [
        if (!_loading)
          TextButton.icon(
            icon: const Icon(Icons.refresh_rounded, size: 17),
            onPressed: _fetchCode,
            label: const Text('Новый код'),
          ),
        ElevatedButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Закрыть'),
        ),
      ],
    );
  }
}

Future<void> showCastboxPairPhoneMobileDialog(
    BuildContext context, String phoneHwid) async {
  final ctl = TextEditingController();
  String? error;
  bool busy = false;
  await showDialog(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setS) {
      Future<void> submit() async {
        final raw = ctl.text.trim();
        if (raw.isEmpty) {
          setS(() => error = 'Введите 6-значный код с ПК');
          return;
        }
        setS(() {
          busy = true;
          error = null;
        });
        final r = await CastboxLicenseApi.claimPhonePairCode(
            raw, phoneHwid, _cbxDeviceName());
        if (!ctx.mounted) return;
        if (r.ok) {
          Navigator.of(ctx).pop();
          showToast('Телефон привязан к ПК');
          return;
        }
        setS(() {
          busy = false;
          error = (r.data['message'] ?? r.data['error'] ?? cbxErrorText(r))
              .toString();
        });
      }

      return AlertDialog(
        title: const Text('Привязать телефон к ПК'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'На ПК откройте «Привязать телефон» и отсканируйте QR-код камерой или введите 6-значный код вручную. Код действует 5 минут.',
              style: TextStyle(fontSize: 12),
            ),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                icon: const Icon(Icons.qr_code_scanner_rounded, size: 18),
                label: const Text('Сканировать QR камерой'),
                onPressed: busy
                    ? null
                    : () async {
                        final scanned = await Navigator.of(ctx).push<String>(
                          MaterialPageRoute(
                            builder: (_) => const ScanPage(
                              returnRawResult: true,
                              title: 'Сканировать QR с ПК',
                            ),
                          ),
                        );
                        if (scanned != null &&
                            scanned.trim().isNotEmpty &&
                            ctx.mounted) {
                          ctl.text = scanned.trim();
                          await submit();
                        }
                      },
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: ctl,
              autofocus: false,
              keyboardType: TextInputType.text,
              decoration: const InputDecoration(
                labelText: 'Код с ПК',
                hintText: '123456',
                border: OutlineInputBorder(),
              ),
              onSubmitted: (_) => busy ? null : submit(),
            ),
            if (error != null) ...[
              const SizedBox(height: 8),
              Text(error!, style: const TextStyle(color: Colors.red, fontSize: 12)),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: busy ? null : () => Navigator.of(ctx).pop(),
            child: const Text('Отмена'),
          ),
          ElevatedButton(
            onPressed: busy ? null : submit,
            child: busy
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text('Привязать'),
          ),
        ],
      );
    }),
  );
  ctl.dispose();
}

Future<void> showCastboxActivationDialog(
    BuildContext context, String hwid) async {
  final ctl = TextEditingController();
  String? error;
  String? info;
  bool busy = false;
  CbxResult? limit; // ERR_DEVICE_LIMIT
  await showDialog(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setS) {
      Future<void> submit({required bool rebind}) async {
        final key = ctl.text.trim();
        if (key.length != 18) {
          setS(() => error = 'Введите ключ полностью: CBX-XXXX-XXXX-XXXX');
          return;
        }
        setS(() {
          busy = true;
          error = null;
          info = null;
        });
        final r = rebind
            ? await CastboxLicenseApi.rebind(key, hwid, _cbxDeviceName())
            : await CastboxLicenseApi.redeem(key, hwid, _cbxDeviceName());
        if (!ctx.mounted) return;
        if (r.ok) {
          Navigator.of(ctx).pop();
          showToast(rebind ? 'Подписка перенесена на это устройство' : 'Ключ активирован');
          return;
        }
        setS(() {
          busy = false;
          limit = null;
          if (r.code == 'ERR_DEVICE_LIMIT') {
            limit = r;
          } else {
            error = cbxErrorText(r) +
                (r.code == 'ERR_REBIND_LIMIT' && r.nextRebindAt.isNotEmpty
                    ? ' Следующий перенос: ${_cbxDate(r.nextRebindAt)}.'
                    : '');
          }
        });
      }

      final lim = limit;
      final theme = Theme.of(ctx);
      final isDark = theme.brightness == Brightness.dark;
      final accent = MyTheme.accent;
      final surfaceBg = isDark ? const Color(0xFF141820) : Colors.white;
      final fieldBg =
          isDark ? const Color(0xFF1E2430) : const Color(0xFFF3F6FA);
      final borderColor =
          isDark ? const Color(0xFF2D3545) : const Color(0xFFD5DCE6);
      final mutedColor =
          isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B);

      return AlertDialog(
        backgroundColor: surfaceBg,
        contentPadding: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: borderColor, width: 1),
        ),
        insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(22, 20, 22, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        color: accent.withOpacity(isDark ? 0.18 : 0.12),
                        borderRadius: BorderRadius.circular(11),
                      ),
                      child: Icon(Icons.vpn_key_rounded, color: accent, size: 20),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Активация лицензии',
                            style: TextStyle(
                              fontSize: 16.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Введите лицензионный ключ Dekmir',
                            style: TextStyle(fontSize: 12.5, color: mutedColor),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      onPressed: busy ? null : () => Navigator.of(ctx).pop(),
                      icon: Icon(Icons.close_rounded, size: 20, color: mutedColor),
                      splashRadius: 18,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                    ),
                  ],
                ),
                const SizedBox(height: 18),
                TextField(
                  controller: ctl,
                  autofocus: true,
                  enabled: !busy,
                  inputFormatters: [_CbxKeyFormatter()],
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 1.2,
                  ),
                  decoration: InputDecoration(
                    hintText: 'CBX-XXXX-XXXX-XXXX',
                    hintStyle: TextStyle(
                      fontFamily: 'monospace',
                      fontWeight: FontWeight.w500,
                      letterSpacing: 1.2,
                      color: mutedColor.withOpacity(0.7),
                    ),
                    filled: true,
                    fillColor: fieldBg,
                    contentPadding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 14),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(color: borderColor),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(color: borderColor),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(color: accent, width: 1.6),
                    ),
                    suffixIcon: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (ctl.text.isNotEmpty)
                          IconButton(
                            tooltip: 'Очистить',
                            icon: Icon(Icons.clear_rounded,
                                size: 18, color: mutedColor),
                            onPressed: busy
                                ? null
                                : () => setS(() {
                                      ctl.clear();
                                      limit = null;
                                      error = null;
                                    }),
                          ),
                        IconButton(
                          tooltip: 'Вставить из буфера',
                          icon: Icon(Icons.content_paste_rounded,
                              size: 18, color: accent),
                          onPressed: busy
                              ? null
                              : () async {
                                  final data = await Clipboard.getData(
                                      Clipboard.kTextPlain);
                                  final txt = (data?.text ?? '').trim();
                                  if (txt.isEmpty || !ctx.mounted) return;
                                  final formatted = _CbxKeyFormatter()
                                      .formatEditUpdate(
                                          TextEditingValue.empty,
                                          TextEditingValue(text: txt));
                                  setS(() {
                                    ctl.value = formatted;
                                    limit = null;
                                    error = null;
                                  });
                                },
                        ),
                      ],
                    ),
                  ),
                  onChanged: (_) => setS(() {
                    limit = null;
                    error = null;
                  }),
                  onSubmitted: (_) => busy ? null : submit(rebind: false),
                ),
                if (error != null)
                  Container(
                    margin: const EdgeInsets.only(top: 12),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: const Color(0xFFDC2626)
                          .withOpacity(isDark ? 0.16 : 0.08),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: const Color(0xFFDC2626).withOpacity(0.35),
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(Icons.error_outline_rounded,
                            size: 18, color: Color(0xFFDC2626)),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            error!,
                            style: TextStyle(
                              fontSize: 12.5,
                              height: 1.35,
                              color: isDark
                                  ? const Color(0xFFFCA5A5)
                                  : const Color(0xFFB91C1C),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                if (info != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Text(info!, style: const TextStyle(fontSize: 13)),
                  ),
                if (lim != null)
                  Container(
                    margin: const EdgeInsets.only(top: 12),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF59E0B)
                          .withOpacity(isDark ? 0.16 : 0.1),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: const Color(0xFFF59E0B).withOpacity(0.4),
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(Icons.swap_horiz_rounded,
                            size: 18, color: Color(0xFFF59E0B)),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            lim.canRebind
                                ? 'Ключ привязан к другому устройству. Перенести подписку на это устройство? '
                                    'Самое старое устройство будет отвязано.'
                                    '${lim.data['rebinds_left'] != null ? '\nОсталось переносов: ${lim.data['rebinds_left']}.' : ''}'
                                : 'Ключ привязан к другому устройству, перенос сейчас недоступен.'
                                    '${lim.nextRebindAt.isNotEmpty ? '\nСледующий перенос возможен: ${_cbxDate(lim.nextRebindAt)}.' : ''}',
                            style: const TextStyle(fontSize: 12.5, height: 1.35),
                          ),
                        ),
                      ],
                    ),
                  ),
                const SizedBox(height: 18),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(
                      onPressed: busy ? null : () => Navigator.of(ctx).pop(),
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 16, vertical: 12),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                      child: Text(translate('Cancel')),
                    ),
                    const SizedBox(width: 8),
                    ElevatedButton(
                      onPressed: busy
                          ? null
                          : () => submit(
                              rebind: lim != null && lim.canRebind),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: accent,
                        foregroundColor: Colors.white,
                        elevation: 0,
                        padding: const EdgeInsets.symmetric(
                            horizontal: 20, vertical: 12),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                      child: busy
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : Text(
                              lim != null && lim.canRebind
                                  ? 'Перенести сюда'
                                  : 'Активировать',
                              style:
                                  const TextStyle(fontWeight: FontWeight.w600),
                            ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
    }),
  );
  ctl.dispose();
}

Future<void> showCastboxBuyDialog(BuildContext context, String hwid) async {
  await showDialog(
    context: context,
    builder: (ctx) => _CastboxBuyDialog(hwid: hwid),
  );
}

class _CastboxBuyDialog extends StatefulWidget {
  final String hwid;
  const _CastboxBuyDialog({Key? key, required this.hwid}) : super(key: key);

  @override
  State<_CastboxBuyDialog> createState() => _CastboxBuyDialogState();
}

class _CastboxBuyDialogState extends State<_CastboxBuyDialog> {
  CbxResult? _cfg;
  CbxResult? _order;
  CbxResult? _orderStatus;
  int _devices = 1;
  int _days = 30;
  int _sessions = 1;
  String? _error;
  bool _busy = false;
  final _contact = TextEditingController();

  @override
  void initState() {
    super.initState();
    _loadCfg();
  }

  @override
  void dispose() {
    _contact.dispose();
    super.dispose();
  }

  Map<String, dynamic> _customPricing() {
    final raw = _cfg?.data['custom_pricing'];
    final cp = <String, dynamic>{
      'enabled': true,
      'min_devices': 1,
      'max_devices': 20,
      'min_days': 7,
      'max_days': 365,
      'min_sessions': 1,
      'max_sessions': 10,
      'price_per_device_30d': 3000,
      'extra_session_30d': 500,
      'round_step': 100,
      'min_amount': 1000,
      'volume_discounts': const [
        {'min_devices': 10, 'pct': 25},
        {'min_devices': 5, 'pct': 15},
        {'min_devices': 2, 'pct': 8},
      ],
      'duration_discounts': const [
        {'min_days': 365, 'pct': 25},
        {'min_days': 180, 'pct': 15},
        {'min_days': 90, 'pct': 10},
      ],
    };
    if (raw is Map) {
      raw.forEach((k, v) => cp[k.toString()] = v);
    }
    return cp;
  }

  int _asInt(dynamic v, int def) {
    if (v is num) return v.toInt();
    return int.tryParse('$v') ?? def;
  }

  Map<String, dynamic> _computeQuote() {
    final cp = _customPricing();
    final minDev = _asInt(cp['min_devices'], 1);
    final maxDev = _asInt(cp['max_devices'], 20);
    final minDays = _asInt(cp['min_days'], 7);
    final maxDays = _asInt(cp['max_days'], 365);
    final minSes = _asInt(cp['min_sessions'], 1);
    final maxSes = _asInt(cp['max_sessions'], 10);

    final devices = _devices.clamp(minDev, maxDev);
    final days = _days.clamp(minDays, maxDays);
    final sessions = _sessions.clamp(minSes, maxSes);

    final tariffs = (_cfg?.data['tariffs'] is List)
        ? (_cfg!.data['tariffs'] as List).whereType<Map>().toList()
        : <Map>[];
    for (final t in tariffs) {
      if (_asInt(t['max_devices'], 1) == devices &&
          _asInt(t['duration_days'], 0) == days &&
          _asInt(t['max_sessions'], 1) == sessions) {
        return {
          'plan': (t['plan'] ?? 'personal').toString(),
          'label': (t['label'] ?? t['plan'] ?? '').toString(),
          'duration_days': days,
          'max_devices': devices,
          'max_sessions': sessions,
          'amount': _asInt(t['amount'] ?? t['price'], 0),
          'volume_discount_pct': 0,
          'duration_discount_pct': 0,
          'matched_preset': true,
        };
      }
    }

    int volPct = 0;
    final volRules = (cp['volume_discounts'] is List)
        ? (cp['volume_discounts'] as List).whereType<Map>().toList()
        : <Map>[];
    volRules.sort((a, b) =>
        _asInt(b['min_devices'], 0).compareTo(_asInt(a['min_devices'], 0)));
    for (final r in volRules) {
      if (devices >= _asInt(r['min_devices'], 0)) {
        volPct = _asInt(r['pct'], 0);
        break;
      }
    }

    int durPct = 0;
    final durRules = (cp['duration_discounts'] is List)
        ? (cp['duration_discounts'] as List).whereType<Map>().toList()
        : <Map>[];
    durRules.sort((a, b) =>
        _asInt(b['min_days'], 0).compareTo(_asInt(a['min_days'], 0)));
    for (final r in durRules) {
      if (days >= _asInt(r['min_days'], 0)) {
        durPct = _asInt(r['pct'], 0);
        break;
      }
    }

    final perDev = _asInt(cp['price_per_device_30d'], 3000);
    final extraSes = _asInt(cp['extra_session_30d'], 500);
    final monthlyBase =
        devices * perDev + (sessions > 1 ? (sessions - 1) * extraSes : 0);
    final raw =
        monthlyBase * (1.0 - volPct / 100.0) * (days / 30.0) * (1.0 - durPct / 100.0);
    final step = _asInt(cp['round_step'], 100).clamp(1, 100000);
    final minAmount = _asInt(cp['min_amount'], 1000);
    final rounded = ((raw / step).round()) * step;
    final amount = rounded < minAmount ? minAmount : rounded;

    return {
      'plan': 'custom',
      'label': 'Свой тариф',
      'duration_days': days,
      'max_devices': devices,
      'max_sessions': sessions,
      'amount': amount,
      'volume_discount_pct': volPct,
      'duration_discount_pct': durPct,
      'matched_preset': false,
    };
  }

  Future<void> _loadCfg() async {
    if (_cfg != null) {
      setState(() {
        _cfg = null;
        _error = null;
      });
    }
    final r = await CastboxLicenseApi.billingConfig();
    if (!mounted) return;
    setState(() {
      _cfg = r;
      if (r.ok && r.data['tariffs'] is List) {
        final tariffs = (r.data['tariffs'] as List).whereType<Map>().toList();
        if (tariffs.isNotEmpty) {
          final t = tariffs.first;
          _devices = _asInt(t['max_devices'], 1);
          _days = _asInt(t['duration_days'], 30);
          _sessions = _asInt(t['max_sessions'], 1);
        }
      }
    });
  }

  Future<void> _create() async {
    if (_contact.text.trim().isEmpty) {
      setState(() => _error = 'Укажите контакт (Telegram/WhatsApp/телефон)');
      return;
    }
    final isMobileBuy = isAndroid || isIOS;
    final q = _computeQuote();
    setState(() {
      _busy = true;
      _error = null;
    });
    final r = await CastboxLicenseApi.createOrder(
      plan: isMobileBuy ? 'mobile' : (q['plan'] ?? 'custom').toString(),
      durationDays: isMobileBuy ? 30 : _asInt(q['duration_days'], 30),
      maxDevices: isMobileBuy ? 1 : _asInt(q['max_devices'], 1),
      maxSessions: isMobileBuy ? 1 : _asInt(q['max_sessions'], 1),
      contact: _contact.text.trim(),
      hwid: widget.hwid,
    );
    if (!mounted) return;
    setState(() {
      _busy = false;
      final orderCode = (r.data['order_code'] ?? '').toString().trim();
      if (r.ok && orderCode.isNotEmpty) {
        _order = r;
      } else {
        _error = r.ok
            ? 'Сервер не вернул код заказа. Попробуйте позже.'
            : cbxErrorText(r);
      }
    });
  }

  Future<void> _check() async {
    final code = (_order?.data['order_code'] ?? '').toString();
    if (code.isEmpty) return;
    setState(() => _busy = true);
    final r = await CastboxLicenseApi.orderStatus(code);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _orderStatus = r;
    });
  }

  String _orderStatusText(CbxResult r) {
    if (!r.ok) return cbxErrorText(r);
    switch ((r.data['status'] ?? '').toString()) {
      case 'pending':
        return 'Ожидает подтверждения оплаты.';
      case 'approved':
        final p = (r.data['key_prefix'] ?? '').toString();
        return 'Оплата подтверждена. Ключ отправлен вам администратором${p.isNotEmpty ? ' (начало ключа: $p)' : ''}. Введите его в окне активации.';
      case 'rejected':
        return 'Заявка отклонена.';
      case 'expired':
        return 'Заявка просрочена. Создайте новую.';
    }
    return (r.data['status'] ?? '').toString();
  }

  Widget _copyLine(String label, String value) => Row(children: [
        Expanded(
            child: SelectableText('$label: $value',
                style: const TextStyle(fontWeight: FontWeight.w600))),
        IconButton(
          icon: const Icon(Icons.copy_rounded, size: 16),
          onPressed: () {
            Clipboard.setData(ClipboardData(text: value));
            showToast(translate('Copied'));
          },
        ),
      ]);

  @override
  Widget build(BuildContext context) {
    final body = <Widget>[];
    final order = _order;
    if (order != null) {
      final d = order.data;
      final links = d['links'] is Map ? d['links'] as Map : const {};
      final details = (d['payment_details'] ?? '').toString();
      body.addAll([
        _copyLine('Код заказа', (d['order_code'] ?? '').toString()),
        Text('Сумма: ${d['amount']} ${d['currency'] ?? ''}'),
        if (details.isNotEmpty) ...[
          const SizedBox(height: 8),
          const Text('Реквизиты для оплаты:',
              style: TextStyle(fontWeight: FontWeight.w700)),
          SelectableText(details),
          TextButton.icon(
            icon: const Icon(Icons.copy_rounded, size: 14),
            label: const Text('Копировать реквизиты'),
            onPressed: () {
              Clipboard.setData(ClipboardData(text: details));
              showToast(translate('Copied'));
            },
          ),
        ],
        const SizedBox(height: 6),
        const Text(
            'Оплатите и отправьте код заказа администратору в мессенджере:'),
        Wrap(spacing: 8, children: [
          if ((links['telegram'] ?? '').toString().isNotEmpty)
            OutlinedButton.icon(
                icon: const Icon(Icons.send_rounded, size: 15),
                label: const Text('Telegram'),
                onPressed: () => launchUrlString(links['telegram'].toString(),
                    mode: LaunchMode.externalApplication)),
          if ((links['whatsapp'] ?? '').toString().isNotEmpty)
            OutlinedButton.icon(
                icon: const Icon(Icons.chat_rounded, size: 15),
                label: const Text('WhatsApp'),
                onPressed: () => launchUrlString(links['whatsapp'].toString(),
                    mode: LaunchMode.externalApplication)),
        ]),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          icon: const Icon(Icons.refresh_rounded, size: 15),
          label: const Text('Проверить статус заказа'),
          onPressed: _busy ? null : _check,
        ),
        if (_orderStatus != null)
          Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(_orderStatusText(_orderStatus!))),
      ]);
    } else if (_cfg == null) {
      body.add(const Center(child: CircularProgressIndicator()));
    } else if (!_cfg!.ok) {
      body.add(Text(cbxErrorText(_cfg!)));
      body.add(TextButton(onPressed: _loadCfg, child: const Text('Повторить')));
    } else if (isAndroid || isIOS) {
      final allTariffs = (_cfg!.data['tariffs'] is List)
          ? (_cfg!.data['tariffs'] as List).whereType<Map>().toList()
          : <Map>[];
      final mobileTariff = allTariffs.firstWhere(
        (t) =>
            (t['plan'] ?? '').toString().toLowerCase() == 'mobile' ||
            t['mobile_only'] == true,
        orElse: () => const {
          'plan': 'mobile',
          'label': 'Смартфон',
          'amount': 1000,
          'duration_days': 30,
          'max_devices': 1,
          'max_sessions': 1,
        },
      );
      final cur = (_cfg!.data['currency'] ?? 'KZT').toString();
      final mAmt = _asInt(mobileTariff['amount'], 1000);
      final mDays = _asInt(mobileTariff['duration_days'], 30);
      body.add(Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          color: Theme.of(context).colorScheme.primary.withOpacity(0.08),
          border: Border.all(
              color: Theme.of(context).colorScheme.primary.withOpacity(0.28)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text('Тариф «Смартфон»',
                    style:
                        TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                Text('$mAmt $cur',
                    style: const TextStyle(
                        fontSize: 16, fontWeight: FontWeight.w800)),
              ],
            ),
            const SizedBox(height: 6),
            Text('Срок: $mDays дн. · 1 смартфон · 1 сессия (только смартфон)',
                style: const TextStyle(fontSize: 12)),
            const SizedBox(height: 4),
            const Text(
              'Если у вас уже есть лицензия на ПК — привяжите телефон по QR бесплатно.',
              style: TextStyle(fontSize: 11.5),
            ),
          ],
        ),
      ));
      body.add(const SizedBox(height: 10));
      body.add(TextField(
        controller: _contact,
        decoration: const InputDecoration(
          labelText: 'Ваш контакт (Telegram / WhatsApp / телефон)',
          border: OutlineInputBorder(),
        ),
      ));
    } else {
      final tariffs = (_cfg!.data['tariffs'] is List)
          ? (_cfg!.data['tariffs'] as List)
              .whereType<Map>()
              .where((t) =>
                  (t['plan'] ?? '').toString().toLowerCase() != 'mobile' &&
                  t['mobile_only'] != true)
              .toList()
          : <Map>[];
      final cur = (_cfg!.data['currency'] ?? 'KZT').toString();
      final cp = _customPricing();
      final minDev = _asInt(cp['min_devices'], 1);
      final maxDev = _asInt(cp['max_devices'], 20);
      final minDays = _asInt(cp['min_days'], 7);
      final maxDays = _asInt(cp['max_days'], 365);
      final minSes = _asInt(cp['min_sessions'], 1);
      final maxSes = _asInt(cp['max_sessions'], 10);
      final q = _computeQuote();
      final volPct = _asInt(q['volume_discount_pct'], 0);
      final durPct = _asInt(q['duration_discount_pct'], 0);

      if (tariffs.isNotEmpty) {
        body.add(Wrap(
          spacing: 6,
          runSpacing: 6,
          children: tariffs.map((t) {
            final label = (t['label'] ?? t['plan'] ?? '').toString();
            final tDev = _asInt(t['max_devices'], 1);
            final tDays = _asInt(t['duration_days'], 30);
            final tSes = _asInt(t['max_sessions'], 1);
            final selected =
                _devices == tDev && _days == tDays && _sessions == tSes;
            return ChoiceChip(
              label: Text(label, style: const TextStyle(fontSize: 12)),
              selected: selected,
              onSelected: (_) => setState(() {
                _devices = tDev;
                _days = tDays;
                _sessions = tSes;
              }),
            );
          }).toList(),
        ));
        body.add(const SizedBox(height: 10));
      }

      Widget sliderHeader(String title, String val) => Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(title, style: const TextStyle(fontSize: 12.5)),
              Text(val,
                  style: const TextStyle(
                      fontSize: 13, fontWeight: FontWeight.w700)),
            ],
          );

      body.addAll([
        sliderHeader('Количество ПК (ключей)', '$_devices ПК'),
        Slider(
          value: _devices.clamp(minDev, maxDev).toDouble(),
          min: minDev.toDouble(),
          max: maxDev.toDouble(),
          divisions: (maxDev - minDev).clamp(1, 100),
          label: '$_devices ПК',
          onChanged: (v) => setState(() => _devices = v.round()),
        ),
        sliderHeader('Срок действия', '$_days дн.'),
        Slider(
          value: _days.clamp(minDays, maxDays).toDouble(),
          min: minDays.toDouble(),
          max: maxDays.toDouble(),
          label: '$_days дн.',
          onChanged: (v) => setState(() => _days = v.round()),
        ),
        Wrap(
          spacing: 6,
          runSpacing: 4,
          children: const [
            [7, '7 дн.'],
            [30, '30 дн.'],
            [90, '90 дн. −10%'],
            [180, '180 дн. −15%'],
            [365, '365 дн. −25%'],
          ].map((item) {
            final dVal = item[0] as int;
            final dLbl = item[1] as String;
            return ChoiceChip(
              label: Text(dLbl, style: const TextStyle(fontSize: 11)),
              selected: _days == dVal,
              onSelected: (_) => setState(() => _days = dVal),
            );
          }).toList(),
        ),
        const SizedBox(height: 8),
        sliderHeader('Одновременных сессий на ключ', '$_sessions сес.'),
        Slider(
          value: _sessions.clamp(minSes, maxSes).toDouble(),
          min: minSes.toDouble(),
          max: maxSes.toDouble(),
          divisions: (maxSes - minSes).clamp(1, 50),
          label: '$_sessions сес.',
          onChanged: (v) => setState(() => _sessions = v.round()),
        ),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            color: Theme.of(context).colorScheme.primary.withOpacity(0.08),
            border: Border.all(
                color: Theme.of(context).colorScheme.primary.withOpacity(0.25)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Text(
                      '${q['label']} · $_devices ПК · $_sessions сес. · $_days дн.',
                      style: const TextStyle(
                          fontSize: 12, fontWeight: FontWeight.w600),
                    ),
                  ),
                  Text(
                    '${q['amount']} $cur',
                    style: const TextStyle(
                        fontSize: 16, fontWeight: FontWeight.w800),
                  ),
                ],
              ),
              if (volPct > 0 || durPct > 0) ...[
                const SizedBox(height: 4),
                Wrap(
                  spacing: 6,
                  children: [
                    if (volPct > 0)
                      Text('Скидка за ПК −$volPct%',
                          style: const TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: Color(0xFF10B981))),
                    if (durPct > 0)
                      Text('Скидка за срок −$durPct%',
                          style: const TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: Color(0xFF10B981))),
                  ],
                ),
              ],
              const SizedBox(height: 2),
              Text(
                'Отдельных ключей: $_devices шт. (1 ключ = 1 ПК + PDF)',
                style: TextStyle(
                    fontSize: 11, color: Theme.of(context).hintColor),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _contact,
          decoration: const InputDecoration(
              labelText: 'Ваш контакт (Telegram / WhatsApp / телефон)'),
        ),
      ]);
      if (_error != null) {
        body.add(Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(_error!,
                style: const TextStyle(color: Color(0xFFDC2626)))));
      }
    }
    return AlertDialog(
      title: const Text('Купить ключ'),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: body),
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(translate('Close'))),
        if (order == null && (_cfg?.ok ?? false))
          ElevatedButton(
              onPressed: _busy ? null : _create,
              child: const Text('Создать заказ')),
      ],
    );
  }
}
