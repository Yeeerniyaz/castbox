import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/castbox_license_api.dart';
import 'package:flutter_hbb/common/castbox_mesh.dart';
import 'package:flutter_hbb/common/formatter/id_formatter.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:get/get.dart';
import 'package:package_info_plus/package_info_plus.dart';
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
      'download_url': url.isNotEmpty ? url : 'https://castbox.yeee.kz/#download',
      'changelog': changelog,
    };
    _maybeShowForcedUpdateDialog();
  }

  String get latestVersion => (appUpdate['latest_version'] ?? '').toString().trim();
  String get minVersion => (appUpdate['min_version'] ?? '').toString().trim();
  String get downloadUrl =>
      (appUpdate['download_url'] ?? 'https://castbox.yeee.kz/#download').toString().trim();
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
                const Expanded(
                  child: Text(
                    'Требуется обновление CastBox',
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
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
                label: const Text('Скачать обновление'),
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

  Future<void> refreshStatus({bool force = false}) async {
    if (loading.value && force) return;
    if (force) loading.value = true;
    try {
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
                      'Доступна версия $latest',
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
                child: const Text(
                  'Обновить',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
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
      final banned = s['banned'] == true;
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
        headline = 'Смартфон · без ограничений';
        subtitle = 'Подключение к активным ПК';
      } else if (banned) {
        tint = const Color(0xFFDC2626);
        icon = Icons.lock_clock_rounded;
        headline = blockKind == 'manual_ban'
            ? 'Доступ ограничен'
            : 'Пробный период истёк';
        subtitle = 'Нажмите для продления';
      } else if (mode == 'unlimited') {
        tint = const Color(0xFF059669);
        icon = Icons.verified_rounded;
        headline = 'Услуга: Безлимит ∞';
        subtitle = 'Срок действия не ограничен';
      } else if (mode == 'trial' || mode == 'paid') {
        tint = MyTheme.accent;
        icon = Icons.schedule_rounded;
        final leftStr = remSec != null ? ctrl.formatRemainingRu(remSec) : '';
        final prefix = mode == 'trial' ? 'Пробный' : 'Доступ';
        headline = leftStr.isNotEmpty
            ? '$prefix: $leftStr'
            : '$prefix активен';
        subtitle = untilLocal.isNotEmpty ? 'До $untilLocal' : 'Активно';
      } else {
        tint = MyTheme.accent;
        icon = Icons.verified_user_outlined;
        headline = 'Статус услуги Castbox';
        subtitle = 'Нажмите для проверки';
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
      title: Row(
        children: [
          Icon(Icons.verified_user_rounded, color: MyTheme.accent),
          const SizedBox(width: 9),
          const Expanded(
            child: Text(
              'Доступ к услуге Castbox',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 390,
        child: Obx(() {
          ctrl.nowSec.value;
          final s = ctrl.status;
          final isMobileDev = s['is_mobile'] == true;
          final banned = s['banned'] == true;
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
                ? 'Исходящий доступ заблокирован'
                : 'Пробный период / срок завершён';
            badgeColor = const Color(0xFFDC2626);
          } else if (mode == 'unlimited') {
            modeLabel = 'Безлимитный доступ ∞';
            badgeColor = const Color(0xFF059669);
          } else if (mode == 'paid') {
            modeLabel = 'Оплаченный доступ';
            badgeColor = const Color(0xFF059669);
          } else {
            modeLabel = 'Пробный период (по умолчанию)';
            badgeColor = MyTheme.accent;
          }

          Widget infoRow(String label, String value, {bool copyable = false}) {
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(label,
                            style: TextStyle(
                                fontSize: 11.5,
                                color: Theme.of(ctx).hintColor)),
                        SelectableText(
                          value.isNotEmpty ? value : '—',
                          style: const TextStyle(
                              fontSize: 13.5, fontWeight: FontWeight.w600),
                        ),
                      ],
                    ),
                  ),
                  if (copyable && value.isNotEmpty)
                    IconButton(
                      icon: const Icon(Icons.copy_rounded, size: 17),
                      tooltip: translate('Copy'),
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: value));
                        showToast(translate('Copied'));
                      },
                    ),
                ],
              ),
            );
          }

          return SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: badgeColor.withOpacity(0.10),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: badgeColor.withOpacity(0.30)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        modeLabel,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w800,
                          color: badgeColor,
                        ),
                      ),
                      if (!isMobileDev &&
                          !banned &&
                          mode != 'unlimited' &&
                          remSec != null) ...[
                        const SizedBox(height: 5),
                        Text(
                          'Осталось: ${ctrl.formatRemainingRu(remSec)}',
                          style: const TextStyle(
                              fontSize: 14.5, fontWeight: FontWeight.w700),
                        ),
                      ],
                      if (!isMobileDev &&
                          mode != 'unlimited' &&
                          untilLocal.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text('Действует до: $untilLocal',
                            style: TextStyle(
                                fontSize: 12.5,
                                color: Theme.of(ctx).hintColor)),
                      ],
                      if (banned && reason.isNotEmpty) ...[
                        const SizedBox(height: 5),
                        Text(reason, style: const TextStyle(fontSize: 12.5)),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                if (id.isNotEmpty)
                  infoRow('Ваш Castbox ID', formatID(id), copyable: true),
                if (hwid.isNotEmpty)
                  infoRow('Код устройства (HWID)', hwid, copyable: true),
                const Divider(height: 18),
                CastboxSubscriptionCard(hwid: hwid),
                const Divider(height: 18),
                Text(
                  'Продление и связь с администратором:',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: Theme.of(ctx).hintColor,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (tg.isNotEmpty)
                      OutlinedButton.icon(
                        icon: const Icon(Icons.send_rounded, size: 16),
                        label: Text('Telegram $tg'),
                        onPressed: () {
                          final h = tg.replaceFirst('@', '').trim();
                          launchUrlString('https://t.me/$h');
                        },
                      ),
                    if (phone.isNotEmpty)
                      OutlinedButton.icon(
                        icon: const Icon(Icons.phone_rounded, size: 16),
                        label: Text(phone),
                        onPressed: () {
                          launchUrlString(wa);
                        },
                      ),
                  ],
                ),
                if (ctrl.loading.value)
                  const Padding(
                    padding: EdgeInsets.only(top: 12),
                    child: LinearProgressIndicator(minHeight: 2),
                  ),
              ],
            ),
          );
        }),
      ),
      actions: [
        TextButton.icon(
          icon: const Icon(Icons.refresh_rounded, size: 18),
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
      final banned = s['banned'] == true;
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
    case 'trial':
      return 'Пробный период';
    case 'expired':
      return 'Истекла';
    case 'banned':
      return 'Заблокирован';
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
  const CastboxSubscriptionCard({Key? key, required this.hwid})
      : super(key: key);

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

  Widget _row(String l, String v, {bool copy = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(children: [
        SizedBox(
            width: 120,
            child: Text(l,
                style: TextStyle(
                    fontSize: 11.5, color: Theme.of(context).hintColor))),
        Expanded(
            child: SelectableText(v.isEmpty ? '—' : v,
                style: const TextStyle(
                    fontSize: 12.5, fontWeight: FontWeight.w600))),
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
    final status = (d['status'] ?? '').toString();
    final children = <Widget>[
      Row(children: [
        const Icon(Icons.workspace_premium_rounded, size: 18),
        const SizedBox(width: 6),
        const Expanded(
            child: Text('Подписка',
                style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800))),
        if (_loading)
          const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2))
        else
          InkWell(
              onTap: _load,
              child: const Icon(Icons.refresh_rounded, size: 17)),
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
      children.add(_row('Статус', _cbxStatusRu(status)));
      if (lic != null) {
        children.addAll([
          _row('Тариф', (lic['plan'] ?? '').toString()),
          _row('Ключ', (lic['key_masked'] ?? lic['key_prefix'] ?? '').toString()),
          _row('Действует до', _cbxDate(lic['expires_at'])),
          _row('Устройств', (lic['max_devices'] ?? '—').toString()),
          _row('Сессий одновременно', (lic['max_sessions'] ?? '—').toString()),
          _row('Сессий сейчас', (d['sessions_active'] ?? 0).toString()),
        ]);
      } else if (status == 'trial' && d['trial'] is Map) {
        children.add(_row('Пробный до',
            _cbxDate((d['trial'] as Map)['access_until'])));
      }
      if (status == 'banned' && (d['reason'] ?? '').toString().isNotEmpty) {
        children.add(_row('Причина', d['reason'].toString()));
      }
    }
    if (widget.hwid.isNotEmpty) {
      children.add(_row('HWID', widget.hwid, copy: true));
    }
    children.add(const SizedBox(height: 8));
    children.add(Wrap(spacing: 8, runSpacing: 6, children: [
      ElevatedButton.icon(
        icon: const Icon(Icons.vpn_key_rounded, size: 16),
        label: Text(status == 'active' ? 'Продлить ключом' : 'Ввести ключ'),
        onPressed: widget.hwid.isEmpty
            ? null
            : () async {
                await showCastboxActivationDialog(context, widget.hwid);
                _load();
                getCastboxAccessController().refreshStatus(force: true);
              },
      ),
      OutlinedButton.icon(
        icon: const Icon(Icons.shopping_cart_rounded, size: 16),
        label: const Text('Купить ключ'),
        onPressed: () => showCastboxBuyDialog(context, widget.hwid),
      ),
    ]));
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Theme.of(context).dividerColor),
      ),
      child: Column(
          crossAxisAlignment: CrossAxisAlignment.start, children: children),
    );
  }
}

String _cbxDeviceName() {
  try {
    return 'Castbox ${isAndroid ? 'Android' : isWindows ? 'Windows' : 'Linux'}';
  } catch (_) {
    return 'Castbox';
  }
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
      return AlertDialog(
        title: const Text('Активация ключа'),
        content: SizedBox(
          width: 360,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
              controller: ctl,
              autofocus: true,
              enabled: !busy,
              inputFormatters: [_CbxKeyFormatter()],
              decoration: const InputDecoration(
                  labelText: 'Ключ', hintText: 'CBX-XXXX-XXXX-XXXX'),
              onChanged: (_) => setS(() {
                limit = null;
                error = null;
              }),
              onSubmitted: (_) => busy ? null : submit(rebind: false),
            ),
            if (error != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(error!,
                    style: const TextStyle(color: Color(0xFFDC2626))),
              ),
            if (info != null) Text(info!),
            if (lim != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(
                  lim.canRebind
                      ? 'Ключ привязан к другому устройству. Перенести подписку на это устройство? '
                          'Самое старое устройство будет отвязано.'
                          '${lim.data['rebinds_left'] != null ? '\nОсталось переносов: ${lim.data['rebinds_left']}.' : ''}'
                      : 'Ключ привязан к другому устройству, перенос сейчас недоступен.'
                          '${lim.nextRebindAt.isNotEmpty ? '\nСледующий перенос возможен: ${_cbxDate(lim.nextRebindAt)}.' : ''}',
                  style: const TextStyle(fontSize: 13),
                ),
              ),
            if (busy)
              const Padding(
                  padding: EdgeInsets.only(top: 10),
                  child: LinearProgressIndicator(minHeight: 2)),
          ]),
        ),
        actions: [
          TextButton(
              onPressed: busy ? null : () => Navigator.of(ctx).pop(),
              child: Text(translate('Cancel'))),
          if (lim != null && lim.canRebind)
            ElevatedButton(
                onPressed: busy ? null : () => submit(rebind: true),
                child: const Text('Перенести сюда'))
          else
            ElevatedButton(
                onPressed: busy ? null : () => submit(rebind: false),
                child: const Text('Активировать')),
        ],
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
  Map? _selected;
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

  Future<void> _loadCfg() async {
    final r = await CastboxLicenseApi.billingConfig();
    if (!mounted) return;
    setState(() => _cfg = r);
  }

  Future<void> _create() async {
    final t = _selected;
    if (t == null) {
      setState(() => _error = 'Выберите тариф');
      return;
    }
    if (_contact.text.trim().isEmpty) {
      setState(() => _error = 'Укажите контакт (Telegram/WhatsApp/телефон)');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final r = await CastboxLicenseApi.createOrder(
      plan: t['plan'].toString(),
      durationDays: (t['duration_days'] as num).toInt(),
      contact: _contact.text.trim(),
      hwid: widget.hwid,
    );
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (r.ok) {
        _order = r;
      } else {
        _error = cbxErrorText(r);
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
    } else {
      final tariffs = (_cfg!.data['tariffs'] is List)
          ? (_cfg!.data['tariffs'] as List).whereType<Map>().toList()
          : <Map>[];
      final cur = (_cfg!.data['currency'] ?? '').toString();
      if (tariffs.isEmpty) body.add(const Text('Тарифы пока недоступны.'));
      for (final t in tariffs) {
        final label = (t['label'] ?? '').toString();
        final sel = identical(_selected, t);
        body.add(ListTile(
          dense: true,
          selected: sel,
          leading: Icon(sel
              ? Icons.radio_button_checked
              : Icons.radio_button_unchecked),
          title: Text(label.isNotEmpty
              ? label
              : '${t['plan']} · ${t['duration_days']} дн.'),
          subtitle: Text(
              '${t['duration_days']} дн. · устройств: ${t['max_devices'] ?? 1} · сессий: ${t['max_sessions'] ?? 1}'),
          trailing: Text('${t['amount']} $cur',
              style: const TextStyle(fontWeight: FontWeight.w700)),
          onTap: () => setState(() => _selected = t),
        ));
      }
      if (tariffs.isNotEmpty) {
        body.add(TextField(
          controller: _contact,
          decoration: const InputDecoration(
              labelText: 'Ваш контакт (Telegram / WhatsApp / телефон)'),
        ));
      }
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
