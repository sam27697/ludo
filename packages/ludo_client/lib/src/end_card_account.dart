// The end card's account strip (docs/PROTOCOL.md section 44.7), for a
// signed-in player only: one small line with what this game added to the
// record, and an "Add as friend" button for each other signed-in player of
// the game whose `friend_refs` entry came with `game_over`. A guest's end card
// never builds it.
//
// The points come from `GET /account/profile`, whose newest history entry is
// this game when its `verify_url` matches the one `game_over` carried. A
// record that is not there (a store failure, a retired seat, a server that
// records nothing) shows no line at all: the card stays as it was.

import 'dart:async';

import 'package:flutter/material.dart';

import '../l10n/gen/app_localizations.dart';
import 'account.dart';
import 'account_record.dart';
import 'code_ban_notice.dart' show RefusalNoticeMark;
import 'feedback.dart';
import 'theme.dart';

/// Another signed-in player of the finished game, with the ref that adds
/// them as a friend.
class EndCardFriendOffer {
  const EndCardFriendOffer({
    required this.seat,
    required this.name,
    required this.ref,
    required this.color,
  });

  final int seat;
  final String name;
  final String ref;
  final Color color;
}

/// How long the strip waits before asking for the record a second time,
/// when the first answer does not hold this game yet.
const Duration kEndCardRecordRetry = Duration(seconds: 2);

/// How long the strip takes to fade in; reduced motion shows it at once.
const Duration kEndCardStripFade = Duration(milliseconds: 300);

/// A game whose `verify_url` is empty matches a history entry only when the
/// entry is this recent.
const Duration kEndCardBlankUrlWindow = Duration(minutes: 5);

class EndCardAccountStrip extends StatefulWidget {
  const EndCardAccountStrip({
    super.key,
    required this.api,
    required this.verifyUrl,
    required this.offers,
    this.now = DateTime.now,
  });

  final AccountRecordApi api;

  /// The `verify_url` of this game's `game_over`.
  final String verifyUrl;

  final List<EndCardFriendOffer> offers;

  /// The clock the blank-url window is read on.
  final DateTime Function() now;

  @override
  State<EndCardAccountStrip> createState() => _EndCardAccountStripState();
}

enum _OfferState { idle, busy, added, gone, failed }

class _EndCardAccountStripState extends State<EndCardAccountStrip> {
  /// This game's entry, once the record holds it.
  GameRecordEntry? _entry;
  final Map<int, _OfferState> _offers = <int, _OfferState>{};
  Timer? _retry;

  @override
  void initState() {
    super.initState();
    unawaited(_fetch(retryOnMiss: true));
  }

  @override
  void dispose() {
    _retry?.cancel();
    super.dispose();
  }

  Future<void> _fetch({required bool retryOnMiss}) async {
    final RecordResult<AccountProfile> answer = await widget.api.profile();
    if (!mounted) {
      return;
    }
    final GameRecordEntry? entry = _match(answer.value);
    if (entry != null) {
      setState(() => _entry = entry);
      return;
    }
    // A miss is quiet: no line rather than a wrong one. Only a reachable
    // server that does not hold the game yet is asked once more.
    if (retryOnMiss && answer.ok) {
      _retry = Timer(kEndCardRecordRetry, () {
        unawaited(_fetch(retryOnMiss: false));
      });
    }
  }

  GameRecordEntry? _match(AccountProfile? profile) {
    if (profile == null || profile.history.isEmpty) {
      return null;
    }
    final GameRecordEntry newest = profile.history.first;
    if (newest.verifyUrl != widget.verifyUrl) {
      return null;
    }
    if (widget.verifyUrl.isEmpty) {
      final int age = widget.now().millisecondsSinceEpoch - newest.atMs;
      if (age < 0 || age > kEndCardBlankUrlWindow.inMilliseconds) {
        return null;
      }
    }
    return newest;
  }

  Future<void> _add(EndCardFriendOffer offer) async {
    final _OfferState state = _offers[offer.seat] ?? _OfferState.idle;
    if (state == _OfferState.busy ||
        state == _OfferState.added ||
        state == _OfferState.gone) {
      FeedbackScope.of(context).play(FeedbackCue.invalidTap);
      return;
    }
    FeedbackScope.of(context).play(FeedbackCue.tap);
    setState(() => _offers[offer.seat] = _OfferState.busy);
    final RecordResult<FriendEntry> answer = await widget.api.addByRef(
      offer.ref,
    );
    if (!mounted) {
      return;
    }
    final _OfferState next = answer.ok
        ? _OfferState.added
        : answer.problem == RecordProblem.noSuchFriend ||
              answer.problem == RecordProblem.signInAgain
        ? _OfferState.gone
        : _OfferState.failed;
    setState(() => _offers[offer.seat] = next);
    if (next != _OfferState.added) {
      FeedbackScope.of(context).play(FeedbackCue.invalidTap);
    }
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations loc = AppLocalizations.of(context);
    final GameRecordEntry? entry = _entry;
    final List<Widget> children = <Widget>[
      if (entry != null) _pointsLine(loc, entry),
      for (final EndCardFriendOffer offer in widget.offers)
        _offerButton(loc, offer),
    ];
    if (children.isEmpty) {
      return const SizedBox.shrink(key: Key('end-card-account-empty'));
    }
    final Widget column = Padding(
      padding: const EdgeInsets.only(top: kSpace3),
      child: Column(
        key: const Key('end-card-account'),
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          for (int i = 0; i < children.length; i++) ...<Widget>[
            if (i > 0) const SizedBox(height: kSpace2),
            children[i],
          ],
        ],
      ),
    );
    if (MediaQuery.disableAnimationsOf(context)) {
      return column;
    }
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration: kEndCardStripFade,
      curve: Curves.easeOut,
      builder: (BuildContext context, double t, Widget? child) =>
          Opacity(opacity: t, child: child),
      child: column,
    );
  }

  Widget _pointsLine(AppLocalizations loc, GameRecordEntry entry) {
    final TextTheme textTheme = Theme.of(context).textTheme;
    final bool gained = entry.placePoints > 0;
    return Semantics(
      liveRegion: true,
      child: Row(
        key: const Key('end-card-points'),
        mainAxisAlignment: MainAxisAlignment.center,
        children: <Widget>[
          ExcludeSemantics(
            child: Icon(
              gained ? Icons.star_rounded : Icons.bookmark_added_rounded,
              color: gained ? LudoColors.gold : LudoColors.inkMuted,
              size: 22,
            ),
          ),
          const SizedBox(width: kSpace1),
          Flexible(
            child: Text(
              gained
                  ? loc.endPointsGained(entry.placePoints)
                  : loc.endRecordSaved,
              key: const Key('end-card-points-text'),
              textAlign: TextAlign.center,
              style: textTheme.titleSmall?.copyWith(
                color: gained ? LudoColors.goldInk : LudoColors.inkMuted,
                fontWeight: gained ? FontWeight.w800 : FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _offerButton(AppLocalizations loc, EndCardFriendOffer offer) {
    final _OfferState state = _offers[offer.seat] ?? _OfferState.idle;
    final String label = switch (state) {
      _OfferState.idle || _OfferState.busy => loc.endAddFriend(offer.name),
      _OfferState.added => loc.endFriendAdded(offer.name),
      _OfferState.gone => loc.endFriendGone(offer.name),
      _OfferState.failed => loc.endFriendFailed(offer.name),
    };
    final Widget icon = switch (state) {
      _OfferState.busy => const SizedBox(
        width: 18,
        height: 18,
        child: CircularProgressIndicator(strokeWidth: 2),
      ),
      _OfferState.added => const Icon(Icons.check_circle_rounded),
      _OfferState.gone ||
      _OfferState.failed => const RefusalNoticeMark(size: 20),
      _OfferState.idle => Icon(
        Icons.person_add_alt_1_rounded,
        color: offer.color,
      ),
    };
    final bool done = state == _OfferState.added || state == _OfferState.gone;
    return Semantics(
      liveRegion: state != _OfferState.idle,
      child: OutlinedButton.icon(
        key: Key('end-card-add-friend-${offer.seat}'),
        onPressed: done ? null : () => _add(offer),
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(48, 48),
          foregroundColor: state == _OfferState.failed
              ? LudoColors.error
              : LudoColors.ink,
          side: BorderSide(
            color: state == _OfferState.idle
                ? offer.color
                : LudoColors.inkMuted.withValues(alpha: 0.5),
            width: 1.5,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(kRadiusControl),
          ),
        ),
        icon: icon,
        label: Text(label, textAlign: TextAlign.center),
      ),
    );
  }
}

/// The strip for the end card, or null when it has nothing to show: a guest,
/// a player with no key, or no seat of their own.
Widget? endCardAccountStripFor({
  required AccountService account,
  required String? gameId,
  required String? verifyUrl,
  required List<EndCardFriendOffer> offers,
  AccountRecordApi? api,
}) {
  if (!account.signedIn || account.accountKey == null || verifyUrl == null) {
    return null;
  }
  return EndCardAccountStrip(
    key: ValueKey<String>('end-card-account-${gameId ?? verifyUrl}'),
    api: api ?? AccountRecordApi(account),
    verifyUrl: verifyUrl,
    offers: offers,
  );
}
