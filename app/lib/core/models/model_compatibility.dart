import '../device/device_probe.dart';
import 'model_registry.dart';

/// Traffic-light verdict of a [ModelCompatibility] evaluation.
enum CompatibilityStatus { recommended, tight, blocked }

/// The full RAM/storage calculation for one model on one device.
///
/// RAM formula (all values in MB):
/// `fileSizeMb * 1.05 + ctx * kvBytesPerToken + runtimeOverheadMb +
/// osAudioBufferMb`. Storage formula: `fileSizeMb * 1.25 + 256` (download
/// plus staging headroom).
///
/// The OS/audio buffer is a soft reserve: a model whose own footprint
/// (weights + KV cache + runtime) fits into the available RAM but whose
/// total including the reserve does not is [CompatibilityStatus.tight],
/// not blocked. A model is only blocked when its own footprint exceeds
/// the available RAM or the storage does not fit.
///
/// Why the reserve is soft (yellow) and not a hard gate (red): the
/// reserve is not memory the model itself needs — it is the headroom the
/// operating system and the app's own audio pipeline (recitation
/// playback, TTS/STT) need to keep running alongside inference. Eating
/// into it does not make the model unrunnable; it raises the risk that
/// Android reclaims the app or stutters audio under load. Blocking the
/// model outright would lie about that: the honest verdict is "runs,
/// but tight" (yellow), with the eaten reserve visible in the breakdown
/// ([ModelCompatibility.ramHeadroomMb] goes negative). Only the model's
/// own footprint is a physical limit — above the available RAM the
/// process cannot hold its weights and cache at all, so that (and only
/// that, plus missing storage) is red.
class ModelCompatibility {
  const ModelCompatibility({
    required this.model,
    required this.ctx,
    required this.weightsMb,
    required this.kvCacheMb,
    required this.runtimeOverheadMb,
    required this.osAudioBufferMb,
    required this.requiredRamMb,
    required this.storageRequiredMb,
    required this.status,
    required this.reason,
    required this.ramHeadroomMb,
    required this.storageOk,
    required this.suggestedCtx,
    required this.recommendedModel,
  });

  final ModelSpec model;

  /// Context size the calculation was run with (default or override).
  final int ctx;

  final double weightsMb;
  final double kvCacheMb;
  final double runtimeOverheadMb;
  final double osAudioBufferMb;

  /// Total RAM requirement including the OS/audio reserve.
  final double requiredRamMb;

  /// Free storage the download needs (file plus staging headroom).
  final double storageRequiredMb;

  final CompatibilityStatus status;

  /// Machine-readable reason: `ok`, `ram_tight`, `ram_too_large` or
  /// `storage_insufficient`.
  final String reason;

  /// `availableRamMb - requiredRamMb`; negative when the reserve is eaten.
  final double ramHeadroomMb;

  final bool storageOk;

  /// Largest smaller context option worth trying, when not recommended.
  final int? suggestedCtx;

  /// Largest fitting alternative model, when this model is blocked.
  final ModelSpec? recommendedModel;

  bool get fits => status != CompatibilityStatus.blocked;
  bool get isBlocked => status == CompatibilityStatus.blocked;
  bool get isTight => status == CompatibilityStatus.tight;

  /// i18n key of the status label (`models.recommended` etc.).
  String get statusKey => switch (status) {
        CompatibilityStatus.recommended => 'models.recommended',
        CompatibilityStatus.tight => 'models.tight',
        CompatibilityStatus.blocked => 'models.blocked',
      };

  ModelCompatibility withRecommendedModel(ModelSpec? fallback) {
    return ModelCompatibility(
      model: model,
      ctx: ctx,
      weightsMb: weightsMb,
      kvCacheMb: kvCacheMb,
      runtimeOverheadMb: runtimeOverheadMb,
      osAudioBufferMb: osAudioBufferMb,
      requiredRamMb: requiredRamMb,
      storageRequiredMb: storageRequiredMb,
      status: status,
      reason: reason,
      ramHeadroomMb: ramHeadroomMb,
      storageOk: storageOk,
      suggestedCtx: suggestedCtx,
      recommendedModel: fallback,
    );
  }
}

/// Device-profile warnings for one model on one device, on top of the
/// traffic-light verdict. These are honest observations about the
/// measured device, not verdicts: a warning never changes
/// [CompatibilityStatus], it tells the user what to expect.
enum DeviceWarning {
  /// The device's total RAM is below the total RAM the model's registry
  /// entry recommends (for the 8B class: the 12 GB device class). The
  /// model may still fit and run — the class figure is the vendor-style
  /// planning value the registry ships, not a measured minimum.
  belowRecommendedTotalRam,

  /// The measured thermal status is at least moderate: the system is
  /// already warm, so sustained inference may be throttled by the OS.
  /// The status itself is measured; the throttling is an expectation,
  /// not a measurement.
  thermalElevated,

  /// Android flags this as a low-RAM device: the system kills
  /// background processes more aggressively, so large models may be
  /// stopped early even when the raw numbers fit.
  lowRamDevice,
}

/// Evaluates registry models against a device's RAM and storage.
class ModelCompatibilityEngine {
  ModelCompatibilityEngine(this.registry);

  final ModelRegistry registry;

  /// Headroom (MB) below which a fitting model counts as tight (yellow).
  static const double tightHeadroomMb = 100;

  /// Thermal status (Android `PowerManager` scale: 0 none, 1 light,
  /// 2 moderate, 3 severe, …) from which a thermal warning is shown.
  static const int thermalWarningLevel = 2;

  /// Device-profile warnings for [model] on [device], derived only from
  /// the measured [DeviceSpecs] and the model's own registry planning
  /// values. Order is stable: RAM class, thermal, low-RAM flag.
  List<DeviceWarning> deviceWarnings(ModelSpec model, DeviceSpecs device) {
    return [
      if (device.totalRamMb < model.recommendedTotalRamMb)
        DeviceWarning.belowRecommendedTotalRam,
      if (device.thermalStatus >= thermalWarningLevel)
        DeviceWarning.thermalElevated,
      if (device.isLowRamDevice) DeviceWarning.lowRamDevice,
    ];
  }

  double _requiredRamMb(ModelSpec model, int ctx) =>
      model.fileSizeMb * 1.05 +
      ctx * model.kvBytesPerToken +
      model.runtimeOverheadMb +
      model.osAudioBufferMb;

  ModelCompatibility _assess(
    ModelSpec model,
    DeviceSpecs device, {
    int? ctxOverride,
  }) {
    final ctx = ctxOverride ?? model.ctxDefault;
    final weightsMb = model.fileSizeMb * 1.05;
    final kvCacheMb = ctx * model.kvBytesPerToken;
    final requiredRamMb =
        weightsMb + kvCacheMb + model.runtimeOverheadMb + model.osAudioBufferMb;
    // The model's own footprint, without the OS/audio reserve.
    final ownFootprintMb =
        weightsMb + kvCacheMb + model.runtimeOverheadMb;
    final storageRequiredMb = model.fileSizeMb * 1.25 + 256;
    final storageOk = device.freeStorageMb >= storageRequiredMb;
    final headroomMb = device.availableRamMb - requiredRamMb;

    final CompatibilityStatus status;
    final String reason;
    if (!storageOk) {
      status = CompatibilityStatus.blocked;
      reason = 'storage_insufficient';
    } else if (ownFootprintMb > device.availableRamMb) {
      status = CompatibilityStatus.blocked;
      reason = 'ram_too_large';
    } else if (requiredRamMb > device.availableRamMb ||
        headroomMb < tightHeadroomMb) {
      status = CompatibilityStatus.tight;
      reason = 'ram_tight';
    } else {
      status = CompatibilityStatus.recommended;
      reason = 'ok';
    }

    int? suggestedCtx;
    if (status != CompatibilityStatus.recommended) {
      for (final option in model.ctxOptions) {
        if (option < ctx && (suggestedCtx == null || option > suggestedCtx)) {
          suggestedCtx = option;
        }
      }
    }

    return ModelCompatibility(
      model: model,
      ctx: ctx,
      weightsMb: weightsMb,
      kvCacheMb: kvCacheMb,
      runtimeOverheadMb: model.runtimeOverheadMb,
      osAudioBufferMb: model.osAudioBufferMb,
      requiredRamMb: requiredRamMb,
      storageRequiredMb: storageRequiredMb,
      status: status,
      reason: reason,
      ramHeadroomMb: headroomMb,
      storageOk: storageOk,
      suggestedCtx: suggestedCtx,
      recommendedModel: null,
    );
  }

  /// Full evaluation; for a blocked model this also resolves the largest
  /// fitting fallback model from the registry.
  ModelCompatibility evaluate(
    ModelSpec model,
    DeviceSpecs device, {
    int? ctxOverride,
  }) {
    final result = _assess(
      model,
      device,
      ctxOverride: ctxOverride,
    );
    if (!result.isBlocked) return result;
    ModelSpec? fallback;
    for (final candidate in registry.all) {
      if (candidate.id == model.id) continue;
      if (!_assess(candidate, device).fits) continue;
      if (fallback == null || candidate.fileSizeMb > fallback.fileSizeMb) {
        fallback = candidate;
      }
    }
    return fallback == null ? result : result.withRecommendedModel(fallback);
  }

  List<ModelCompatibility> evaluateAll(DeviceSpecs device) {
    return [
      for (final model in registry.all) evaluate(model, device),
    ];
  }

  /// Evaluations for the optional tiers ([ModelRegistry.optional], e.g.
  /// the 8B class). They are rated with the exact same rules as the
  /// default line-up; a blocked optional model falls back to the largest
  /// fitting model of the default line-up, like any other model.
  List<ModelCompatibility> evaluateOptional(DeviceSpecs device) {
    return [
      for (final model in registry.optional) evaluate(model, device),
    ];
  }

  /// All registry models that are not blocked on this device, in registry
  /// order.
  List<ModelSpec> fittingModels(DeviceSpecs device) {
    return [
      for (final model in registry.all)
        if (_assess(model, device).fits) model,
    ];
  }

  /// The context size to actually run [model] with on [device]: the largest
  /// option not exceeding the model's default whose full RAM requirement
  /// (including the OS/audio reserve) fits into the available RAM. Falls
  /// back to the smallest option when nothing fits completely.
  int selectCtx(ModelSpec model, DeviceSpecs device) {
    final options = [...model.ctxOptions]..sort();
    for (final ctx in options.reversed) {
      if (ctx > model.ctxDefault) continue;
      if (_requiredRamMb(model, ctx) <= device.availableRamMb) return ctx;
    }
    return options.first;
  }
}
