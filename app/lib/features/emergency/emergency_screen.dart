import 'package:flutter/material.dart';

import '../../app.dart';
import '../../core/i18n/i18n.dart';
import '../common/widgets.dart';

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
      body: ReadingRulerOverlay(
        enabled: services.settings.readingRuler,
        child: _loading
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
      ),
    );
  }
}
