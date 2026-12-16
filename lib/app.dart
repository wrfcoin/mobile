import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/feature_flags/feature_flags.dart';
import 'core/localization/app_localizations.dart';
import 'core/network/network_preferences.dart';
import 'core/preferences/app_preferences.dart';
import 'core/routing/app_router.dart';
import 'core/theme/app_theme.dart';
import 'features/collector/presentation/providers/collector_provider.dart';
import 'features/onboarding/presentation/providers/onboarding_controller.dart';
import 'features/onboarding/presentation/providers/welcome_controller.dart';
import 'features/settings/presentation/widgets/mainnet_available_notice.dart';
import 'features/settings/presentation/widgets/settings_gear_button.dart';
import 'features/weather/presentation/providers/alert_settings_provider.dart';

class WrfcoinApp extends ConsumerStatefulWidget {
  const WrfcoinApp({super.key});

  @override
  ConsumerState<WrfcoinApp> createState() => _WrfcoinAppState();
}

class _WrfcoinAppState extends ConsumerState<WrfcoinApp>
    with WidgetsBindingObserver {
  bool _mainnetNoticeChecked = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    Future.microtask(() {
      ref.read(alertSettingsProvider);
      ref.read(appPreferencesProvider);
      ref.read(onboardingControllerProvider);
      if (!kIsWeb) {
        ref.read(collectorProvider.notifier);
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!kIsWeb && state == AppLifecycleState.resumed) {
      unawaited(ref.read(collectorProvider.notifier).handleAppResume());
    }
  }

  /// Once per install, over the first screen: see
  /// [NetworkPreferences.mainnetNoticePending].
  Future<void> _tellAboutMainnet() async {
    if (!mounted) return;
    final prefs = ref.read(sharedPreferencesProvider);
    if (!NetworkPreferences.mainnetNoticePending(prefs)) return;
    final navigator = ref
        .read(appRouterProvider)
        .routerDelegate
        .navigatorKey
        .currentContext;
    if (navigator == null) {
      // The router has not built its first page yet.
      WidgetsBinding.instance.addPostFrameCallback((_) => _tellAboutMainnet());
      return;
    }
    final open = await showMainnetAvailableNotice(navigator);
    await NetworkPreferences.markMainnetNoticeSeen(prefs);
    if (open && mounted) {
      ref.read(appRouterProvider).go(SettingsGearButton.route);
    }
  }

  @override
  Widget build(BuildContext context) {
    final router = ref.watch(appRouterProvider);
    final appPreferences = ref.watch(appPreferencesProvider).preferences;
    final onboardingState = ref.watch(onboardingControllerProvider);
    final welcomeState = ref.watch(welcomeControllerProvider);

    // Both decide the first screen, so nothing is drawn until they're known: a
    // newcomer doesn't see Weather flash up before the welcome.
    if (!onboardingState.loaded || !welcomeState.loaded) {
      return MaterialApp(
        title: 'WRFCoin',
        theme: AppTheme.lightTheme,
        darkTheme: AppTheme.darkTheme,
        themeMode: appPreferences.themeMode,
        debugShowCheckedModeBanner: false,
        home: const Scaffold(body: Center(child: CircularProgressIndicator())),
      );
    }

    if (!_mainnetNoticeChecked) {
      _mainnetNoticeChecked = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => _tellAboutMainnet());
    }

    return FocusTraversalGroup(
      policy: ReadingOrderTraversalPolicy(),
      child: MaterialApp.router(
        title: 'WRFCoin',
        theme: AppTheme.lightTheme,
        darkTheme: AppTheme.darkTheme,
        themeMode: appPreferences.themeMode,
        locale: appPreferences.locale,
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        routerConfig: router,
        debugShowCheckedModeBanner: false,
      ),
    );
  }
}
