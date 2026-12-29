import 'package:flutter/material.dart';

import '../../app.dart';
import '../../core/i18n/i18n.dart';
import '../../core/services/guest_session.dart';
import '../common/widgets.dart';
import '../home/home_screen.dart';
import '../models/models_screen.dart';
import '../senior/senior_home_screen.dart';
import '../settings/settings_screen.dart';
import '../storage/storage_screen.dart';
import '../updates/updates_screen.dart';

class AppShell extends StatefulWidget {
  const AppShell({super.key});

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  int _index = 0;
  static const List<String> _tabModules = ['home', 'models', 'updates', 'storage', 'settings'];

  GuestSessionController? _guest;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) AppScope.of(context).onModuleChanged('home');
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final guest = AppScope.of(context).guestSession;
    if (!identical(guest, _guest)) {
      _guest?.removeListener(_onGuestChanged);
      _guest = guest;
      _guest!.addListener(_onGuestChanged);
    }
  }

  @override
  void dispose() {
    _guest?.removeListener(_onGuestChanged);
    super.dispose();
  }

  /// When the guest session lock engages while a non-home tab is open,
  /// fall back to the home tab (the only shell tab a guest may use).
  void _onGuestChanged() {
    if (!mounted) return;
    if (_guest?.isActive == true && _index != 0) {
      setState(() => _index = 0);
      AppScope.of(context).onModuleChanged('home');
    }
    setState(() {});
  }

  void _select(int index) {
    if (index == _index) return;
    final guest = AppScope.of(context).guestSession;
    // Guest-mode enforcement point for shell tabs: while the guest
    // session lock is active, only the home tab (index 0) may be opened;
    // every other tab module is outside the guest allowlist.
    if (index != 0 && guest.isActive && !guest.canAccess(_tabModules[index])) {
      showAppSnack(context, context.tr('guest.locked_module'));
      return;
    }
    setState(() => _index = index);
    AppScope.of(context).onModuleChanged(_tabModules[index]);
  }

  Future<void> _exitGuest() async {
    final services = AppScope.of(context);
    final ok = await showGuestExitDialog(context, services.guestSession);
    if (ok && mounted) {
      setState(() => _index = 0);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tr;
    final scope = AppScope.of(context);
    final guest = scope.guestSession;
    // Senior start screen (change-set 8): with the senior mode on,
    // the home tab IS the reduced senior home; the full module grid
    // returns the moment the mode is switched off in the settings.
    final seniorMode = scope.settings.seniorMode;
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            if (guest.isActive)
              Material(
                color: Theme.of(context).colorScheme.tertiaryContainer,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  child: Row(
                    children: [
                      Icon(
                        Icons.lock_outline,
                        size: 20,
                        color: Theme.of(context).colorScheme.onTertiaryContainer,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          t('guest.banner'),
                          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                                color: Theme.of(context)
                                    .colorScheme
                                    .onTertiaryContainer,
                              ),
                        ),
                      ),
                      TextButton(
                        onPressed: _exitGuest,
                        child: Text(t('guest.exit')),
                      ),
                    ],
                  ),
                ),
              ),
            Expanded(
              child: IndexedStack(
                index: _index,
                children: [
                  seniorMode
                      ? SeniorHomeScreen(onOpenTab: _select)
                      : HomeScreen(onOpenTab: _select),
                  const ModelsScreen(),
                  const UpdatesScreen(),
                  const StorageScreen(),
                  const SettingsScreen(),
                ],
              ),
            ),
          ],
        ),
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: _select,
        destinations: [
          NavigationDestination(
            icon: const Icon(Icons.home_outlined),
            selectedIcon: const Icon(Icons.home),
            label: t('nav.home'),
          ),
          NavigationDestination(
            icon: const Icon(Icons.memory_outlined),
            selectedIcon: const Icon(Icons.memory),
            label: t('nav.models'),
          ),
          NavigationDestination(
            icon: const Icon(Icons.system_update_alt_outlined),
            selectedIcon: const Icon(Icons.system_update_alt),
            label: t('nav.updates'),
          ),
          NavigationDestination(
            icon: const Icon(Icons.storage_outlined),
            selectedIcon: const Icon(Icons.storage),
            label: t('nav.storage'),
          ),
          NavigationDestination(
            icon: const Icon(Icons.settings_outlined),
            selectedIcon: const Icon(Icons.settings),
            label: t('nav.settings'),
          ),
        ],
      ),
    );
  }
}

/// PIN dialog for leaving guest mode. Returns true when the guest
/// session was exited. A wrong PIN shows an inline error and keeps the
/// dialog (and the guest lock) in place. Shared by the shell banner and
/// the EmergencyScreen guest card.
Future<bool> showGuestExitDialog(
  BuildContext context,
  GuestSessionController guest,
) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (_) => _GuestPinDialog(
      guest: guest,
      titleKey: 'guest.pin_enter_title',
      submitKey: 'guest.exit',
      onSubmit: guest.exit,
    ),
  );
  return result ?? false;
}

/// PIN dialog for setting the guest exit PIN (entered twice). Returns
/// true when a PIN was stored.
Future<bool> showGuestSetPinDialog(
  BuildContext context,
  GuestSessionController guest,
) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (_) => _GuestPinDialog(
      guest: guest,
      titleKey: 'guest.pin_set_title',
      submitKey: 'common.save',
      confirmField: true,
      onSubmit: (pin) async {
        try {
          await guest.setExitPin(pin);
          return true;
        } on ArgumentError {
          return false;
        }
      },
    ),
  );
  return result ?? false;
}

class _GuestPinDialog extends StatefulWidget {
  const _GuestPinDialog({
    required this.guest,
    required this.titleKey,
    required this.submitKey,
    required this.onSubmit,
    this.confirmField = false,
  });

  final GuestSessionController guest;
  final String titleKey;
  final String submitKey;
  final Future<bool> Function(String pin) onSubmit;
  final bool confirmField;

  @override
  State<_GuestPinDialog> createState() => _GuestPinDialogState();
}

class _GuestPinDialogState extends State<_GuestPinDialog> {
  final _pin = TextEditingController();
  final _confirm = TextEditingController();
  String? _errorKey;
  bool _busy = false;

  @override
  void dispose() {
    _pin.dispose();
    _confirm.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final pin = _pin.text.trim();
    if (!RegExp(r'^\d{4,6}$').hasMatch(pin)) {
      setState(() => _errorKey = 'guest.pin_invalid');
      return;
    }
    if (widget.confirmField && _confirm.text.trim() != pin) {
      setState(() => _errorKey = 'guest.pin_mismatch');
      return;
    }
    setState(() {
      _busy = true;
      _errorKey = null;
    });
    final ok = await widget.onSubmit(pin);
    if (!mounted) return;
    if (ok) {
      Navigator.of(context).pop(true);
    } else {
      setState(() {
        _busy = false;
        _errorKey = widget.confirmField ? 'guest.pin_invalid' : 'guest.pin_wrong';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tr;
    return AlertDialog(
      title: Text(t(widget.titleKey)),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _pin,
            keyboardType: TextInputType.number,
            obscureText: true,
            autofocus: true,
            decoration: InputDecoration(
              labelText: t('guest.pin_hint'),
              errorText: _errorKey == null ? null : t(_errorKey!),
            ),
            onSubmitted: (_) => _submit(),
          ),
          if (widget.confirmField) ...[
            const SizedBox(height: 10),
            TextField(
              controller: _confirm,
              keyboardType: TextInputType.number,
              obscureText: true,
              decoration: InputDecoration(labelText: t('guest.pin_confirm_hint')),
              onSubmitted: (_) => _submit(),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(false),
          child: Text(t('common.cancel')),
        ),
        FilledButton(
          onPressed: _busy ? null : _submit,
          child: Text(t(widget.submitKey)),
        ),
      ],
    );
  }
}
