// Modal sheet displaying the room's invite link as a large, high-contrast QR
// code so friends sitting across a table can scan it with their phone camera.
// No camera or scanner lives in this app.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../l10n/gen/app_localizations.dart';
import 'theme.dart';

/// Opens the room QR code sheet for [link] and [code].
Future<void> showLobbyQrSheet(
  BuildContext context, {
  required String link,
  required String code,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: LudoColors.paperElevated,
    barrierColor: LudoColors.ink.withValues(alpha: 0.45),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
    ),
    builder: (BuildContext sheetContext) {
      return LobbyQrSheet(link: link, code: code);
    },
  );
}

/// High-contrast QR sheet for same-table room invites.
/// Uses pure black modules on pure white with a generous quiet zone so another
/// phone's camera scans reliably across a table.
class LobbyQrSheet extends StatelessWidget {
  const LobbyQrSheet({super.key, required this.link, required this.code});

  /// Full room invite URL encoded into the QR matrix.
  final String link;

  /// Human-readable room code shown beneath the QR code.
  final String code;

  /// Minimum square size of the QR code widget so it scans across a table.
  static const double minQrSize = 200;

  /// Upper bound on QR code size on wide screens.
  static const double maxQrSize = 260;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations loc = AppLocalizations.of(context);
    final TextTheme textTheme = Theme.of(context).textTheme;
    final double availableWidth =
        MediaQuery.sizeOf(context).width - 2 * kSpace6 - 2 * kSpace4;
    final double qrSize = math.min(
      maxQrSize,
      math.max(minQrSize, availableWidth),
    );

    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        child: Padding(
          key: const Key('lobby-qr-sheet'),
          padding: const EdgeInsets.fromLTRB(
            kSpace5,
            kSpace4,
            kSpace5,
            kSpace5,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      loc.lobbyQrTitle,
                      key: const Key('lobby-qr-title'),
                      style: textTheme.titleLarge?.copyWith(
                        color: LudoColors.ink,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  IconButton(
                    key: const Key('lobby-qr-close'),
                    style: IconButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    tooltip: MaterialLocalizations.of(context)
                        .closeButtonTooltip,
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              const SizedBox(height: kSpace1),
              Text(
                loc.lobbyQrSubtitle,
                style: textTheme.bodyMedium?.copyWith(
                  color: LudoColors.inkMuted,
                ),
              ),
              const SizedBox(height: kSpace4),
              Center(
                child: Container(
                  key: const Key('lobby-qr-code-box'),
                  padding: const EdgeInsets.all(kSpace3),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(kRadiusControl),
                    border: Border.all(
                      color: LudoColors.inkMuted.withValues(alpha: 0.25),
                    ),
                  ),
                  child: Semantics(
                    key: const Key('lobby-qr-semantics'),
                    image: true,
                    label: loc.lobbyQrSemantics(code),
                    child: ExcludeSemantics(
                      child: QrImageView(
                        key: const Key('lobby-qr-image'),
                        data: link,
                        version: QrVersions.auto,
                        size: qrSize,
                        errorCorrectionLevel: QrErrorCorrectLevel.M,
                        backgroundColor: Colors.white,
                        padding: const EdgeInsets.all(16),
                        eyeStyle: const QrEyeStyle(
                          eyeShape: QrEyeShape.square,
                          color: Colors.black,
                        ),
                        dataModuleStyle: const QrDataModuleStyle(
                          dataModuleShape: QrDataModuleShape.square,
                          color: Colors.black,
                        ),
                        gapless: true,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: kSpace4),
              Text(
                loc.lobbyRoomCodeLabel,
                textAlign: TextAlign.center,
                style: textTheme.labelMedium?.copyWith(
                  color: LudoColors.inkMuted,
                ),
              ),
              const SizedBox(height: kSpace1),
              Directionality(
                textDirection: TextDirection.ltr,
                child: Text(
                  code,
                  key: const Key('lobby-qr-room-code'),
                  textAlign: TextAlign.center,
                  style: textTheme.headlineSmall?.copyWith(
                    color: LudoColors.ink,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 3,
                    fontFeatures: const <FontFeature>[
                      FontFeature.tabularFigures(),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
