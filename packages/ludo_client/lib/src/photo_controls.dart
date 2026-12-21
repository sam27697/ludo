// The pieces of the photo UI both places share (section 51): the sheet that
// asks gallery or camera, the words for every way a photo can fail, and the
// guest's photo row in the name dialog, which keeps the photo on this phone
// only and says so.

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../l10n/gen/app_localizations.dart';
import 'code_ban_notice.dart' show RefusalNoticeMark;
import 'feedback.dart';
import 'home_brand.dart';
import 'home_style.dart';
import 'photo_avatar.dart';
import 'profile_photo.dart';
import 'theme.dart';

/// Asks where the photo comes from; null when the sheet was closed.
Future<PhotoSource?> showPhotoSourceSheet(BuildContext context) {
  return showHomeSheet<PhotoSource>(
    context,
    builder: (BuildContext sheetContext) => const _PhotoSourceSheet(),
  );
}

class _PhotoSourceSheet extends StatelessWidget {
  const _PhotoSourceSheet();

  @override
  Widget build(BuildContext context) {
    final AppLocalizations loc = AppLocalizations.of(context);
    final TextTheme textTheme = Theme.of(context).textTheme;
    Widget option(Key key, IconData icon, String label, PhotoSource source) {
      return Padding(
        padding: const EdgeInsets.only(top: kSpace2),
        child: HomeGoldFrame(
          child: TextButton.icon(
            key: key,
            onPressed: () {
              FeedbackScope.of(context).play(FeedbackCue.tap);
              Navigator.of(context).pop(source);
            },
            style: homeGoldButtonStyle(minimumSize: const Size(48, 52)),
            icon: Icon(icon),
            label: Text(label),
          ),
        ),
      );
    }

    return Padding(
      key: const Key('photo-source-sheet'),
      padding: const EdgeInsets.fromLTRB(kSpace4, kSpace4, kSpace4, kSpace5),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Semantics(
            header: true,
            child: Text(
              loc.photoSourceTitle,
              textAlign: TextAlign.center,
              style: textTheme.titleLarge?.copyWith(
                color: HomeColors.night,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(height: kSpace2),
          option(
            const Key('photo-source-gallery'),
            Icons.photo_library_rounded,
            loc.photoFromGallery,
            PhotoSource.gallery,
          ),
          option(
            const Key('photo-source-camera'),
            Icons.photo_camera_rounded,
            loc.photoFromCamera,
            PhotoSource.camera,
          ),
        ],
      ),
    );
  }
}

/// The words for a picture that could not be made into a photo.
String photoPrepareText(AppLocalizations loc, PhotoPrepareProblem problem) {
  return switch (problem) {
    PhotoPrepareProblem.unreadable => loc.photoErrorUnreadable,
    PhotoPrepareProblem.encodeFailed => loc.photoErrorBad,
    PhotoPrepareProblem.tooLarge => loc.photoErrorTooLarge,
  };
}

/// The words for each refusal of section 51.9.
String photoProblemText(AppLocalizations loc, PhotoProblem problem) {
  return switch (problem) {
    PhotoProblem.photoOff => loc.photoErrorOff,
    PhotoProblem.badPhoto => loc.photoErrorBad,
    PhotoProblem.tooLarge => loc.photoErrorTooLarge,
    PhotoProblem.rateLimited => loc.photoErrorRateLimited,
    PhotoProblem.signInAgain => loc.profileSignInAgainTitle,
    PhotoProblem.signInOff => loc.profileSignInOff,
    PhotoProblem.storeFailed => loc.photoErrorStore,
    PhotoProblem.offline => loc.profileOffline,
    PhotoProblem.failed => loc.profileFailed,
  };
}

/// Opens the picker for [source]; the bytes, null when the player backed
/// out, or an error when the picker or camera could not open.
Future<({Uint8List? bytes, bool failed})> pickPhotoBytes(
  PhotoSource source,
) async {
  try {
    return (bytes: await photoPicker(source), failed: false);
  } on Object catch (error, stack) {
    FlutterError.reportError(
      FlutterErrorDetails(
        exception: error,
        stack: stack,
        library: 'profile photo',
        context: ErrorDescription('opening the photo picker'),
      ),
    );
    return (bytes: null, failed: true);
  }
}

/// A status line under the photo buttons: a spinner while busy, a mark and
/// words when refused, a tick when done. Never colour alone.
class PhotoStatusLine extends StatelessWidget {
  const PhotoStatusLine({
    super.key,
    required this.text,
    this.busy = false,
    this.refusal = false,
  });

  final String text;
  final bool busy;
  final bool refusal;

  @override
  Widget build(BuildContext context) {
    final TextTheme textTheme = Theme.of(context).textTheme;
    final Widget mark;
    if (busy) {
      mark = const SizedBox(
        width: 18,
        height: 18,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    } else if (refusal) {
      mark = const RefusalNoticeMark(size: 20);
    } else {
      mark = const ExcludeSemantics(
        child: Icon(
          Icons.check_circle_rounded,
          color: HomeColors.violet,
          size: 20,
        ),
      );
    }
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: <Widget>[
        mark,
        const SizedBox(width: kSpace2),
        Flexible(
          child: Semantics(
            liveRegion: true,
            child: Text(
              text,
              style: textTheme.bodyMedium?.copyWith(
                color: refusal ? LudoColors.error : HomeColors.night,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// The guest's photo in the name dialog: the photo kept on this phone, a
/// button to choose one and one to remove it, and words saying it is never
/// sent. Nothing here makes a request.
class DevicePhotoRow extends StatefulWidget {
  const DevicePhotoRow({super.key, required this.name, this.store});

  /// The name typed so far, for the letter when there is no photo.
  final String name;

  /// The store; null uses the app's [devicePhotoStore].
  final DevicePhotoStore? store;

  @override
  State<DevicePhotoRow> createState() => _DevicePhotoRowState();
}

class _DevicePhotoRowState extends State<DevicePhotoRow> {
  DevicePhotoStore get _store => widget.store ?? devicePhotoStore;

  bool _busy = false;
  ({String text, bool refusal})? _line;

  Future<void> _choose() async {
    if (_busy) {
      FeedbackScope.of(context).play(FeedbackCue.invalidTap);
      return;
    }
    FeedbackScope.of(context).play(FeedbackCue.tap);
    final AppLocalizations loc = AppLocalizations.of(context);
    final PhotoSource? source = await showPhotoSourceSheet(context);
    if (source == null || !mounted) {
      return;
    }
    final ({Uint8List? bytes, bool failed}) picked = await pickPhotoBytes(
      source,
    );
    if (!mounted) {
      return;
    }
    final Uint8List? bytes = picked.bytes;
    if (bytes == null) {
      if (picked.failed) {
        FeedbackScope.of(context).play(FeedbackCue.invalidTap);
        setState(() => _line = (text: loc.photoErrorPick, refusal: true));
      }
      return;
    }
    setState(() {
      _busy = true;
      _line = null;
    });
    final PreparedPhoto prepared = await preparePhoto(bytes);
    if (!mounted) {
      return;
    }
    final Uint8List? photo = prepared.bytes;
    if (photo == null) {
      FeedbackScope.of(context).play(FeedbackCue.invalidTap);
      setState(() {
        _busy = false;
        _line = (text: photoPrepareText(loc, prepared.problem!), refusal: true);
      });
      return;
    }
    await _store.save(photo);
    if (!mounted) {
      return;
    }
    setState(() {
      _busy = false;
      _line = (text: loc.photoSavedOnDevice, refusal: false);
    });
  }

  Future<void> _remove() async {
    if (_busy) {
      FeedbackScope.of(context).play(FeedbackCue.invalidTap);
      return;
    }
    FeedbackScope.of(context).play(FeedbackCue.tap);
    final AppLocalizations loc = AppLocalizations.of(context);
    await _store.clear();
    if (!mounted) {
      return;
    }
    setState(() => _line = (text: loc.photoRemoved, refusal: false));
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations loc = AppLocalizations.of(context);
    final TextTheme textTheme = Theme.of(context).textTheme;
    final ({String text, bool refusal})? line = _line;
    return ListenableBuilder(
      listenable: _store,
      builder: (BuildContext context, Widget? _) {
        final Uint8List? bytes = _store.bytes;
        return Column(
          key: const Key('device-photo-row'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              children: <Widget>[
                PhotoAvatar(
                  key: const Key('device-photo-avatar'),
                  name: widget.name,
                  size: 48,
                  bytes: bytes,
                ),
                const SizedBox(width: kSpace2),
                Expanded(
                  child: Wrap(
                    spacing: kSpace1,
                    runSpacing: kSpace1,
                    children: <Widget>[
                      TextButton.icon(
                        key: const Key('device-photo-choose'),
                        onPressed: _choose,
                        style: TextButton.styleFrom(
                          foregroundColor: HomeColors.violet,
                          minimumSize: const Size(48, 48),
                        ),
                        icon: const Icon(Icons.add_a_photo_rounded, size: 20),
                        label: Text(
                          bytes == null ? loc.photoAdd : loc.photoChange,
                        ),
                      ),
                      if (bytes != null)
                        TextButton.icon(
                          key: const Key('device-photo-remove'),
                          onPressed: _remove,
                          style: TextButton.styleFrom(
                            foregroundColor: HomeColors.violet,
                            minimumSize: const Size(48, 48),
                          ),
                          icon: const Icon(Icons.delete_outline, size: 20),
                          label: Text(loc.photoRemove),
                        ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: kSpace1),
            Text(
              loc.photoGuestNote,
              key: const Key('device-photo-note'),
              style: textTheme.bodySmall?.copyWith(color: HomeColors.night),
            ),
            if (_busy) ...<Widget>[
              const SizedBox(height: kSpace2),
              PhotoStatusLine(text: loc.photoPreparing, busy: true),
            ] else if (line != null) ...<Widget>[
              const SizedBox(height: kSpace2),
              PhotoStatusLine(
                key: const Key('device-photo-line'),
                text: line.text,
                refusal: line.refusal,
              ),
            ],
          ],
        );
      },
    );
  }
}
