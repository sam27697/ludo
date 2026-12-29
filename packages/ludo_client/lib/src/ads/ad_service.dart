// Ads (docs/PROTOCOL.md section 55, X330c): the one file that talks to the
// AdMob plugin. Everything else in the app sees [AdService], so tests and
// builds with ads off run [NoAdService] and never touch the SDK.
//
// Nothing here starts until the server's ads switch is on: home calls
// [AdService.prepare] only when `/app-notice` carries ad limits. Prepare asks
// Google's consent form first (shown only where the law asks for it) and
// starts the SDK only when consent allows ad requests.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';

import '../diag_log.dart';

/// Google's public test interstitial unit for Android. A release build that
/// shows real ads passes its own unit with
/// `--dart-define=ADMOB_INTERSTITIAL_ID=...`.
const String kTestInterstitialUnitId = 'ca-app-pub-3940256099942544/1033173712';

/// The interstitial unit this build asks for.
const String kInterstitialUnitId = String.fromEnvironment(
  'ADMOB_INTERSTITIAL_ID',
  defaultValue: kTestInterstitialUnitId,
);

/// A loaded interstitial is used within this time or dropped; Google keeps
/// one valid for an hour.
const Duration kInterstitialShelfLife = Duration(minutes: 55);

/// What the app asks of an ad network.
abstract class AdService {
  /// True when consent allows ad requests and the SDK has started.
  bool get ready;

  /// True while the player must be offered a way to change their consent
  /// choices (section 55, the Privacy choices button on home).
  ValueListenable<bool> get privacyChoicesNeeded;

  /// Gathers consent where needed and starts the SDK. Safe to call again;
  /// a second call while one runs waits for the same work.
  Future<void> prepare();

  /// Opens the consent form again so the player can change their choices.
  Future<void> showPrivacyChoices();

  /// Starts loading one interstitial if none is held. Never throws.
  void preloadInterstitial();

  /// Shows the held interstitial and completes once it is closed: true when
  /// one was shown, false when none was ready.
  Future<bool> showInterstitial();
}

/// Ads off: nothing is loaded or shown, and no consent is asked for.
class NoAdService implements AdService {
  NoAdService();

  final ValueNotifier<bool> _choices = ValueNotifier<bool>(false);

  @override
  bool get ready => false;

  @override
  ValueListenable<bool> get privacyChoicesNeeded => _choices;

  @override
  Future<void> prepare() async {}

  @override
  Future<void> showPrivacyChoices() async {}

  @override
  void preloadInterstitial() {}

  @override
  Future<bool> showInterstitial() async => false;
}

/// The app's ad service. main() sets [GoogleAdService] for real builds;
/// tests keep [NoAdService] or set a fake.
AdService adService = NoAdService();

/// AdMob through Google's own plugin, with its consent form.
class GoogleAdService implements AdService {
  GoogleAdService({this.unitId = kInterstitialUnitId, DateTime Function()? now})
    : _now = now ?? DateTime.now;

  final String unitId;
  final DateTime Function() _now;
  final ValueNotifier<bool> _choices = ValueNotifier<bool>(false);
  Future<void>? _preparing;
  bool _started = false;
  bool _loading = false;
  InterstitialAd? _held;
  DateTime? _heldAt;

  @override
  bool get ready => _started;

  @override
  ValueListenable<bool> get privacyChoicesNeeded => _choices;

  @override
  Future<void> prepare() {
    if (_started) {
      return Future<void>.value();
    }
    return _preparing ??= _prepare().whenComplete(() => _preparing = null);
  }

  Future<void> _prepare() async {
    try {
      await _updateConsentInfo();
      await _formIfRequired();
      await _readChoicesNeeded();
      if (!await ConsentInformation.instance.canRequestAds()) {
        diagI('ads', 'consent_blocks_requests');
        return;
      }
      await MobileAds.instance.updateRequestConfiguration(
        RequestConfiguration(maxAdContentRating: MaxAdContentRating.pg),
      );
      await MobileAds.instance.initialize();
      _started = true;
      diagI('ads', 'started');
    } catch (error) {
      diagW('ads', 'prepare_failed', <String, Object?>{
        'error': error.runtimeType.toString(),
      });
    }
  }

  Future<void> _updateConsentInfo() {
    final Completer<void> done = Completer<void>();
    ConsentInformation.instance.requestConsentInfoUpdate(
      ConsentRequestParameters(),
      () => done.complete(),
      (FormError error) =>
          done.completeError(StateError('consent info ${error.errorCode}')),
    );
    return done.future;
  }

  Future<void> _formIfRequired() {
    final Completer<void> done = Completer<void>();
    unawaited(
      ConsentForm.loadAndShowConsentFormIfRequired((FormError? error) {
        if (error != null) {
          diagW('ads', 'consent_form_error', <String, Object?>{
            'code': error.errorCode,
          });
        }
        if (!done.isCompleted) {
          done.complete();
        }
      }),
    );
    return done.future;
  }

  Future<void> _readChoicesNeeded() async {
    _choices.value =
        await ConsentInformation.instance
            .getPrivacyOptionsRequirementStatus() ==
        PrivacyOptionsRequirementStatus.required;
  }

  @override
  Future<void> showPrivacyChoices() async {
    final Completer<void> done = Completer<void>();
    try {
      unawaited(
        ConsentForm.showPrivacyOptionsForm((FormError? error) {
          if (error != null) {
            diagW('ads', 'privacy_form_error', <String, Object?>{
              'code': error.errorCode,
            });
          }
          if (!done.isCompleted) {
            done.complete();
          }
        }),
      );
      await done.future;
    } catch (error) {
      diagW('ads', 'privacy_form_failed', <String, Object?>{
        'error': error.runtimeType.toString(),
      });
    }
    if (!_started) {
      await prepare();
    }
  }

  @override
  void preloadInterstitial() {
    if (!_started || _loading) {
      return;
    }
    final DateTime? heldAt = _heldAt;
    if (_held != null &&
        heldAt != null &&
        _now().difference(heldAt) < kInterstitialShelfLife) {
      return;
    }
    _drop();
    _loading = true;
    try {
      InterstitialAd.load(
        adUnitId: unitId,
        request: const AdRequest(),
        adLoadCallback: InterstitialAdLoadCallback(
          onAdLoaded: (InterstitialAd ad) {
            _loading = false;
            _held = ad;
            _heldAt = _now();
          },
          onAdFailedToLoad: (LoadAdError error) {
            _loading = false;
            diagI('ads', 'load_failed', <String, Object?>{'code': error.code});
          },
        ),
      );
    } catch (error) {
      _loading = false;
      diagW('ads', 'load_threw', <String, Object?>{
        'error': error.runtimeType.toString(),
      });
    }
  }

  @override
  Future<bool> showInterstitial() async {
    final InterstitialAd? ad = _held;
    final DateTime? heldAt = _heldAt;
    _held = null;
    _heldAt = null;
    if (ad == null ||
        heldAt == null ||
        _now().difference(heldAt) >= kInterstitialShelfLife) {
      unawaited(ad?.dispose());
      return false;
    }
    final Completer<bool> closed = Completer<bool>();
    ad.fullScreenContentCallback = FullScreenContentCallback<InterstitialAd>(
      onAdDismissedFullScreenContent: (InterstitialAd shown) {
        unawaited(shown.dispose());
        if (!closed.isCompleted) {
          closed.complete(true);
        }
      },
      onAdFailedToShowFullScreenContent: (InterstitialAd failed, AdError e) {
        unawaited(failed.dispose());
        diagI('ads', 'show_failed', <String, Object?>{'code': e.code});
        if (!closed.isCompleted) {
          closed.complete(false);
        }
      },
    );
    try {
      await ad.show();
    } catch (error) {
      unawaited(ad.dispose());
      return false;
    }
    return closed.future;
  }

  void _drop() {
    unawaited(_held?.dispose());
    _held = null;
    _heldAt = null;
  }
}
