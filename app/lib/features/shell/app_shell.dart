import 'package:flutter/material.dart';

import '../../app.dart';
import '../../core/i18n/i18n.dart';
import '../home/home_screen.dart';
import '../models/models_screen.dart';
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

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) AppScope.of(context).onModuleChanged('home');
    });
  }

  void _select(int index) {
    if (index == _index) return;
    setState(() => _index = index);
    AppScope.of(context).onModuleChanged(_tabModules[index]);
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tr;
    return Scaffold(
      body: SafeArea(
        child: IndexedStack(
          index: _index,
          children: [
            HomeScreen(onOpenTab: _select),
            const ModelsScreen(),
            const UpdatesScreen(),
            const StorageScreen(),
            const SettingsScreen(),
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
