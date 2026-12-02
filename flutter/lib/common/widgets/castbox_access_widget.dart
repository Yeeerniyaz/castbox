import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/formatter/id_formatter.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:get/get.dart';
import 'package:url_launcher/url_launcher_string.dart';

class CastboxAccessController extends GetxController {
  final status = <String, dynamic>{}.obs;
  final loading = false.obs;
  final nowSec = (DateTime.now().millisecondsSinceEpoch ~/ 1000).obs;

  Timer? _tickTimer;
  Timer? _syncTimer;
  bool _started = false;

  @override
  void onInit() {
    super.onInit();
    ensureStarted();
  }

  void ensureStarted() {
    if (_started) return;
    _started = true;
    refreshStatus(force: false);
    _tickTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      nowSec.value = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    });
    _syncTimer = Timer.periodic(const Duration(seconds: 45), (_) {
      refreshStatus(force: false);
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
        }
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
      if (s.isEmpty) return const SizedBox.shrink();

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

      return Padding(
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
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(size * 0.30),
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF7C5CFF), Color(0xFF4F46E5), Color(0xFF0ED3A5)],
        ),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF7C5CFF).withOpacity(0.35),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Center(
        child: Icon(
          Icons.cast_connected_rounded,
          color: Colors.white,
          size: size * 0.56,
        ),
      ),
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
