import 'package:flutter/material.dart';

import '../../app.dart';
import '../../core/i18n/i18n.dart';
import '../../core/services/emergency_info.dart';
import '../../core/services/panic_stop.dart';
import '../common/widgets.dart';
import '../shell/app_shell.dart' show showGuestExitDialog, showGuestSetPinDialog;

class EmergencyScreen extends StatefulWidget {
  const EmergencyScreen({super.key});

  @override
  State<EmergencyScreen> createState() => _EmergencyScreenState();
}

class _EmergencyScreenState extends State<EmergencyScreen> {
  final _formKey = GlobalKey<FormState>();
  final _bloodGroup = TextEditingController();
  final _allergies = TextEditingController();
  final _medications = TextEditingController();
  final _conditions = TextEditingController();
  final _contactName = TextEditingController();
  final _contactPhone = TextEditingController();
  final _goal = TextEditingController();
  bool _loading = true;
  bool _alarmActive = false;
  bool _speaking = false;

  @override
  void initState() {
    super.initState();
    // The call button follows the phone field's content.
    _contactPhone.addListener(() {
      if (mounted) setState(() {});
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    _bloodGroup.dispose();
    _allergies.dispose();
    _medications.dispose();
    _conditions.dispose();
    _contactName.dispose();
    _contactPhone.dispose();
    _goal.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final services = AppScope.of(context);
    final card = await services.db.getEmergencyCard();
    if (!mounted) return;
    String text(Object? value) => value == null ? '' : '$value';
    _bloodGroup.text = text(card?['blood_group']);
    _allergies.text = text(card?['allergies']);
    _medications.text = text(card?['medications']);
    _conditions.text = text(card?['conditions']);
    _contactName.text = text(card?['emergency_contact_name']);
    _contactPhone.text = text(card?['emergency_contact_phone']);
    _goal.text = text(card?['emergency_goal']);
    setState(() => _loading = false);
  }

  /// Opens the system dialer with the contact number from the form
  /// prefilled (ACTION_DIAL via the device channel — the user still
  /// presses call in the dialer). When no dialer can be opened the
  /// screen says so instead of pretending a call started.
  Future<void> _callContact() async {
    final services = AppScope.of(context);
    final phone = _contactPhone.text.trim();
    if (phone.isEmpty) return;
    final ok = await services.dialer.dial(phone);
    if (!ok && mounted) {
      showAppSnack(context, context.tr('emergency.call_failed'));
    }
  }

  Future<void> _save() async {
    final services = AppScope.of(context);
    final t = context.tr;
    await services.db.saveEmergencyCard({
      'blood_group': _bloodGroup.text.trim(),
      'allergies': _allergies.text.trim(),
      'medications': _medications.text.trim(),
      'conditions': _conditions.text.trim(),
      'emergency_contact_name': _contactName.text.trim(),
      'emergency_contact_phone': _contactPhone.text.trim(),
      'emergency_goal': _goal.text.trim(),
    });
    if (!mounted) return;
    showAppSnack(context, t('emergency.saved'));
  }

  /// "Stop everything" (Python modules/panic_stop.py): stops TTS, STT,
  /// Mushaf playback and the raw audio backend through their existing
  /// stop() APIs, via the idempotent PanicStop registry. Also clears the
  /// local alarm state.
  Future<void> _panicStop() async {
    final services = AppScope.of(context);
    final t = context.tr;
    final panic = PanicStop()
      ..registerTts(() => services.tts.stop())
      ..register('stt', () => services.stt.stop())
      ..registerMediaPlayer(() async {
        await services.mushafPlayer.stop();
        await services.audioBackend.stop();
      });
    final report = await panic.stopAll();
    if (!mounted) return;
    setState(() {
      _alarmActive = false;
      _speaking = false;
    });
    showAppSnack(
      context,
      report.failed.isEmpty
          ? t('emergency.panic_stopped')
          : '${t('emergency.panic_partial')}: ${report.failed.join(', ')}',
    );
  }

  /// Start guest mode (app-shell session lock): when no exit PIN exists
  /// yet, the PIN-set dialog runs first; entering without a PIN is
  /// impossible (GuestSessionController.enter throws StateError).
  Future<void> _startGuest() async {
    final services = AppScope.of(context);
    final t = context.tr;
    final guest = services.guestSession;
    if (!await guest.hasExitPin()) {
      if (!mounted) return;
      final pinSet = await showGuestSetPinDialog(context, guest);
      if (!pinSet || !mounted) return;
    }
    await guest.enter();
    if (!mounted) return;
    showAppSnack(context, t('guest.started'));
  }

  /// Exit guest mode via the PIN dialog. Independent of the panic state:
  /// the guest lock can always be released with the exit PIN.
  Future<void> _exitGuest() async {
    final services = AppScope.of(context);
    await showGuestExitDialog(context, services.guestSession);
    if (mounted) setState(() {});
  }

  /// Speaks one of the short emergency info lines (offline, TTS only).
  Future<void> _speakInfo(String text) async {
    final services = AppScope.of(context);
    final t = context.tr;
    try {
      await services.tts.speak(text, lang: services.settings.lang);
    } catch (_) {
      if (mounted) showAppSnack(context, t('voice.unavailable'));
    }
  }

  Future<void> _trigger() async {
    final services = AppScope.of(context);
    final t = context.tr;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(t('emergency.title')),
        content: Text(t('emergency.confirm')),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(t('common.no')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(t('emergency.trigger')),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    setState(() {
      _alarmActive = true;
      _speaking = true;
    });
    final goalText = _goal.text.trim();
    final spoken = [
      t('emergency.goal_read'),
      if (goalText.isNotEmpty) goalText,
      t('emergency.offline_note'),
    ].join(' ');
    try {
      await services.tts.speak(spoken, lang: services.settings.lang);
    } catch (_) {
      // The local alarm banner stays active even if TTS is unavailable.
    }
    if (mounted) setState(() => _speaking = false);
  }

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    final t = context.tr;
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(title: Text(t('emergency.title'))),
      // No reading ruler here (final screen audit): the emergency
      // screen is an action/form screen, not a reading surface — the
      // ruler belongs on the reading screens (Reader, Mushaf, Adhkar…).
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : Form(
                key: _formKey,
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
                  children: [
                    if (_alarmActive)
                      SectionCard(
                        title: t('emergency.alarm_active'),
                        icon: Icons.warning_amber_rounded,
                        trailing: StatusPill(
                          label: _speaking ? t('voice.speaking') : t('common.active'),
                          color: Colors.red,
                        ),
                        child: Text(t('emergency.offline_note')),
                      ),
                    SectionCard(
                      title: t('emergency.subtitle'),
                      icon: Icons.medical_information_outlined,
                      child: Column(
                        children: [
                          TextFormField(
                            controller: _bloodGroup,
                            decoration: InputDecoration(labelText: t('emergency.blood_group')),
                          ),
                          const SizedBox(height: 10),
                          TextFormField(
                            controller: _allergies,
                            decoration: InputDecoration(labelText: t('emergency.allergies')),
                          ),
                          const SizedBox(height: 10),
                          TextFormField(
                            controller: _medications,
                            decoration: InputDecoration(labelText: t('emergency.medications')),
                          ),
                          const SizedBox(height: 10),
                          TextFormField(
                            controller: _conditions,
                            decoration: InputDecoration(labelText: t('emergency.conditions')),
                          ),
                        ],
                      ),
                    ),
                    SectionCard(
                      title: t('emergency.contact_name'),
                      icon: Icons.contact_phone_outlined,
                      child: Column(
                        children: [
                          TextFormField(
                            controller: _contactName,
                            decoration: InputDecoration(labelText: t('emergency.contact_name')),
                          ),
                          const SizedBox(height: 10),
                          TextFormField(
                            controller: _contactPhone,
                            keyboardType: TextInputType.phone,
                            decoration: InputDecoration(labelText: t('emergency.contact_phone')),
                          ),
                          const SizedBox(height: 10),
                          TextFormField(
                            controller: _goal,
                            maxLines: 2,
                            decoration: InputDecoration(labelText: t('emergency.goal')),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 10,
                      runSpacing: 10,
                      children: [
                        FilledButton.icon(
                          onPressed: _save,
                          icon: const Icon(Icons.save_outlined),
                          label: Text(t('emergency.save')),
                        ),
                        if (_contactPhone.text.trim().isNotEmpty)
                          FilledButton.tonalIcon(
                            onPressed: _callContact,
                            icon: const Icon(Icons.call_outlined),
                            label: Text(t('emergency.call')),
                          ),
                        FilledButton.tonalIcon(
                          onPressed: _trigger,
                          icon: const Icon(Icons.sos),
                          label: Text(t('emergency.trigger')),
                        ),
                      ],
                    ),
                    if (_alarmActive) ...[
                      const SizedBox(height: 12),
                      OutlinedButton.icon(
                        onPressed: () => setState(() => _alarmActive = false),
                        icon: const Icon(Icons.stop_circle_outlined),
                        label: Text(t('emergency.reset')),
                      ),
                    ],
                    const SizedBox(height: 16),
                    // Lockscreen-style summary (Python
                    // EmergencyCard._lockscreen_summary) + spoken
                    // emergency info lines + the panic stop entry.
                    SectionCard(
                      title: t('emergency.quick_info'),
                      icon: Icons.info_outline,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            lockscreenSummary(
                              bloodGroup: _bloodGroup.text,
                              allergies: splitAllergyText(_allergies.text),
                              allergyLabel: t('emergency.allergies'),
                              emptyFallback: t('common.no_data'),
                            ),
                            style: theme.textTheme.titleSmall,
                          ),
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              OutlinedButton.icon(
                                onPressed: () => _speakInfo(
                                  lockscreenSummary(
                                    bloodGroup: _bloodGroup.text,
                                    allergies: splitAllergyText(_allergies.text),
                                    allergyLabel: t('emergency.allergies'),
                                    emptyFallback: t('common.no_data'),
                                  ),
                                ),
                                icon: const Icon(Icons.volume_up_outlined),
                                label: Text(t('emergency.speak_card')),
                              ),
                              OutlinedButton.icon(
                                onPressed: () =>
                                    _speakInfo(t('emergency.offline_note')),
                                icon: const Icon(Icons.campaign_outlined),
                                label: Text(t('emergency.speak_help')),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          FilledButton.icon(
                            onPressed: _panicStop,
                            style: FilledButton.styleFrom(
                              backgroundColor: theme.colorScheme.error,
                              foregroundColor: theme.colorScheme.onError,
                            ),
                            icon: const Icon(Icons.stop_circle),
                            label: Text(t('emergency.panic_stop')),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    // Guest mode (app-shell session lock, PIN-gated
                    // exit): start flow + exit as an alternative to the
                    // shell banner.
                    AnimatedBuilder(
                      animation: services.guestSession,
                      builder: (context, _) {
                        final guestActive = services.guestSession.isActive;
                        return SectionCard(
                          title: t('guest.title'),
                          icon: Icons.person_outline,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text(t('guest.description')),
                              const SizedBox(height: 12),
                              if (guestActive)
                                FilledButton.icon(
                                  onPressed: _exitGuest,
                                  icon: const Icon(Icons.lock_open_outlined),
                                  label: Text(t('guest.exit')),
                                )
                              else
                                FilledButton.tonalIcon(
                                  onPressed: _startGuest,
                                  icon: const Icon(Icons.lock_outline),
                                  label: Text(t('guest.start')),
                                ),
                            ],
                          ),
                        );
                      },
                    ),
                    const SizedBox(height: 12),
                    Text(
                      t('emergency.offline_note'),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
    );
  }
}
