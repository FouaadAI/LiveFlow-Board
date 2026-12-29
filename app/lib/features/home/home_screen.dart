import 'dart:async';

import 'package:flutter/material.dart';

import '../../app.dart';
import '../../core/i18n/i18n.dart';
import '../../core/services/app_services.dart';
import '../adhkar/adhkar_screen.dart';
import '../briefing/briefing_screen.dart';
import '../chat/chat_screen.dart';
import '../common/timer_status.dart';
import '../common/widgets.dart';
import '../diary/diary_screen.dart';
import '../emergency/emergency_screen.dart';
import '../finder/finder_screen.dart';
import '../flashcards/flashcards_screen.dart';
import '../health/health_screen.dart';
import '../kids/kids_screen.dart';
import '../mushaf/mushaf_screen.dart';
import '../prayer/prayer_screen.dart';
import '../quick_notes_calc/calculator_screen.dart';
import '../quick_notes_calc/quick_notes_screen.dart';
import '../reader/reader_screen.dart';
import '../recipes/recipes_screen.dart';
import '../scribe/scribe_screen.dart';
import '../voice/app_intent_navigator.dart';
import '../voice/voice_sheet.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.onOpenTab});

  final void Function(int index) onOpenTab;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  bool _refreshing = false;

  /// Whether the voice sheet is currently open (the intent navigator
  /// closes it before acting on a voice navigation command).
  bool _voiceSheetOpen = false;

  AppServices? _navigatorServices;
  AppIntentNavigator? _intentNavigator;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_intentNavigator != null) return;
    final services = AppScope.of(context);
    final navigator = AppIntentNavigator(
      services: services,
      contextProvider: () => mounted ? context : null,
      openModuleRoute: _openModule,
      openTab: (index) => widget.onOpenTab(index),
      isVoiceSheetOpen: () => _voiceSheetOpen,
    );
    _navigatorServices = services;
    _intentNavigator = navigator;
    services.intentNavigator = navigator;
  }

  @override
  void dispose() {
    final services = _navigatorServices;
    if (services != null &&
        identical(services.intentNavigator, _intentNavigator)) {
      services.intentNavigator = null;
    }
    super.dispose();
  }

  Future<void> _refreshDevice() async {
    setState(() => _refreshing = true);
    try {
      await AppScope.of(context).refreshDevice();
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  /// Module ids whose guest-allowlist name differs (the Python
  /// GUEST_MODULES list calls the prayer module 'prayer_times').
  static const Map<String, String> _guestAliases = {'prayer': 'prayer_times'};

  bool _guestAllows(AppServices services, String moduleId) =>
      services.guestSession
          .canAccess(_guestAliases[moduleId] ?? moduleId);

  /// Module id -> the i18n key of its spoken name. In blind-first
  /// mode, opening a module is confirmed by voice (the Python
  /// accessibility engine's contract: every central action gets a
  /// spoken response). With blind mode off the announcer is a no-op.
  static const Map<String, String> _moduleTitleKeys = {
    'recipes': 'recipes.title',
    'mushaf': 'mushaf.title',
    'adhkar': 'adhkar.title',
    'kids': 'kids.title',
    'scribe': 'scribe.title',
    'emergency': 'emergency.title',
    'briefing': 'briefing.today',
    'diary': 'diary.title',
    'flashcards': 'flashcards.title',
    'health': 'health.title',
    'chat': 'chat.title',
    'prayer': 'prayer.title',
    'reader': 'reader.title',
    'finder': 'finder.title',
    'quick_notes': 'quicknotes.title',
    'calculator': 'calc.title',
  };

  Future<void> _openModule(String moduleId, WidgetBuilder builder) async {
    final services = AppScope.of(context);
    // Guest-mode enforcement point for module navigation: while the
    // guest session lock is active, non-allowlist modules cannot be
    // opened from here at all (their tiles are also hidden below).
    if (!_guestAllows(services, moduleId)) {
      showAppSnack(context, context.tr('guest.locked_module'));
      return;
    }
    final titleKey = _moduleTitleKeys[moduleId];
    if (titleKey != null) {
      unawaited(services.announceBlind(context.tr(titleKey)));
    }
    await services.onModuleChanged(moduleId);
    if (!mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(builder: builder));
    await services.onModuleChanged('home');
  }

  void _openVoice() {
    final services = AppScope.of(context);
    // The voice assistant is not part of the guest allowlist.
    if (services.guestSession.isActive) {
      showAppSnack(context, context.tr('guest.locked_module'));
      return;
    }
    services.onModuleChanged('voice');
    _voiceSheetOpen = true;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => const VoiceSheet(),
    ).whenComplete(() {
      _voiceSheetOpen = false;
      services.onModuleChanged('home');
    });
  }

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    final settings = services.settings;
    final t = context.tr;
    final specs = services.deviceSpecs;
    final activeModel = services.registry.byId(settings.activeModelId);
    final hasContentPack = services.content.hasRecipes ||
        services.content.hasSacred ||
        services.content.hasKids;
    final guestActive = services.guestSession.isActive;

    return RefreshIndicator(
      onRefresh: _refreshDevice,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(t('home.greeting'), style: Theme.of(context).textTheme.headlineSmall),
                    const SizedBox(height: 2),
                    Text(
                      t('home.subtitle'),
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                            color: Theme.of(context).colorScheme.onSurfaceVariant,
                          ),
                    ),
                  ],
                ),
              ),
              StatusPill(
                label: t('home.offline_badge'),
                color: Colors.green,
                icon: Icons.offline_bolt_outlined,
              ),
            ],
          ),
          const SizedBox(height: 16),
          const TimerStatus(),
          SectionCard(
            title: t('home.device'),
            icon: Icons.phone_android,
            trailing: _refreshing
                ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                : IconButton(
                    tooltip: t('common.refresh'),
                    onPressed: _refreshDevice,
                    icon: const Icon(Icons.refresh),
                  ),
            child: Column(
              children: [
                InfoRow(
                  icon: Icons.memory,
                  label: t('home.ram'),
                  value: t('home.ram_free', args: {
                    'free': specs.availableRamMb.round().toString(),
                    'total': specs.totalRamMb.round().toString(),
                  }),
                ),
                InfoRow(
                  icon: Icons.storage,
                  label: t('home.storage'),
                  value: t('home.storage_free', args: {
                    'free': specs.freeStorageMb.round().toString(),
                  }),
                ),
                InfoRow(
                  icon: Icons.battery_charging_full,
                  label: t('common.status'),
                  value:
                      '${specs.batteryPercent.round()}% · ${specs.thermalLabel} · ${specs.model}',
                ),
              ],
            ),
          ),
          SectionCard(
            title: t('home.active_model'),
            icon: Icons.auto_awesome,
            trailing: guestActive
                ? null
                : TextButton(
                    onPressed: () => widget.onOpenTab(1),
                    child: Text(t('nav.models')),
                  ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    activeModel?.name ?? t('home.no_model'),
                    style: Theme.of(context).textTheme.bodyLarge,
                  ),
                ),
                if (activeModel != null)
                  StatusPill(label: t('models.active'), color: Colors.green, icon: Icons.check_circle),
              ],
            ),
          ),
          if (!hasContentPack && !guestActive)
            SectionCard(
              title: t('home.pack_missing'),
              icon: Icons.inventory_2_outlined,
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: FilledButton.icon(
                  onPressed: () => widget.onOpenTab(2),
                  icon: const Icon(Icons.download),
                  label: Text(t('home.install_packs')),
                ),
              ),
            ),
          if (!guestActive)
            SectionCard(
            title: t('home.voice_assistant'),
            icon: Icons.mic,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  t('voice.hint'),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 10),
                FilledButton.icon(
                  onPressed: _openVoice,
                  icon: const Icon(Icons.mic_none),
                  label: Text(t('home.tap_to_speak')),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Text(t('home.modules'), style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          GridView.count(
            crossAxisCount: 2,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            mainAxisSpacing: 10,
            crossAxisSpacing: 10,
            childAspectRatio: 1.55,
            children: [
              _ModuleTile(
                icon: Icons.restaurant_menu,
                label: t('recipes.title'),
                onTap: () => _openModule('recipes', (_) => const RecipesScreen()),
              ),
              _ModuleTile(
                icon: Icons.menu_book,
                label: t('mushaf.title'),
                onTap: () => _openModule('mushaf', (_) => const MushafScreen()),
              ),
              _ModuleTile(
                icon: Icons.self_improvement,
                label: t('adhkar.title'),
                onTap: () => _openModule('adhkar', (_) => const AdhkarScreen()),
              ),
              if (!guestActive)
              _ModuleTile(
                icon: Icons.child_care,
                label: t('kids.title'),
                onTap: () => _openModule('kids', (_) => const KidsScreen()),
              ),
              if (!guestActive)
              _ModuleTile(
                icon: Icons.edit_note,
                label: t('scribe.title'),
                onTap: () => _openModule('scribe', (_) => const ScribeScreen()),
              ),
              _ModuleTile(
                icon: Icons.emergency,
                label: t('emergency.title'),
                onTap: () => _openModule('emergency', (_) => const EmergencyScreen()),
              ),
              if (!guestActive)
              _ModuleTile(
                icon: Icons.wb_sunny_outlined,
                label: t('briefing.today'),
                onTap: () => _openModule('briefing', (_) => const BriefingScreen()),
              ),
              if (!guestActive)
              _ModuleTile(
                icon: Icons.auto_stories,
                label: t('diary.title'),
                onTap: () => _openModule('diary', (_) => const DiaryScreen()),
              ),
              if (!guestActive)
              _ModuleTile(
                icon: Icons.style,
                label: t('flashcards.title'),
                onTap: () => _openModule('flashcards', (_) => const FlashcardsScreen()),
              ),
              if (!guestActive)
              _ModuleTile(
                icon: Icons.health_and_safety,
                label: t('health.title'),
                onTap: () => _openModule('health', (_) => const HealthScreen()),
              ),
              if (!guestActive)
              _ModuleTile(
                icon: Icons.chat_bubble_outline,
                label: t('chat.title'),
                onTap: () => _openModule(
                  'chat',
                  (_) => ChatScreen(
                    onOpenModels: () => widget.onOpenTab(1),
                  ),
                ),
              ),
              _ModuleTile(
                icon: Icons.schedule,
                label: t('prayer.title'),
                onTap: () => _openModule('prayer', (_) => const PrayerScreen()),
              ),
              _ModuleTile(
                icon: Icons.import_contacts,
                label: t('reader.title'),
                onTap: () => _openModule('reader', (_) => const ReaderScreen()),
              ),
              if (!guestActive)
              _ModuleTile(
                icon: Icons.find_in_page_outlined,
                label: t('finder.title'),
                onTap: () => _openModule('finder', (_) => const FinderScreen()),
              ),
              if (!guestActive)
              _ModuleTile(
                icon: Icons.sticky_note_2_outlined,
                label: t('quicknotes.title'),
                onTap: () =>
                    _openModule('quick_notes', (_) => const QuickNotesScreen()),
              ),
              // The calculator is on the guest allowlist (the core's
              // offline converter for guests), so its tile stays
              // visible in guest mode too.
              _ModuleTile(
                icon: Icons.calculate_outlined,
                label: t('calc.title'),
                onTap: () =>
                    _openModule('calculator', (_) => const CalculatorScreen()),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ModuleTile extends StatelessWidget {
  const _ModuleTile({required this.icon, required this.label, required this.onTap});

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: EdgeInsets.zero,
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, color: theme.colorScheme.primary, size: 28),
              const Spacer(),
              Text(
                label,
                style: theme.textTheme.titleSmall,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
