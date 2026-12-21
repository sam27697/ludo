// A round avatar: the player's photo when there is one (section 51), else
// the first letter of the name on a violet disc, else a person. It is meant
// to sit inside a LevelAvatarFrame, which clips it round and speaks the
// level; the avatar itself is quiet for TalkBack, because every place that
// shows it already says the name beside it.
//
// A photo from the server is fetched once per address and kept by Flutter's
// image cache at the size it is drawn ([cacheWidth]); the address changes
// whenever the photo does (section 51.7 item 6), so a cached one is never
// stale. While it loads, or if it cannot be loaded, the letter shows.

import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'home_brand.dart';
import 'profile_photo.dart';
import 'theme.dart';

class PhotoAvatar extends StatelessWidget {
  const PhotoAvatar({
    super.key,
    required this.name,
    required this.size,
    this.origin,
    this.photo,
    this.bytes,
    this.letterSize,
  });

  /// The name whose first letter stands in for a photo.
  final String name;

  /// The avatar's diameter in logical pixels.
  final double size;

  /// The server the photo id lives on; needed for [photo].
  final Uri? origin;

  /// A photo id from the server (section 51.1 item 6).
  final String? photo;

  /// A photo kept on this device; wins over [photo].
  final Uint8List? bytes;

  /// The letter's size; null keeps the theme's.
  final double? letterSize;

  @override
  Widget build(BuildContext context) {
    final Widget letter = LetterAvatar(name: name, letterSize: letterSize);
    final int cache = (size * MediaQuery.devicePixelRatioOf(context))
        .ceil()
        .clamp(1, 1024);
    final Uint8List? local = bytes;
    final Uri? origin = this.origin;
    final Uri? url = origin == null ? null : photoUrl(origin, photo);
    final Widget child;
    if (local != null) {
      child = Image.memory(
        local,
        key: const Key('photo-avatar-image'),
        width: size,
        height: size,
        fit: BoxFit.cover,
        cacheWidth: cache,
        gaplessPlayback: true,
        errorBuilder: (BuildContext _, Object _, StackTrace? _) => letter,
      );
    } else if (url != null) {
      child = Image.network(
        url.toString(),
        key: const Key('photo-avatar-image'),
        width: size,
        height: size,
        fit: BoxFit.cover,
        cacheWidth: cache,
        gaplessPlayback: true,
        frameBuilder: (
          BuildContext _,
          Widget image,
          int? frame,
          bool syncLoaded,
        ) => frame == null && !syncLoaded ? letter : image,
        errorBuilder: (BuildContext _, Object _, StackTrace? _) => letter,
      );
    } else {
      child = letter;
    }
    return ExcludeSemantics(
      child: SizedBox(
        width: size,
        height: size,
        child: ClipOval(child: child),
      ),
    );
  }
}

/// A violet disc with the first letter of [name], or a person when there is
/// no name. [letterSize] null keeps the theme's size.
class LetterAvatar extends StatelessWidget {
  const LetterAvatar({super.key, required this.name, this.letterSize});

  final String name;
  final double? letterSize;

  @override
  Widget build(BuildContext context) {
    final String trimmed = name.trim();
    return DecoratedBox(
      key: const Key('photo-avatar-letter'),
      decoration: const BoxDecoration(
        shape: BoxShape.circle,
        color: HomeColors.violet,
      ),
      child: Center(
        child: trimmed.isEmpty
            ? const Icon(Icons.person, color: LudoColors.actionOn)
            : Text(
                trimmed.characters.first.toUpperCase(),
                style: TextStyle(
                  color: LudoColors.actionOn,
                  fontSize: letterSize,
                  fontWeight: FontWeight.w700,
                ),
              ),
      ),
    );
  }
}
