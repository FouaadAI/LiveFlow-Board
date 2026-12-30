import 'dart:async';

import 'package:flutter/material.dart';

import '../../app.dart';
import '../../core/i18n/i18n.dart';
import '../../core/i18n/number_format.dart';
import '../../core/runtime/voice_pipeline.dart';
import '../../core/services/quick_notes_calc.dart';
import '../common/widgets.dart';

/// The offline calculator of `quick_notes_calc` (Python Phase 8): one
/// parsed input for cooking-unit conversions ("200 g in Tassen"),
/// percentage-of ("20 % von 80"), currency conversion over user-owned
/// factors (EUR pivot, ten currencies) and plain arithmetic.
///
/// The currency factors are user data, never a live rate feed: the
/// rates section shows their source and date (built-in defaults /
/// saved by hand / ECB daily reference rates fetched on an explicit
/// tap) and says plainly that these are reference rates, not live
/// trading rates. The manual fallback always remains.
class CalculatorScreen extends StatefulWidget {
  const CalculatorScreen({super.key});

  @override
  State<CalculatorScreen> createState() => _CalculatorScreenState();
}

class _CalculatorScreenState extends State<CalculatorScreen> {
  final _inputController = TextEditingController();
  final Map<String, TextEditingController> _rateControllers = {};

  QuickNotesCalcService? _service;
  CurrencyRates _rates = CurrencyRates.seed;
  bool _loading = true;
  bool _listening = false;
  bool _refreshing = false;
  CalcResult? _result;

  QuickNotesCalcService get _calcService =>
      _service ??= QuickNotesCalcService(AppScope.of(context).db);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    _inputController.dispose();
    for (final controller in _rateControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    final rates = await _calcService.loadRates();
    if (!mounted) return;
    setState(() {
      _rates = rates;
      _syncRateFields(rates);
      _loading = false;
    });
  }

  void _syncRateFields(CurrencyRates rates) {
    for (final code in CurrencyRates.currencies) {
      final controller = _rateControllers.putIfAbsent(
        code,
        TextEditingController.new,
      );
      controller.text = _plainNumber(rates.rateFor(code));
    }
  }

  /// Plain machine-format number for the rate fields (dot decimal, no
  /// grouping) — the fields are data entry, not display.
  static String _plainNumber(double value) {
    if (value == value.roundToDouble() && value.abs() < 1e15) {
      return value.toInt().toString();
    }
    var text = value.toStringAsFixed(6);
    while (text.endsWith('0')) {
      text = text.substring(0, text.length - 1);
    }
    return text.endsWith('.') ? text.substring(0, text.length - 1) : text;
  }

  Future<void> _dictate() async {
    if (_listening) return;
    final services = AppScope.of(context);
    final t = context.tr;
    setState(() => _listening = true);
    try {
      final available = await services.stt.initialize();
      if (!available) {
        final permitted = await services.stt.hasPermission();
        if (!mounted) return;
        showAppSnack(
          context,
          t(permitted ? 'voice.unavailable' : 'voice.mic_denied'),
        );
        return;
      }
      final outcome = await services.stt.listen();
      if (!outcome.hasText) {
        if (mounted) {
          showAppSnack(
            context,
            t(switch (outcome.failure) {
              SttFailure.permissionDenied => 'voice.mic_denied',
              SttFailure.unavailable => 'voice.unavailable',
              SttFailure.languageUnsupported =>
                'voice.stt_language_unsupported',
              _ => 'voice.not_recognized',
            }),
          );
        }
        return;
      }
      _inputController.text = outcome.text!;
      _evaluate();
    } catch (_) {
      if (mounted) showAppSnack(context, t('voice.unavailable'));
    } finally {
      if (mounted) setState(() => _listening = false);
    }
  }

  void _evaluate() {
    final t = context.tr;
    final result = CalcEngine.evaluate(_inputController.text, rates: _rates);
    if (result == null) {
      showAppSnack(context, t('calc.not_understood'));
      return;
    }
    setState(() => _result = result);
  }

  Future<void> _saveRates() async {
    final t = context.tr;
    final parsed = <String, double>{};
    for (final code in CurrencyRates.currencies) {
      if (code == 'EUR') {
        parsed[code] = 1.0;
        continue;
      }
      final raw = _rateControllers[code]?.text.trim() ?? '';
      final value = double.tryParse(raw.replaceAll(',', '.'));
      if (value == null || value <= 0) {
        showAppSnack(context, t('calc.rates_invalid'));
        return;
      }
      parsed[code] = value;
    }
    final saved = await _calcService.saveRates(parsed);
    if (!mounted) return;
    setState(() {
      _rates = saved;
      _syncRateFields(saved);
    });
    showAppSnack(context, t('calc.rates_saved'));
  }

  /// Explicit refresh tap: fetch the ECB daily reference rates and
  /// store them as the user's factors (source 'ecb', stamped with
  /// today). A failed fetch changes nothing and says so — the manual
  /// factors stay in place.
  Future<void> _refreshRates() async {
    final services = AppScope.of(context);
    final t = context.tr;
    if (_refreshing) return;
    setState(() => _refreshing = true);
    try {
      final fetched = await services.exchangeRatePort.fetchPerEur();
      if (!mounted) return;
      if (fetched == null) {
        showAppSnack(context, t('calc.rates_refresh_failed'));
        return;
      }
      final saved = await _calcService.saveRates(fetched, source: 'ecb');
      if (!mounted) return;
      setState(() {
        _rates = saved;
        _syncRateFields(saved);
      });
      showAppSnack(context, t('calc.rates_refreshed'));
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  String _unitLabel(String unit, BuildContext context) {
    final t = context.tr;
    final key = switch (unit) {
      'cup' => 'calc.unit_cup',
      'tbsp' => 'calc.unit_tbsp',
      'tsp' => 'calc.unit_tsp',
      _ => null,
    };
    return key == null ? unit : t(key);
  }

  Widget _resultCard(BuildContext context) {
    final result = _result!;
    final t = context.tr;
    final lang = AppScope.of(context).settings.lang;
    final theme = Theme.of(context);
    final valueText = formatAmountForLang(result.value, lang);
    final String headline;
    final String detail;
    switch (result.kind) {
      case CalcKind.arithmetic:
        headline = valueText;
        detail = t('calc.result_label');
      case CalcKind.percent:
        headline = valueText;
        detail = t('calc.percent_result', args: {
          'percent': formatAmountForLang(result.percent!, lang),
          'base': formatAmountForLang(result.inputAmount!, lang),
        });
      case CalcKind.unitConversion:
      case CalcKind.currencyConversion:
        final fromLabel = result.kind == CalcKind.currencyConversion
            ? result.fromUnit!
            : _unitLabel(result.fromUnit!, context);
        final toLabel = result.kind == CalcKind.currencyConversion
            ? result.toUnit!
            : _unitLabel(result.toUnit!, context);
        headline = '$valueText $toLabel';
        detail =
            '${formatAmountForLang(result.inputAmount!, lang)} $fromLabel = '
            '$valueText $toLabel';
    }
    return SectionCard(
      highlighted: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(detail, style: theme.textTheme.bodyMedium),
          const SizedBox(height: 6),
          Text(headline, style: theme.textTheme.headlineMedium),
          if (result.kind == CalcKind.currencyConversion) ...[
            const SizedBox(height: 6),
            Text(
              t('calc.rates_note'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    final t = context.tr;
    final theme = Theme.of(context);
    final updatedAt = _rates.updatedAt;
    return Scaffold(
      appBar: AppBar(title: Text(t('calc.title'))),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(12),
              children: [
                SectionCard(
                  title: t('calc.title'),
                  icon: Icons.calculate_outlined,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      TextField(
                        controller: _inputController,
                        decoration: InputDecoration(
                          labelText: t('calc.input_label'),
                          hintText: t('calc.input_hint'),
                          suffixIcon: IconButton(
                            tooltip: t('common.voice'),
                            onPressed: _listening ? null : _dictate,
                            icon: Icon(
                              _listening ? Icons.mic : Icons.mic_none,
                            ),
                          ),
                        ),
                        onSubmitted: (_) => _evaluate(),
                      ),
                      const SizedBox(height: 10),
                      Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: FilledButton.icon(
                          onPressed: _evaluate,
                          icon: const Icon(Icons.arrow_forward),
                          label: Text(t('calc.evaluate')),
                        ),
                      ),
                    ],
                  ),
                ),
                if (_result != null) _resultCard(context),
                SectionCard(
                  title: t('calc.rates_title'),
                  icon: Icons.currency_exchange,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        t('calc.rates_note'),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        updatedAt == null
                            ? t('calc.rates_defaults_note')
                            : t(
                                _rates.source == 'ecb'
                                    ? 'calc.rates_ecb_updated'
                                    : 'calc.rates_updated',
                                args: {
                                  'date': localizedDigits(
                                    updatedAt
                                        .toLocal()
                                        .toIso8601String()
                                        .substring(0, 10),
                                    services.settings.lang,
                                  ),
                                },
                              ),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 8),
                      for (final code in CurrencyRates.currencies)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Row(
                            children: [
                              SizedBox(
                                width: 52,
                                child: Text(
                                  code,
                                  style: theme.textTheme.titleSmall,
                                ),
                              ),
                              Expanded(
                                child: TextField(
                                  controller: _rateControllers[code],
                                  enabled: code != 'EUR',
                                  keyboardType:
                                      const TextInputType.numberWithOptions(
                                    decimal: true,
                                  ),
                                  decoration: InputDecoration(
                                    labelText: t('calc.rate_per_eur'),
                                    isDense: true,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          OutlinedButton.icon(
                            onPressed: _refreshing ? null : _refreshRates,
                            icon: const Icon(Icons.refresh_outlined),
                            label: Text(t('calc.rates_refresh')),
                          ),
                          const SizedBox(width: 8),
                          FilledButton.icon(
                            onPressed: _saveRates,
                            icon: const Icon(Icons.save_outlined),
                            label: Text(t('common.save')),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
    );
  }
}
