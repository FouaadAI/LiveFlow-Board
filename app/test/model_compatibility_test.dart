import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/models/model_compatibility.dart';
import 'package:liveflow/core/models/model_registry.dart';

import 'test_helpers.dart';

/// Fixture models (Phase 2 decoupling): the engine-logic tests run
/// against these in-code registries, NOT against the shipped
/// `assets/data/model_registry.json`. Adding, removing or re-pricing a
/// production model must not break the logic tests; the production
/// file is covered by the contract group at the bottom, which asserts
/// only invariants that hold for any future registry.
ModelSpec fixtureModel({
  required String id,
  required String tier,
  required double fileSizeMb,
  required int minFreeRamMb,
  required int recommendedTotalRamMb,
  required int ctxDefault,
  required List<int> ctxOptions,
  required double kvBytesPerToken,
  required double runtimeOverheadMb,
  required double osAudioBufferMb,
  String? packId,
}) {
  return ModelSpec(
    id: id,
    name: id,
    family: 'fixture',
    tier: tier,
    fileSizeMb: fileSizeMb,
    minFreeRamMb: minFreeRamMb,
    recommendedTotalRamMb: recommendedTotalRamMb,
    ctxDefault: ctxDefault,
    ctxOptions: ctxOptions,
    quant: 'Q4_K_M',
    kvBytesPerToken: kvBytesPerToken,
    runtimeOverheadMb: runtimeOverheadMb,
    osAudioBufferMb: osAudioBufferMb,
    downloadUrls: ['https://example.invalid/$id.gguf'],
    sha256: 'a' * 64,
    fileName: '$id.gguf',
    license: 'test',
    source: 'fixture',
    packId: packId,
  );
}

ModelRegistry fixtureRegistry() => ModelRegistry(
      models: [
        fixtureModel(
          id: 'fixture-ultra',
          tier: 'ultra_light',
          fileSizeMb: 640,
          minFreeRamMb: 768,
          recommendedTotalRamMb: 2048,
          ctxDefault: 2048,
          ctxOptions: [1024, 2048],
          kvBytesPerToken: 0.03125,
          runtimeOverheadMb: 160,
          osAudioBufferMb: 320,
        ),
        fixtureModel(
          id: 'fixture-light',
          tier: 'light',
          fileSizeMb: 1000,
          minFreeRamMb: 1024,
          recommendedTotalRamMb: 3072,
          ctxDefault: 2048,
          ctxOptions: [1024, 2048],
          kvBytesPerToken: 0.05,
          runtimeOverheadMb: 200,
          osAudioBufferMb: 384,
        ),
        fixtureModel(
          id: 'fixture-balanced',
          tier: 'balanced',
          fileSizeMb: 1478,
          minFreeRamMb: 2048,
          recommendedTotalRamMb: 4096,
          ctxDefault: 4096,
          ctxOptions: [2048, 4096, 8192],
          kvBytesPerToken: 0.0625,
          runtimeOverheadMb: 350,
          osAudioBufferMb: 512,
          packId: 'model.fixture-balanced',
        ),
        fixtureModel(
          id: 'fixture-large',
          tier: 'large',
          fileSizeMb: 2600,
          minFreeRamMb: 3072,
          recommendedTotalRamMb: 6144,
          ctxDefault: 4096,
          ctxOptions: [1024, 2048, 4096],
          kvBytesPerToken: 0.125,
          runtimeOverheadMb: 400,
          osAudioBufferMb: 512,
        ),
      ],
      optionalModels: [
        fixtureModel(
          id: 'fixture-8b',
          tier: 'xlarge',
          fileSizeMb: 4900,
          minFreeRamMb: 6144,
          recommendedTotalRamMb: 12288,
          ctxDefault: 4096,
          ctxOptions: [2048, 4096],
          kvBytesPerToken: 0.25,
          runtimeOverheadMb: 600,
          osAudioBufferMb: 768,
        ),
      ],
    );

void main() {
  group('engine logic (fixture registry)', () {
    late ModelRegistry registry;
    late ModelCompatibilityEngine engine;

    setUp(() {
      registry = fixtureRegistry();
      engine = ModelCompatibilityEngine(registry);
    });

    test('fixture registry resolves ids, pack and direct-download models', () {
      expect(registry.byId('fixture-balanced')!.packId, 'model.fixture-balanced');
      expect(registry.byId('fixture-ultra')!.isDirectDownload, isTrue);
      expect(registry.byId('missing'), isNull);
      expect(registry.byId(null), isNull);
    });

    test('RAM formula = weights + KV cache + runtime overhead + OS/audio buffer', () {
      final model = registry.byId('fixture-balanced')!;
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

    test('soft reserve: eating into the OS/audio buffer is yellow, not red', () {
      // Own footprint (weights + KV + runtime) fits, but own + reserve
      // exceeds the available RAM: the documented soft-reserve rule
      // must rate this tight, never blocked.
      final model = registry.byId('fixture-ultra')!;
      final own = model.fileSizeMb * 1.05 +
          model.ctxDefault * model.kvBytesPerToken +
          model.runtimeOverheadMb;
      final compat = engine.evaluate(
        model,
        testDevice(availableRamMb: own + model.osAudioBufferMb / 2),
      );
      expect(compat.status, CompatibilityStatus.tight);
      expect(compat.reason, 'ram_tight');
      expect(compat.fits, isTrue);
      expect(compat.ramHeadroomMb, lessThan(0));
    });

    test('green: enough RAM and storage -> recommended', () {
      final model = registry.byId('fixture-balanced')!;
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
      expect(compat.statusKey, 'models.recommended');
    });

    test('yellow: tight RAM -> tight with concrete lower ctx suggestion', () {
      final model = registry.byId('fixture-ultra')!;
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
      final model = registry.byId('fixture-balanced')!;
      final device = testDevice(totalRamMb: 8192, availableRamMb: 1300, freeStorageMb: 20000);
      final compat = engine.evaluate(model, device);
      expect(compat.status, CompatibilityStatus.blocked);
      expect(compat.reason, 'ram_too_large');
      expect(compat.fits, isFalse);
      expect(compat.recommendedModel, isNotNull);
      expect(compat.recommendedModel!.tier, 'ultra_light');
      expect(compat.recommendedModel!.id, 'fixture-ultra');
    });

    test('a blocked verdict only ever suggests local alternatives — no cloud path exists', () {
      final model = registry.byId('fixture-balanced')!;
      final device = testDevice(totalRamMb: 8192, availableRamMb: 1300, freeStorageMb: 20000);
      final compat = engine.evaluate(model, device);
      expect(compat.isBlocked, isTrue);
      // The only way forward the engine offers is a smaller LOCAL model
      // that itself evaluates as fitting on this device.
      expect(compat.recommendedModel, isNotNull);
      expect(engine.evaluate(compat.recommendedModel!, device).fits, isTrue);
    });

    test('storage shortage blocks the model even with plenty of RAM', () {
      final model = registry.byId('fixture-balanced')!;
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
      final model = registry.byId('fixture-large')!;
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
      expect(all, hasLength(registry.all.length));
      expect(all.first.model.tier, 'ultra_light');
      final fitting = engine.fittingModels(device);
      expect(fitting.map((m) => m.id), contains('fixture-ultra'));
      expect(fitting.map((m) => m.id), isNot(contains('fixture-large')));
    });

    test('optional tier: rated by the same engine, out of the default line-up', () {
      expect(registry.all.map((m) => m.id), isNot(contains('fixture-8b')));
      final model = registry.optional.single;
      expect(model.recommendedTotalRamMb, 12288);
      expect(registry.byId('fixture-8b'), model);

      // Small device: blocked (red) with an honest RAM reason and the
      // largest fitting fallback from the default line-up.
      final small = engine.evaluateOptional(
        testDevice(totalRamMb: 8192, availableRamMb: 1300, freeStorageMb: 20000),
      );
      expect(small, hasLength(1));
      expect(small.single.status, CompatibilityStatus.blocked);
      expect(small.single.reason, 'ram_too_large');
      expect(small.single.fits, isFalse);
      expect(small.single.recommendedModel, isNotNull);
      expect(small.single.recommendedModel!.id, 'fixture-ultra');

      // 12 GB class device: the same engine rates it recommended
      // (green) — no special-casing for the optional tier.
      final big = engine.evaluateOptional(
        testDevice(totalRamMb: 12288, availableRamMb: 8000, freeStorageMb: 20000),
      );
      expect(big, hasLength(1));
      expect(big.single.status, CompatibilityStatus.recommended);
      expect(big.single.reason, 'ok');
    });

    group('device warnings', () {
      test('12 GB warning: total RAM below the model recommendation', () {
        final model = registry.byId('fixture-8b')!;
        final warnings = engine.deviceWarnings(
          model,
          testDevice(totalRamMb: 8192, availableRamMb: 8000),
        );
        expect(warnings, contains(DeviceWarning.belowRecommendedTotalRam));
        final ok = engine.deviceWarnings(
          model,
          testDevice(totalRamMb: 12288, availableRamMb: 8000),
        );
        expect(ok, isNot(contains(DeviceWarning.belowRecommendedTotalRam)));
      });

      test('thermal warning starts at the moderate level', () {
        final model = registry.byId('fixture-ultra')!;
        expect(
          engine.deviceWarnings(model, testDevice(thermalStatus: 1)),
          isNot(contains(DeviceWarning.thermalElevated)),
        );
        expect(
          engine.deviceWarnings(model, testDevice(thermalStatus: 2)),
          contains(DeviceWarning.thermalElevated),
        );
        expect(
          engine.deviceWarnings(model, testDevice(thermalStatus: 5)),
          contains(DeviceWarning.thermalElevated),
        );
      });

      test('low-RAM device flag warns independently of the numbers', () {
        final model = registry.byId('fixture-ultra')!;
        final warnings = engine.deviceWarnings(
          model,
          testDevice(isLowRamDevice: true),
        );
        expect(warnings, [DeviceWarning.lowRamDevice]);
      });

      test('a plain device produces no warnings', () {
        final model = registry.byId('fixture-ultra')!;
        expect(engine.deviceWarnings(model, testDevice()), isEmpty);
      });
    });
  });

  group('production registry contract', () {
    late ModelRegistry registry;
    late ModelCompatibilityEngine engine;

    setUpAll(() {
      final raw = jsonDecode(
        File('assets/data/model_registry.json').readAsStringSync(),
      );
      registry = ModelRegistry.fromJson(raw as Map<String, dynamic>);
      engine = ModelCompatibilityEngine(registry);
    });

    test('every shipped model carries valid planning values', () {
      expect(registry.all, isNotEmpty);
      final ids = <String>{};
      for (final model in [...registry.all, ...registry.optional]) {
        expect(ids.add(model.id), isTrue, reason: 'duplicate id ${model.id}');
        expect(model.fileSizeMb, greaterThan(0), reason: model.id);
        expect(model.minFreeRamMb, greaterThan(0), reason: model.id);
        expect(
          model.recommendedTotalRamMb,
          greaterThanOrEqualTo(model.minFreeRamMb),
          reason: model.id,
        );
        expect(model.ctxOptions, isNotEmpty, reason: model.id);
        expect(model.ctxOptions, contains(model.ctxDefault), reason: model.id);
        expect(model.quant, isNotEmpty, reason: model.id);
        expect(model.downloadUrls, isNotEmpty, reason: model.id);
        expect(
          RegExp(r'^[a-f0-9]{64}$').hasMatch(model.sha256),
          isTrue,
          reason: model.id,
        );
        expect(registry.byId(model.id), model, reason: model.id);
      }
      expect(registry.byId('missing'), isNull);
    });

    test('the 8B class lives in optional_models with a 12 GB recommendation', () {
      expect(registry.optional, isNotEmpty);
      final flagship = registry.optional.where(
        (m) => m.recommendedTotalRamMb >= 12288,
      );
      expect(flagship, isNotEmpty);
      expect(registry.all, isNot(contains(flagship.first)));
    });

    test('the flagship is green on a device that meets its recommendation', () {
      final flagship = registry.optional.firstWhere(
        (m) => m.recommendedTotalRamMb >= 12288,
      );
      final compat = engine.evaluate(
        flagship,
        testDevice(
          totalRamMb: flagship.recommendedTotalRamMb.toDouble(),
          availableRamMb: flagship.recommendedTotalRamMb.toDouble(),
          freeStorageMb: 200000,
        ),
      );
      expect(compat.status, CompatibilityStatus.recommended);
    });

    test('evaluateAll/evaluateOptional cover exactly the shipped lists', () {
      final device = testDevice();
      expect(engine.evaluateAll(device), hasLength(registry.all.length));
      expect(
        engine.evaluateOptional(device),
        hasLength(registry.optional.length),
      );
    });
  });
}
