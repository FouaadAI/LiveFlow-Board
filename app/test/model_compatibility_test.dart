import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/models/model_compatibility.dart';
import 'package:liveflow/core/models/model_registry.dart';

import 'test_helpers.dart';

void main() {
  late ModelRegistry registry;
  late ModelCompatibilityEngine engine;

  setUpAll(() {
    final raw = jsonDecode(File('assets/data/model_registry.json').readAsStringSync());
    registry = ModelRegistry.fromJson(raw as Map<String, dynamic>);
    engine = ModelCompatibilityEngine(registry);
  });

  test('registry covers ultra-light to large tiers with required fields', () {
    expect(registry.all.map((m) => m.tier).toList(),
        ['ultra_light', 'light', 'balanced', 'large']);
    for (final model in registry.all) {
      expect(model.fileSizeMb, greaterThan(0));
      expect(model.minFreeRamMb, greaterThan(0));
      expect(model.recommendedTotalRamMb, greaterThanOrEqualTo(model.minFreeRamMb));
      expect(model.ctxDefault, greaterThan(0));
      expect(model.quant, isNotEmpty);
      expect(model.downloadUrls, isNotEmpty);
      expect(model.sha256, hasLength(64));
    }
    expect(registry.byId('gemma-4-e2b-q4_k_m')!.packId, 'model.gemma-4-e2b');
    expect(registry.byId('qwen3.5-0.8b-q4_k_m')!.isDirectDownload, isTrue);
    expect(registry.byId('missing'), isNull);
  });

  test('RAM formula = weights + KV cache + runtime overhead + OS/audio buffer', () {
    final model = registry.byId('gemma-4-e2b-q4_k_m')!;
    final compat = engine.evaluate(model, testDevice());
    expect(compat.weightsMb, closeTo(model.fileSizeMb * 1.05, 0.001));
    expect(compat.kvCacheMb, closeTo(model.ctxDefault * model.kvBytesPerToken, 0.001));
    expect(compat.runtimeOverheadMb, model.runtimeOverheadMb);
    expect(compat.osAudioBufferMb, model.osAudioBufferMb);
    expect(
      compat.requiredRamMb,
      closeTo(compat.weightsMb + compat.kvCacheMb + compat.runtimeOverheadMb + compat.osAudioBufferMb, 0.001),
    );
    expect(compat.storageRequiredMb, closeTo(model.fileSizeMb * 1.25 + 256, 0.001));
    expect(compat.ctx, model.ctxDefault);
  });

  test('green: enough RAM and storage -> recommended', () {
    final model = registry.byId('gemma-4-e2b-q4_k_m')!;
    final compat = engine.evaluate(
      model,
      testDevice(totalRamMb: 8192, availableRamMb: 6000, freeStorageMb: 20000),
    );
    expect(compat.status, CompatibilityStatus.recommended);
    expect(compat.reason, 'ok');
    expect(compat.fits, isTrue);
    expect(compat.ramHeadroomMb, greaterThan(0));
    expect(compat.suggestedCtx, isNull);
    expect(compat.recommendedModel, isNull);
    expect(compat.cloudFallbackHint, isFalse);
    expect(compat.statusKey, 'models.recommended');
  });

  test('yellow: tight RAM -> tight with concrete lower ctx suggestion', () {
    final model = registry.byId('qwen3.5-0.8b-q4_k_m')!;
    final compat = engine.evaluate(
      model,
      testDevice(totalRamMb: 3072, availableRamMb: 1300, freeStorageMb: 20000),
    );
    expect(compat.status, CompatibilityStatus.tight);
    expect(compat.reason, 'ram_tight');
    expect(compat.fits, isTrue);
    expect(compat.suggestedCtx, 1024);
    expect(compat.statusKey, 'models.tight');
    expect(compat.ramHeadroomMb, lessThan(100));
  });

  test('red: too little RAM -> blocked with fallback model suggestion', () {
    final model = registry.byId('gemma-4-e2b-q4_k_m')!;
    final device = testDevice(totalRamMb: 8192, availableRamMb: 1300, freeStorageMb: 20000);
    final compat = engine.evaluate(model, device);
    expect(compat.status, CompatibilityStatus.blocked);
    expect(compat.reason, 'ram_too_large');
    expect(compat.fits, isFalse);
    expect(compat.recommendedModel, isNotNull);
    expect(compat.recommendedModel!.tier, 'ultra_light');
    expect(compat.recommendedModel!.id, 'qwen3.5-0.8b-q4_k_m');
    expect(compat.cloudFallbackHint, isFalse, reason: 'cloud hint requires opt-in');
  });

  test('cloud fallback hint appears only when the user opted in', () {
    final model = registry.byId('gemma-4-e2b-q4_k_m')!;
    final device = testDevice(totalRamMb: 8192, availableRamMb: 1300, freeStorageMb: 20000);
    final optedIn = engine.evaluate(model, device, cloudFallbackOptIn: true);
    expect(optedIn.isBlocked, isTrue);
    expect(optedIn.cloudFallbackHint, isTrue);
    // A compatible model never shows the cloud hint.
    final green = engine.evaluate(
      registry.byId('qwen3.5-0.8b-q4_k_m')!,
      testDevice(totalRamMb: 8192, availableRamMb: 6000),
      cloudFallbackOptIn: true,
    );
    expect(green.cloudFallbackHint, isFalse);
  });

  test('storage shortage blocks the model even with plenty of RAM', () {
    final model = registry.byId('gemma-4-e2b-q4_k_m')!;
    final compat = engine.evaluate(
      model,
      testDevice(totalRamMb: 8192, availableRamMb: 6000, freeStorageMb: 1000),
    );
    expect(compat.status, CompatibilityStatus.blocked);
    expect(compat.reason, 'storage_insufficient');
    expect(compat.storageOk, isFalse);
    expect(compat.suggestedCtx, isNotNull);
  });

  test('ctxOverride reduces the required RAM', () {
    final model = registry.byId('qwen3.5-4b-q4_k_m')!;
    final device = testDevice(totalRamMb: 8192, availableRamMb: 3400, freeStorageMb: 20000);
    final full = engine.evaluate(model, device, ctxOverride: 4096);
    final small = engine.evaluate(model, device, ctxOverride: 1024);
    expect(full.requiredRamMb, greaterThan(small.requiredRamMb));
    expect(full.isBlocked, isTrue);
    expect(small.isBlocked, isFalse);
  });

  test('evaluateAll and fittingModels stay consistent', () {
    final device = testDevice(totalRamMb: 4096, availableRamMb: 1700, freeStorageMb: 8000);
    final all = engine.evaluateAll(device);
    expect(all, hasLength(4));
    expect(all.first.model.tier, 'ultra_light');
    final fitting = engine.fittingModels(device);
    expect(fitting.map((m) => m.id), contains('qwen3.5-0.8b-q4_k_m'));
    expect(fitting.map((m) => m.id), isNot(contains('qwen3.5-4b-q4_k_m')));
  });

  test('optional tier: 8B stays out of the default line-up and is rated by the same engine', () {
    // The default line-up keeps exactly the four standard models.
    expect(registry.all, hasLength(4));
    expect(registry.all.map((m) => m.id), isNot(contains('qwen3-8b-q4_k_m')));
    // The 8B model lives in the optional section and resolves via byId.
    expect(registry.optional, hasLength(1));
    final model = registry.optional.single;
    expect(model.id, 'qwen3-8b-q4_k_m');
    expect(model.tier, 'xlarge');
    expect(model.recommendedTotalRamMb, 12288);
    expect(registry.byId('qwen3-8b-q4_k_m'), model);

    // Small device: blocked (red) with an honest RAM reason and the
    // largest fitting fallback from the default line-up.
    final small = engine.evaluateOptional(
      testDevice(totalRamMb: 8192, availableRamMb: 1300, freeStorageMb: 20000),
    );
    expect(small, hasLength(1));
    expect(small.single.model.id, 'qwen3-8b-q4_k_m');
    expect(small.single.status, CompatibilityStatus.blocked);
    expect(small.single.reason, 'ram_too_large');
    expect(small.single.fits, isFalse);
    expect(small.single.recommendedModel, isNotNull);
    expect(small.single.recommendedModel!.id, 'qwen3.5-0.8b-q4_k_m');

    // 12 GB class device: the same engine rates it recommended (green) —
    // no special-casing for the optional tier.
    final big = engine.evaluateOptional(
      testDevice(totalRamMb: 12288, availableRamMb: 8000, freeStorageMb: 20000),
    );
    expect(big, hasLength(1));
    expect(big.single.status, CompatibilityStatus.recommended);
    expect(big.single.reason, 'ok');
  });
}
