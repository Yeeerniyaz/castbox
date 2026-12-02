import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/widgets/popup_menu.dart';
import 'package:flutter_hbb/models/peer_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:get/get.dart';
import 'package:url_launcher/url_launcher_string.dart';
import 'package:window_manager/window_manager.dart';

import '../../common.dart';
import '../../common/formatter/id_formatter.dart';
import '../../common/widgets/autocomplete.dart';
import '../../common/widgets/peer_tab_page.dart';
import '../../desktop/widgets/material_mod_popup_menu.dart' as mod_menu;
import '../../models/platform_model.dart';

class OnlineStatusWidget extends StatefulWidget {
  const OnlineStatusWidget({
    Key? key,
    this.onSvcStatusChanged,
    this.compactPill = false,
  }) : super(key: key);

  final VoidCallback? onSvcStatusChanged;
  final bool compactPill;

  @override
  State<OnlineStatusWidget> createState() => _OnlineStatusWidgetState();
}

class _OnlineStatusWidgetState extends State<OnlineStatusWidget> {
  final _svcStopped = Get.find<RxBool>(tag: 'stop-service');
  final _svcIsUsingPublicServer = true.obs;
  Timer? _updateTimer;

  double get em => 13.0;

  void onUsePublicServerGuide() {
    const url = "https://castbox.yeee.kz/#about";
    canLaunchUrlString(url).then((can) {
      if (can) {
        launchUrlString(url);
      }
    });
  }

  @override
  void initState() {
    super.initState();
    _updateTimer = periodic_immediate(const Duration(seconds: 1), () async {
      updateStatus();
    });
  }

  @override
  void dispose() {
    _updateTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Obx(() {
      widget.onSvcStatusChanged?.call();
      final stopped = _svcStopped.value;
      final status = stateGlobal.svcStatus.value;

      late Color dotColor;
      late String label;
      if (stopped) {
        dotColor = kColorWarn;
        label = translate("Service is not running");
      } else if (status == SvcStatus.connecting) {
        dotColor = kColorWarn;
        label = translate("connecting_status");
      } else if (status == SvcStatus.ready) {
        dotColor = const Color(0xFF10B981);
        label = 'Сеть Castbox активна';
      } else {
        dotColor = const Color(0xFFEF4444);
        label = translate("not_ready_status");
      }

      if (widget.compactPill) {
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(
            color: dotColor.withOpacity(isDark ? 0.12 : 0.09),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: dotColor.withOpacity(isDark ? 0.34 : 0.25),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                height: 8,
                width: 8,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: dotColor,
                  boxShadow: [
                    BoxShadow(
                      color: dotColor.withOpacity(0.55),
                      blurRadius: 6,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 7),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: isDark
                      ? Colors.white.withOpacity(0.92)
                      : const Color(0xFF1E293B),
                ),
              ),
              if (stopped) ...[
                const SizedBox(width: 8),
                InkWell(
                  onTap: () async => await start_service(true),
                  child: Text(
                    translate("Start service"),
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: MyTheme.accent,
                      decoration: TextDecoration.underline,
                    ),
                  ),
                ),
              ],
            ],
          ),
        );
      }

      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Row(
          children: [
            Container(
              height: 8,
              width: 8,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: dotColor,
              ),
            ),
            const SizedBox(width: 8),
            Flexible(
              child: Text(label, style: TextStyle(fontSize: em)),
            ),
            if (stopped) ...[
              const SizedBox(width: 8),
              InkWell(
                onTap: () async => await start_service(true),
                child: Text(
                  translate("Start service"),
                  style: TextStyle(
                    decoration: TextDecoration.underline,
                    fontSize: em,
                    color: MyTheme.accent,
                  ),
                ),
              ),
            ],
          ],
        ),
      );
    });
  }

  updateStatus() async {
    final status =
        jsonDecode(await bind.mainGetConnectStatus()) as Map<String, dynamic>;
    final statusNum = status['status_num'] as int;
    if (statusNum == 0) {
      stateGlobal.svcStatus.value = SvcStatus.connecting;
    } else if (statusNum == -1) {
      stateGlobal.svcStatus.value = SvcStatus.notReady;
    } else if (statusNum == 1) {
      stateGlobal.svcStatus.value = SvcStatus.ready;
    } else {
      stateGlobal.svcStatus.value = SvcStatus.notReady;
    }
    _svcIsUsingPublicServer.value = await bind.mainIsUsingPublicServer();
    try {
      stateGlobal.videoConnCount.value = status['video_conn_count'] as int;
    } catch (_) {}
  }
}

class ConnectionPage extends StatefulWidget {
  final bool launchpadOnly;
  const ConnectionPage({Key? key, this.launchpadOnly = false})
      : super(key: key);

  @override
  State<ConnectionPage> createState() => _ConnectionPageState();
}

class _ConnectionPageState extends State<ConnectionPage>
    with SingleTickerProviderStateMixin, WindowListener {
  final _idController = IDTextEditingController();
  final RxBool _idInputFocused = false.obs;
  final RxBool _hasText = false.obs;
  final FocusNode _idFocusNode = FocusNode();
  final TextEditingController _idEditingController = TextEditingController();

  bool isWindowMinimized = false;
  final AllPeersLoader _allPeersLoader = AllPeersLoader();
  Iterable<Peer> _autocompleteOpts = [];
  final _menuOpen = false.obs;

  @override
  void initState() {
    super.initState();
    _allPeersLoader.init(setState);
    _idFocusNode.addListener(onFocusChanged);
    _idController.addListener(() {
      _hasText.value = _idController.text.trim().isNotEmpty;
    });
    if (_idController.text.isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        final lastRemoteId = await bind.mainGetLastRemoteId();
        if (lastRemoteId != _idController.id) {
          setState(() {
            _idController.id = lastRemoteId;
            _hasText.value = _idController.text.trim().isNotEmpty;
          });
        }
      });
    }
    Get.put<TextEditingController>(_idEditingController);
    Get.put<IDTextEditingController>(_idController);
    windowManager.addListener(this);
  }

  @override
  void dispose() {
    _idController.dispose();
    windowManager.removeListener(this);
    _allPeersLoader.clear();
    _idFocusNode.removeListener(onFocusChanged);
    _idFocusNode.dispose();
    _idEditingController.dispose();
    if (Get.isRegistered<IDTextEditingController>()) {
      Get.delete<IDTextEditingController>();
    }
    if (Get.isRegistered<TextEditingController>()) {
      Get.delete<TextEditingController>();
    }
    super.dispose();
  }

  @override
  void onWindowEvent(String eventName) {
    super.onWindowEvent(eventName);
    if (eventName == 'minimize') {
      isWindowMinimized = true;
    } else if (eventName == 'maximize' || eventName == 'restore') {
      if (isWindowMinimized && isWindows) {
        Get.forceAppUpdate();
      }
      isWindowMinimized = false;
    }
  }

  @override
  void onWindowEnterFullScreen() {
    stateGlobal.resizeEdgeSize.value = 0;
  }

  @override
  void onWindowLeaveFullScreen() {
    stateGlobal.resizeEdgeSize.value = stateGlobal.isMaximized.isTrue
        ? kMaximizeEdgeSize
        : windowResizeEdgeSize;
  }

  @override
  void onWindowClose() {
    super.onWindowClose();
    bind.mainOnMainWindowClose();
  }

  void onFocusChanged() {
    _idInputFocused.value = _idFocusNode.hasFocus;
    if (_idFocusNode.hasFocus) {
      if (_allPeersLoader.needLoad) {
        _allPeersLoader.getAllPeers();
      }
      final textLength = _idEditingController.value.text.length;
      _idEditingController.selection =
          TextSelection(baseOffset: 0, extentOffset: textLength);
    }
  }

  void onConnect({
    bool isFileTransfer = false,
    bool isViewCamera = false,
    bool isTerminal = false,
    bool isTcpTunneling = false,
  }) {
    final id = _idController.id.trim();
    connect(
      context,
      id,
      isFileTransfer: isFileTransfer,
      isViewCamera: isViewCamera,
      isTerminal: isTerminal,
      isTcpTunneling: isTcpTunneling,
    );
  }

  MenuEntrySubMenu<String> _requestApprovalMenu(BuildContext context) {
    MenuEntryButton<String> action(
      String title, {
      bool isFileTransfer = false,
      bool isViewCamera = false,
      bool isTerminal = false,
      bool isTcpTunneling = false,
    }) =>
        MenuEntryButton<String>(
          childBuilder: (style) => Text(translate(title), style: style),
          proc: () => connect(
            context,
            _idController.id,
            loginMethod: 'request-approval',
            isFileTransfer: isFileTransfer,
            isViewCamera: isViewCamera,
            isTerminal: isTerminal,
            isTcpTunneling: isTcpTunneling,
          ),
          padding: EdgeInsets.symmetric(horizontal: kDesktopMenuPadding.left),
          dismissOnClicked: true,
        );

    return MenuEntrySubMenu<String>(
      text: translate('Request approval'),
      dismissParentOnCanceled: true,
      padding: EdgeInsets.symmetric(horizontal: kDesktopMenuPadding.left),
      arrowScale: MenuConfig.iconScale,
      entries: [
        action('Connect'),
        action('Transfer file', isFileTransfer: true),
        action('View camera', isViewCamera: true),
        action('${translate('Terminal')} (beta)', isTerminal: true),
        if (isDesktop) action('TCP tunneling', isTcpTunneling: true),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.launchpadOnly) {
      return _buildLaunchpadCard(context);
    }
    final isOutgoingOnly = bind.isOutgoingOnly();
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
          child: _buildLaunchpadCard(context),
        ),
        const Expanded(
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: 16),
            child: PeerTabPage(),
          ),
        ),
        if (!isOutgoingOnly) const OnlineStatusWidget(),
      ],
    );
  }

  Widget _buildModeChip({
    required BuildContext context,
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    bool primary = false,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
          decoration: BoxDecoration(
            color: primary
                ? MyTheme.accent.withOpacity(isDark ? 0.18 : 0.11)
                : (isDark
                    ? const Color(0xFF182238)
                    : const Color(0xFFF1F4FC)),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: primary
                  ? MyTheme.accent.withOpacity(0.42)
                  : (isDark
                      ? const Color(0xFF263453)
                      : const Color(0xFFDCE3F4)),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 14.5,
                color: primary
                    ? MyTheme.accent
                    : (isDark
                        ? const Color(0xFF94A3B8)
                        : const Color(0xFF475569)),
              ),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: primary
                      ? (isDark ? const Color(0xFFC4B5FD) : MyTheme.accent)
                      : (isDark
                          ? const Color(0xFFCBD5E1)
                          : const Color(0xFF334155)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLaunchpadCard(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cardBg = isDark ? const Color(0xFF12192B) : Colors.white;
    final cardBorder =
        isDark ? const Color(0xFF24314F) : const Color(0xFFDCE3F4);
    final inputBg = isDark ? const Color(0xFF0C1220) : const Color(0xFFF5F7FD);

    return Container(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: cardBorder, width: 1),
        boxShadow: [
          BoxShadow(
            color: isDark
                ? Colors.black.withOpacity(0.28)
                : const Color(0xFF0F172A).withOpacity(0.05),
            blurRadius: 22,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                    decoration: BoxDecoration(
                      color: MyTheme.accent.withOpacity(isDark ? 0.16 : 0.10),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: const [
                        Icon(Icons.bolt_rounded,
                            size: 13, color: MyTheme.accent),
                        SizedBox(width: 4),
                        Text(
                          'УДАЛЁННЫЙ СЕАНС',
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 0.7,
                            color: MyTheme.accent,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Spacer(),
                  Text(
                    'Поиск по ID, имени и категории',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: isDark
                          ? const Color(0xFF64748B)
                          : const Color(0xFF64748B),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                'Подключиться к устройству',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                  color: isDark ? Colors.white : const Color(0xFF0F172A),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: Container(
                      height: 50,
                      decoration: BoxDecoration(
                        color: inputBg,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: isDark
                              ? const Color(0xFF283657)
                              : const Color(0xFFD5DDF2),
                          width: 1.2,
                        ),
                      ),
                      child: RawAutocomplete<Peer>(
                        optionsBuilder: (TextEditingValue textEditingValue) {
                          if (textEditingValue.text == '') {
                            _autocompleteOpts = const Iterable<Peer>.empty();
                          } else if (_allPeersLoader.peers.isEmpty &&
                              !_allPeersLoader.isPeersLoaded) {
                            Peer emptyPeer = Peer(
                              id: '',
                              username: '',
                              hostname: '',
                              alias: '',
                              platform: '',
                              tags: [],
                              hash: '',
                              password: '',
                              forceAlwaysRelay: false,
                              rdpPort: '',
                              rdpUsername: '',
                              loginName: '',
                              device_group_name: '',
                              note: '',
                            );
                            _autocompleteOpts = [emptyPeer];
                          } else {
                            String textWithoutSpaces =
                                textEditingValue.text.replaceAll(" ", "");
                            if (int.tryParse(textWithoutSpaces) != null) {
                              textEditingValue = TextEditingValue(
                                text: textWithoutSpaces,
                                selection: textEditingValue.selection,
                              );
                            }
                            final textToFind =
                                textEditingValue.text.toLowerCase();
                            _autocompleteOpts = _allPeersLoader.peers
                                .where((peer) =>
                                    peer.id
                                        .toLowerCase()
                                        .contains(textToFind) ||
                                    peer.username
                                        .toLowerCase()
                                        .contains(textToFind) ||
                                    peer.hostname
                                        .toLowerCase()
                                        .contains(textToFind) ||
                                    peer.alias
                                        .toLowerCase()
                                        .contains(textToFind) ||
                                    peer.category
                                        .toLowerCase()
                                        .contains(textToFind))
                                .toList();
                            _allPeersLoader.queryOnlines(_autocompleteOpts);
                          }
                          return _autocompleteOpts;
                        },
                        focusNode: _idFocusNode,
                        textEditingController: _idEditingController,
                        fieldViewBuilder: (
                          BuildContext context,
                          TextEditingController fieldTextEditingController,
                          FocusNode fieldFocusNode,
                          VoidCallback onFieldSubmitted,
                        ) {
                          updateTextAndPreserveSelection(
                              fieldTextEditingController, _idController.text);
                          return Obx(
                            () => Row(
                              children: [
                                const SizedBox(width: 14),
                                Icon(
                                  Icons.cast_rounded,
                                  size: 19,
                                  color: _idInputFocused.value
                                      ? MyTheme.accent
                                      : const Color(0xFF64748B),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: TextField(
                                    autocorrect: false,
                                    enableSuggestions: false,
                                    keyboardType: TextInputType.visiblePassword,
                                    focusNode: fieldFocusNode,
                                    style: TextStyle(
                                      fontFamily: 'WorkSans',
                                      fontSize: 20,
                                      fontWeight: FontWeight.w700,
                                      letterSpacing: 0.6,
                                      color: isDark
                                          ? Colors.white
                                          : const Color(0xFF0F172A),
                                    ),
                                    maxLines: 1,
                                    cursorColor: MyTheme.accent,
                                    decoration: InputDecoration(
                                      filled: false,
                                      border: InputBorder.none,
                                      enabledBorder: InputBorder.none,
                                      focusedBorder: InputBorder.none,
                                      counterText: '',
                                      isDense: true,
                                      hintText: _idInputFocused.value
                                          ? null
                                          : 'Введите ID (напр. 123 456 789)',
                                      hintStyle: TextStyle(
                                        fontSize: 15,
                                        fontWeight: FontWeight.w500,
                                        letterSpacing: 0,
                                        color: isDark
                                            ? const Color(0xFF64748B)
                                            : const Color(0xFF94A3B8),
                                      ),
                                      contentPadding:
                                          const EdgeInsets.symmetric(
                                              vertical: 12),
                                    ),
                                    controller: fieldTextEditingController,
                                    inputFormatters: [IDTextInputFormatter()],
                                    onChanged: (v) {
                                      _idController.id = v;
                                      _hasText.value = v.trim().isNotEmpty;
                                    },
                                    onSubmitted: (_) => onConnect(),
                                  ).workaroundFreezeLinuxMint(),
                                ),
                                if (_hasText.value)
                                  IconButton(
                                    splashRadius: 16,
                                    icon: const Icon(Icons.close_rounded,
                                        size: 17),
                                    color: const Color(0xFF64748B),
                                    tooltip: translate('Clear'),
                                    onPressed: () {
                                      setState(() {
                                        _idController.clear();
                                        fieldTextEditingController.clear();
                                        _hasText.value = false;
                                      });
                                    },
                                  ),
                              ],
                            ),
                          );
                        },
                        onSelected: (option) {
                          setState(() {
                            _idController.id = option.id;
                            _hasText.value = option.id.trim().isNotEmpty;
                            FocusScope.of(context).unfocus();
                          });
                        },
                        optionsViewBuilder: (
                          BuildContext context,
                          AutocompleteOnSelected<Peer> onSelected,
                          Iterable<Peer> options,
                        ) {
                          options = _autocompleteOpts;
                          double maxHeight = (options.length * 52.0)
                              .clamp(52.0, 220.0)
                              .toDouble();
                          return Align(
                            alignment: Alignment.topLeft,
                            child: Container(
                              margin: const EdgeInsets.only(top: 6),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(14),
                                boxShadow: [
                                  BoxShadow(
                                    color: Colors.black.withOpacity(0.35),
                                    blurRadius: 16,
                                    offset: const Offset(0, 6),
                                  ),
                                ],
                              ),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(14),
                                child: Material(
                                  color: isDark
                                      ? const Color(0xFF161F36)
                                      : Colors.white,
                                  child: ConstrainedBox(
                                    constraints: BoxConstraints(
                                      maxHeight: maxHeight,
                                      maxWidth: 420,
                                    ),
                                    child: _allPeersLoader.peers.isEmpty &&
                                            !_allPeersLoader.isPeersLoaded
                                        ? const SizedBox(
                                            height: 76,
                                            child: Center(
                                              child: CircularProgressIndicator(
                                                strokeWidth: 2,
                                              ),
                                            ),
                                          )
                                        : ListView(
                                            padding: const EdgeInsets.symmetric(
                                                vertical: 6),
                                            children: options
                                                .map((peer) =>
                                                    AutocompletePeerTile(
                                                      onSelect: () =>
                                                          onSelected(peer),
                                                      peer: peer,
                                                    ))
                                                .toList(),
                                          ),
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Container(
                    height: 50,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(14),
                      gradient: const LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [Color(0xFF8B6EFF), Color(0xFF5B3DF5)],
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: const Color(0xFF7C5CFF).withOpacity(0.36),
                          blurRadius: 14,
                          offset: const Offset(0, 5),
                        ),
                      ],
                    ),
                    child: Material(
                      color: Colors.transparent,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(14),
                        onTap: () => onConnect(),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 20),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                translate("Connect"),
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 14.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const SizedBox(width: 7),
                              const Icon(
                                Icons.arrow_forward_rounded,
                                size: 18,
                                color: Colors.white,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 7,
            runSpacing: 7,
            children: [
              _buildModeChip(
                context: context,
                icon: Icons.desktop_windows_rounded,
                label: 'Экран',
                primary: true,
                onTap: () => onConnect(),
              ),
              _buildModeChip(
                context: context,
                icon: Icons.folder_copy_rounded,
                label: 'Файлы',
                onTap: () => onConnect(isFileTransfer: true),
              ),
              _buildModeChip(
                context: context,
                icon: Icons.videocam_rounded,
                label: 'Камера',
                onTap: () => onConnect(isViewCamera: true),
              ),
              _buildModeChip(
                context: context,
                icon: Icons.terminal_rounded,
                label: 'Терминал',
                onTap: () => onConnect(isTerminal: true),
              ),
              if (isDesktop)
                _buildModeChip(
                  context: context,
                  icon: Icons.hub_rounded,
                  label: 'TCP-туннель',
                  onTap: () => onConnect(isTcpTunneling: true),
                ),
              Builder(
                builder: (btnCtx) {
                  Offset tapPos = Offset.zero;
                  return GestureDetector(
                    onTapDown: (e) => tapPos = e.globalPosition,
                    child: _buildModeChip(
                      context: context,
                      icon: Icons.verified_user_outlined,
                      label: 'По запросу',
                      onTap: () async {
                        _menuOpen.value = true;
                        await mod_menu
                            .showMenu(
                          context: btnCtx,
                          position: RelativeRect.fromLTRB(
                              tapPos.dx, tapPos.dy, tapPos.dx, tapPos.dy),
                          items: [_requestApprovalMenu(btnCtx)]
                              .map((e) => e.build(
                                    btnCtx,
                                    const MenuConfig(
                                      commonColor:
                                          CustomPopupMenuTheme.commonColor,
                                      height: CustomPopupMenuTheme.height,
                                      dividerHeight:
                                          CustomPopupMenuTheme.dividerHeight,
                                    ),
                                  ))
                              .expand((i) => i)
                              .toList(),
                          elevation: 8,
                        )
                            .then((_) {
                          _menuOpen.value = false;
                        });
                      },
                    ),
                  );
                },
              ),
            ],
          ),
        ],
      ),
    );
  }
}
