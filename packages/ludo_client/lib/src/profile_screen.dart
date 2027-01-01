// The signed-in player's record (docs/PROTOCOL.md section 44.7): name, level
// with a ring to the next level, points, wins, losses and games, the friend
// code and friend list, and the games played, newest first, each with a link
// to check it. Reached only from the round button home shows while signed
// in; a guest never sees it.
//
// It wears home's sky and cards. Every refusal is a line with a mark and
// words, never colour alone, and a pull from the top loads it all again.
//
// Section 51: the avatar shows the player's photo, with buttons to set or
// remove it, friends show theirs, and one button opens the weekly league.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../l10n/gen/app_localizations.dart';
import 'account.dart';
import 'account_record.dart';
import 'code_ban_notice.dart' show RefusalNoticeMark;
import 'directional_icon.dart';
import 'feedback.dart';
import 'google_mark.dart';
import 'hidden_players.dart';
import 'home_brand.dart';
import 'home_style.dart';
import 'league_screen.dart';
import 'level_frame.dart';
import 'photo_avatar.dart';
import 'photo_controls.dart';
import 'player_sheet.dart';
import 'profile_photo.dart';
import 'system_bars.dart';
import 'theme.dart';
import 'verify_link.dart';

/// Opens the profile screen over [account].
Future<void> openProfileScreen(
  BuildContext context, {
  required AccountService account,
}) {
  return Navigator.of(context).push<void>(
    MaterialPageRoute<void>(
      builder: (BuildContext _) => ProfileScreen(account: account),
    ),
  );
}

/// How long the level ring takes to fill; reduced motion fills it at once.
const Duration kProfileRingFill = Duration(milliseconds: 700);

class ProfileScreen extends StatefulWidget {
  const ProfileScreen({
    super.key,
    required this.account,
    this.api,
    this.photoApi,
    this.shareText,
    this.openUrl,
  });

  final AccountService account;

  /// The record routes; null builds one over [account].
  final AccountRecordApi? api;

  /// The photo routes; null builds one over [account].
  final PhotoApi? photoApi;

  /// Stands in for the share sheet (tests); null uses `SharePlus`.
  final Future<void> Function(String text)? shareText;

  /// Stands in for opening a verify page, the report mail or the rules page
  /// (tests); null opens them outside the app.
  final Future<bool> Function(Uri url)? openUrl;

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

/// A short line under the friend field: what the last add or remove did.
class _FriendLine {
  const _FriendLine(this.text, {required this.refusal});

  final String text;
  final bool refusal;
}

class _ProfileScreenState extends State<ProfileScreen> {
  late final AccountRecordApi _api =
      widget.api ?? AccountRecordApi(widget.account);
  late final PhotoApi _photoApi = widget.photoApi ?? PhotoApi(widget.account);
  final TextEditingController _code = TextEditingController();

  bool _loading = true;
  AccountProfile? _profile;
  RecordProblem? _problem;
  List<FriendEntry>? _friends;
  RecordProblem? _friendsProblem;
  bool _adding = false;
  bool _signingIn = false;
  final Set<String> _removing = <String>{};
  _FriendLine? _friendLine;
  int _loadRun = 0;

  /// What the photo buttons are doing: null when idle.
  String? _photoBusy;

  /// What the last photo change did.
  _FriendLine? _photoLine;

  @override
  void initState() {
    super.initState();
    hiddenPlayers.addListener(_hiddenChanged);
    unawaited(_load());
  }

  @override
  void dispose() {
    _code.dispose();
    hiddenPlayers.removeListener(_hiddenChanged);
    super.dispose();
  }

  void _hiddenChanged() {
    if (mounted) {
      // A line written before the change may still carry the name.
      setState(() => _friendLine = null);
    }
  }

  /// The name to show for [friend]: never the real one of a hidden player.
  String _shownName(AppLocalizations loc, FriendEntry friend) =>
      hiddenPlayers.isHidden(name: friend.name, photo: friend.photo)
      ? loc.hiddenPlayer
      : friend.name;

  void _openPlayer(FriendEntry friend) {
    FeedbackScope.of(context).play(FeedbackCue.tap);
    unawaited(
      showPlayerSheet(
        context,
        name: friend.name,
        level: friend.level,
        origin: widget.account.origin,
        place: PlayerPlace.friends,
        photo: friend.photo,
        openUrl: widget.openUrl,
      ),
    );
  }

  Future<void> _load() async {
    final int run = ++_loadRun;
    // The first load runs from initState, already showing the spinner. A
    // later one with nothing on screen shows it again; one with a record on
    // screen keeps it there under the pull spinner.
    if (run > 1 && _profile == null) {
      setState(() => _loading = true);
    }
    // Read before any row is drawn, so a hidden photo never shows.
    final Future<void> hidden = hiddenPlayers.load();
    final List<Object> answers = await Future.wait<Object>(<Future<Object>>[
      _api.profile(),
      _api.friends(),
    ]);
    await hidden;
    if (!mounted || run != _loadRun) {
      return;
    }
    final RecordResult<AccountProfile> profile =
        answers[0] as RecordResult<AccountProfile>;
    final RecordResult<List<FriendEntry>> friends =
        answers[1] as RecordResult<List<FriendEntry>>;
    setState(() {
      _loading = false;
      if (profile.ok) {
        _profile = profile.value;
        _problem = null;
      } else {
        _problem = profile.problem;
        // A dead key or switched-off accounts hide what was shown; a lost
        // connection keeps the last good record on screen under the line.
        if (_problem == RecordProblem.signInAgain ||
            _problem == RecordProblem.signInOff) {
          _profile = null;
        }
      }
      if (friends.ok) {
        _friends = friends.value;
        _friendsProblem = null;
      } else {
        _friendsProblem = friends.problem;
      }
    });
    if (!profile.ok) {
      FeedbackScope.of(context).play(FeedbackCue.invalidTap);
    }
  }

  Future<void> _signInAgain() async {
    if (_signingIn) {
      FeedbackScope.of(context).play(FeedbackCue.invalidTap);
      return;
    }
    FeedbackScope.of(context).play(FeedbackCue.tap);
    setState(() => _signingIn = true);
    final AccountOutcome outcome = await widget.account.signIn();
    if (!mounted) {
      return;
    }
    setState(() => _signingIn = false);
    switch (outcome) {
      case AccountOutcome.ok:
        await _load();
      case AccountOutcome.cancelled:
        break;
      case AccountOutcome.failed:
        FeedbackScope.of(context).play(FeedbackCue.invalidTap);
        setState(() => _problem = RecordProblem.offline);
      case AccountOutcome.unavailable:
        FeedbackScope.of(context).play(FeedbackCue.invalidTap);
        setState(() => _problem = RecordProblem.signInOff);
    }
  }

  Future<void> _addByCode() async {
    final AppLocalizations loc = AppLocalizations.of(context);
    if (_adding) {
      FeedbackScope.of(context).play(FeedbackCue.invalidTap);
      return;
    }
    FeedbackScope.of(context).play(FeedbackCue.tap);
    setState(() {
      _adding = true;
      _friendLine = null;
    });
    final RecordResult<FriendEntry> answer = await _api.addByCode(_code.text);
    if (!mounted) {
      return;
    }
    final FriendEntry? friend = answer.value;
    setState(() {
      _adding = false;
      if (friend != null) {
        _code.clear();
        final List<FriendEntry> list = <FriendEntry>[...?_friends];
        if (!list.any((FriendEntry f) => f.id == friend.id)) {
          list.add(friend);
        }
        _friends = list;
        _friendLine = _FriendLine(
          loc.profileFriendAdded(_shownName(loc, friend)),
          refusal: false,
        );
      } else {
        _friendLine = _FriendLine(
          _problemText(loc, answer.problem!),
          refusal: true,
        );
      }
    });
    if (friend == null) {
      FeedbackScope.of(context).play(FeedbackCue.invalidTap);
      if (answer.problem == RecordProblem.signInAgain) {
        setState(() {
          _problem = RecordProblem.signInAgain;
          _profile = null;
        });
      }
    }
  }

  Future<void> _remove(FriendEntry friend) async {
    final AppLocalizations loc = AppLocalizations.of(context);
    if (_removing.contains(friend.id)) {
      FeedbackScope.of(context).play(FeedbackCue.invalidTap);
      return;
    }
    FeedbackScope.of(context).play(FeedbackCue.tap);
    setState(() {
      _removing.add(friend.id);
      _friendLine = null;
    });
    final RecordResult<bool> answer = await _api.remove(friend.id);
    if (!mounted) {
      return;
    }
    setState(() {
      _removing.remove(friend.id);
      if (answer.ok) {
        _friends = <FriendEntry>[
          for (final FriendEntry f in _friends ?? const <FriendEntry>[])
            if (f.id != friend.id) f,
        ];
        _friendLine = _FriendLine(
          loc.profileFriendRemoved(_shownName(loc, friend)),
          refusal: false,
        );
      } else {
        _friendLine = _FriendLine(
          _problemText(loc, answer.problem!),
          refusal: true,
        );
      }
    });
    if (!answer.ok) {
      FeedbackScope.of(context).play(FeedbackCue.invalidTap);
    }
  }

  /// Picks a picture, makes it the photo of section 51.2 and sends it.
  Future<void> _changePhoto() async {
    if (_photoBusy != null) {
      FeedbackScope.of(context).play(FeedbackCue.invalidTap);
      return;
    }
    FeedbackScope.of(context).play(FeedbackCue.tap);
    final AppLocalizations loc = AppLocalizations.of(context);
    final bool agreed = await ensurePhotoRules(
      context,
      origin: widget.account.origin,
      openUrl: widget.openUrl,
    );
    if (!agreed || !mounted) {
      return;
    }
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
        _photoRefused(loc.photoErrorPick);
      }
      return;
    }
    setState(() {
      _photoBusy = loc.photoPreparing;
      _photoLine = null;
    });
    final PreparedPhoto prepared = await preparePhoto(bytes);
    if (!mounted) {
      return;
    }
    final Uint8List? photo = prepared.bytes;
    if (photo == null) {
      _photoRefused(photoPrepareText(loc, prepared.problem!));
      return;
    }
    setState(() => _photoBusy = loc.photoUploading);
    final PhotoResult<String> answer = await _photoApi.upload(photo);
    if (!mounted) {
      return;
    }
    final String? id = answer.value;
    if (id == null) {
      _photoProblem(loc, answer.problem!);
      return;
    }
    // The device keeps a copy for home's name chip.
    unawaited(devicePhotoStore.save(photo));
    setState(() {
      _photoBusy = null;
      _profile = _profile?.withPhoto(id);
      _photoLine = _FriendLine(loc.photoSaved, refusal: false);
    });
  }

  /// Removes the photo on the server and its copy on this phone.
  Future<void> _removePhoto() async {
    if (_photoBusy != null) {
      FeedbackScope.of(context).play(FeedbackCue.invalidTap);
      return;
    }
    FeedbackScope.of(context).play(FeedbackCue.tap);
    final AppLocalizations loc = AppLocalizations.of(context);
    setState(() {
      _photoBusy = loc.photoRemoving;
      _photoLine = null;
    });
    final PhotoResult<bool> answer = await _photoApi.remove();
    if (!mounted) {
      return;
    }
    if (!answer.ok) {
      _photoProblem(loc, answer.problem!);
      return;
    }
    unawaited(devicePhotoStore.clear());
    setState(() {
      _photoBusy = null;
      _profile = _profile?.withPhoto(null);
      _photoLine = _FriendLine(loc.photoRemoved, refusal: false);
    });
  }

  void _photoRefused(String text) {
    FeedbackScope.of(context).play(FeedbackCue.invalidTap);
    setState(() {
      _photoBusy = null;
      _photoLine = _FriendLine(text, refusal: true);
    });
  }

  void _photoProblem(AppLocalizations loc, PhotoProblem problem) {
    _photoRefused(photoProblemText(loc, problem));
    if (problem == PhotoProblem.signInAgain) {
      setState(() {
        _problem = RecordProblem.signInAgain;
        _profile = null;
      });
    }
  }

  void _openLeague() {
    FeedbackScope.of(context).play(FeedbackCue.tap);
    unawaited(
      openLeagueScreen(
        context,
        account: widget.account,
        api: _api,
        openUrl: widget.openUrl,
      ),
    );
  }

  Future<void> _shareCode(String code) async {
    final AppLocalizations loc = AppLocalizations.of(context);
    final String text = loc.profileShareCodeText(code);
    try {
      final Future<void> Function(String text)? custom = widget.shareText;
      if (custom != null) {
        await custom(text);
      } else {
        await SharePlus.instance.share(ShareParams(text: text));
      }
    } catch (error, stackTrace) {
      debugPrint('profile share failed, copying the code: $error\n$stackTrace');
      await Clipboard.setData(ClipboardData(text: code));
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(loc.lobbyLinkCopied)));
    }
  }

  Future<void> _openGame(String raw) async {
    final Uri? parsed = Uri.tryParse(raw);
    if (parsed == null ||
        !(parsed.isScheme('https') || parsed.isScheme('http'))) {
      FeedbackScope.of(context).play(FeedbackCue.invalidTap);
      return;
    }
    final Uri uri = verifyUriFor(parsed, Localizations.localeOf(context));
    bool opened = false;
    try {
      final Future<bool> Function(Uri url)? custom = widget.openUrl;
      opened = custom != null
          ? await custom(uri)
          : await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (error, stackTrace) {
      debugPrint('profile verify open failed: $error\n$stackTrace');
    }
    if (!opened && mounted) {
      FeedbackScope.of(context).play(FeedbackCue.invalidTap);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AppLocalizations.of(context).profileFailed)),
      );
    }
  }

  String _problemText(AppLocalizations loc, RecordProblem problem) {
    return switch (problem) {
      RecordProblem.signInAgain => loc.profileSignInAgainTitle,
      RecordProblem.signInOff => loc.profileSignInOff,
      RecordProblem.rateLimited => loc.profileRateLimited,
      RecordProblem.offline => loc.profileOffline,
      RecordProblem.noSuchFriend => loc.profileCodeNotFound,
      RecordProblem.badFriend => loc.profileCodeBad,
      RecordProblem.friendsFull => loc.profileFriendsFull,
      RecordProblem.failed => loc.profileFailed,
    };
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations loc = AppLocalizations.of(context);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: systemBarsFor(Brightness.dark),
      child: Theme(
        data: homeTheme(Theme.of(context)),
        child: Scaffold(
          key: const Key('profile-screen'),
          backgroundColor: HomeColors.skyMid,
          body: HomeBackdrop(
            child: SafeArea(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  _topBar(loc),
                  Expanded(
                    child: RefreshIndicator(
                      key: const Key('profile-refresh'),
                      onRefresh: _load,
                      color: HomeColors.violet,
                      child: Align(
                        alignment: Alignment.topCenter,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 520),
                          child: ListView(
                            key: const Key('profile-list'),
                            physics: const AlwaysScrollableScrollPhysics(),
                            padding: const EdgeInsets.fromLTRB(
                              kSpace4,
                              kSpace2,
                              kSpace4,
                              kSpace7,
                            ),
                            children: _body(loc),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _topBar(AppLocalizations loc) {
    final TextTheme textTheme = Theme.of(context).textTheme;
    final String back = MaterialLocalizations.of(context).backButtonTooltip;
    return Padding(
      padding: const EdgeInsets.fromLTRB(kSpace2, kSpace2, kSpace2, 0),
      child: Row(
        children: <Widget>[
          HomeGoldFrame(
            radius: kHomeRadiusPill,
            tone: HomeTone.glass,
            child: IconButton(
              key: const Key('profile-back'),
              onPressed: () {
                FeedbackScope.of(context).play(FeedbackCue.tap);
                Navigator.of(context).maybePop();
              },
              style: homeGoldIconStyle(),
              tooltip: back,
              icon: const DirectionalIcon(Icons.arrow_back_rounded),
            ),
          ),
          Expanded(
            child: Semantics(
              header: true,
              child: Text(
                loc.profileTitle,
                textAlign: TextAlign.center,
                style: textTheme.titleLarge?.copyWith(
                  color: HomeColors.onSky,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
          const SizedBox(width: 48),
        ],
      ),
    );
  }

  List<Widget> _body(AppLocalizations loc) {
    if (_loading) {
      return <Widget>[
        const SizedBox(height: kSpace7),
        Center(
          child: Semantics(
            key: const Key('profile-loading'),
            label: loc.profileLoading,
            child: const CircularProgressIndicator(color: HomeColors.onSky),
          ),
        ),
      ];
    }
    final AccountProfile? profile = _profile;
    final RecordProblem? problem = _problem;
    if (profile == null) {
      return <Widget>[_problemCard(loc, problem ?? RecordProblem.failed)];
    }
    return <Widget>[
      if (problem != null) ...<Widget>[
        _problemCard(loc, problem),
        const SizedBox(height: kSpace3),
      ],
      _summaryCard(loc, profile),
      const SizedBox(height: kSpace3),
      _friendsCard(loc, profile),
      const SizedBox(height: kSpace5),
      _heading(loc.profileHistoryTitle),
      const SizedBox(height: kSpace2),
      if (profile.history.isEmpty)
        _emptyHistory(loc)
      else
        for (int i = 0; i < profile.history.length; i++) ...<Widget>[
          if (i > 0) const SizedBox(height: kSpace2),
          _GameRow(
            key: Key('profile-game-$i'),
            entry: profile.history[i],
            onCheck: _openGame,
          ),
        ],
    ];
  }

  Widget _heading(String text) {
    return Semantics(
      header: true,
      child: Text(
        text,
        style: Theme.of(context).textTheme.titleMedium
            ?.copyWith(color: HomeColors.onSky, fontWeight: FontWeight.w700),
      ),
    );
  }

  Widget _card({Key? key, required Widget child}) {
    return HomeGoldFrame(
      key: key,
      tone: HomeTone.card,
      radius: 20,
      child: Padding(padding: const EdgeInsets.all(kSpace4), child: child),
    );
  }

  Widget _problemCard(AppLocalizations loc, RecordProblem problem) {
    final TextTheme textTheme = Theme.of(context).textTheme;
    final bool signIn = problem == RecordProblem.signInAgain;
    final String title = signIn
        ? loc.profileSignInAgainTitle
        : _problemText(loc, problem);
    return _card(
      key: Key('profile-problem-${problem.name}'),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              const RefusalNoticeMark(size: 22),
              const SizedBox(width: kSpace2),
              Flexible(
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    title,
                    textAlign: TextAlign.center,
                    style: textTheme.titleSmall?.copyWith(
                      color: HomeColors.night,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ],
          ),
          if (signIn) ...<Widget>[
            const SizedBox(height: kSpace2),
            Text(
              loc.profileSignInAgainBody,
              textAlign: TextAlign.center,
              style: textTheme.bodyMedium?.copyWith(color: HomeColors.night),
            ),
          ],
          const SizedBox(height: kSpace3),
          if (signIn)
            HomeGoldFrame(
              strong: true,
              child: TextButton.icon(
                key: const Key('profile-sign-in-again'),
                onPressed: _signInAgain,
                style: homeGoldButtonStyle(minimumSize: const Size(48, 52)),
                icon: _signingIn
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const GoogleMark(size: 20),
                label: Text(loc.accountSignInButton),
              ),
            )
          else if (problem != RecordProblem.signInOff)
            HomeGoldFrame(
              child: TextButton.icon(
                key: const Key('profile-retry'),
                onPressed: () {
                  FeedbackScope.of(context).play(FeedbackCue.tap);
                  unawaited(_load());
                },
                style: homeGoldButtonStyle(minimumSize: const Size(48, 48)),
                icon: const Icon(Icons.refresh_rounded),
                label: Text(loc.profileRetry),
              ),
            ),
        ],
      ),
    );
  }

  Widget _summaryCard(AppLocalizations loc, AccountProfile profile) {
    final TextTheme textTheme = Theme.of(context).textTheme;
    final int nextLevel = profile.level + 1;
    final String toNext = loc.profileToNextLevel(
      profile.pointsToNextLevel,
      nextLevel,
    );
    return _card(
      key: const Key('profile-summary'),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          // The player's avatar in the frame for their level. The level and
          // the way to the next one are spoken by the ring below, so the
          // frame stays quiet for TalkBack.
          Center(
            child: LevelAvatarFrame(
              key: const Key('profile-avatar'),
              level: profile.level,
              avatarSize: 64,
              excludeSemantics: true,
              child: PhotoAvatar(
                name: profile.name,
                size: 64,
                origin: widget.account.origin,
                photo: profile.photo,
                letterSize: kTypeTitle,
              ),
            ),
          ),
          const SizedBox(height: kSpace2),
          _photoControls(loc, profile),
          const SizedBox(height: kSpace3),
          if (profile.name.isNotEmpty)
            Text(
              profile.name,
              key: const Key('profile-name'),
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: textTheme.titleLarge?.copyWith(
                color: HomeColors.night,
                fontWeight: FontWeight.w700,
              ),
            ),
          const SizedBox(height: kSpace3),
          Semantics(
            key: const Key('profile-level'),
            label:
                '${loc.profileLevel(profile.level)}, '
                '${loc.profilePoints(profile.points)}, $toNext',
            excludeSemantics: true,
            child: Column(
              children: <Widget>[
                Center(
                  child: _LevelRing(
                    progress: profile.levelProgress,
                    label: loc.profileLevel(profile.level),
                  ),
                ),
                const SizedBox(height: kSpace3),
                Text(
                  loc.profilePoints(profile.points),
                  key: const Key('profile-points'),
                  textAlign: TextAlign.center,
                  style: textTheme.titleMedium?.copyWith(
                    color: HomeColors.night,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: kSpace1),
                Text(
                  toNext,
                  key: const Key('profile-to-next'),
                  textAlign: TextAlign.center,
                  style: textTheme.bodyMedium?.copyWith(
                    color: HomeColors.night.withValues(alpha: 0.75),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: kSpace4),
          Semantics(
            key: const Key('profile-counts'),
            label: loc.profileCountsSpoken(
              profile.wins,
              profile.losses,
              profile.games,
            ),
            excludeSemantics: true,
            child: Row(
              children: <Widget>[
                _counter(
                  const Key('profile-wins'),
                  Icons.emoji_events_rounded,
                  profile.wins,
                  loc.profileWinsLabel,
                ),
                const SizedBox(width: kSpace2),
                _counter(
                  const Key('profile-losses'),
                  Icons.replay_rounded,
                  profile.losses,
                  loc.profileLossesLabel,
                ),
                const SizedBox(width: kSpace2),
                _counter(
                  const Key('profile-games'),
                  Icons.casino_rounded,
                  profile.games,
                  loc.profileGamesLabel,
                ),
              ],
            ),
          ),
          const SizedBox(height: kSpace4),
          // The one way into the weekly league (section 51.3).
          HomeGoldFrame(
            strong: true,
            child: TextButton.icon(
              key: const Key('profile-league'),
              onPressed: _openLeague,
              style: homeGoldButtonStyle(minimumSize: const Size(48, 52)),
              icon: const Icon(Icons.leaderboard_rounded),
              label: Text(loc.leagueOpen),
            ),
          ),
        ],
      ),
    );
  }

  /// The photo buttons under the avatar, who sees the photo, and what the
  /// last change did.
  Widget _photoControls(AppLocalizations loc, AccountProfile profile) {
    final TextTheme textTheme = Theme.of(context).textTheme;
    final bool has = profile.photo != null;
    final bool busy = _photoBusy != null;
    final _FriendLine? line = _photoLine;
    final ButtonStyle style = TextButton.styleFrom(
      foregroundColor: HomeColors.violet,
      minimumSize: const Size(48, 48),
    );
    return Column(
      key: const Key('profile-photo'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Wrap(
          alignment: WrapAlignment.center,
          spacing: kSpace2,
          children: <Widget>[
            TextButton.icon(
              key: const Key('profile-photo-change'),
              onPressed: busy ? null : _changePhoto,
              style: style,
              icon: const Icon(Icons.add_a_photo_rounded, size: 20),
              label: Text(has ? loc.photoChange : loc.photoAdd),
            ),
            if (has)
              TextButton.icon(
                key: const Key('profile-photo-remove'),
                onPressed: busy ? null : _removePhoto,
                style: style,
                icon: const Icon(Icons.delete_outline, size: 20),
                label: Text(loc.photoRemove),
              ),
          ],
        ),
        Text(
          loc.photoSignedInNote,
          textAlign: TextAlign.center,
          style: textTheme.bodySmall?.copyWith(
            color: HomeColors.night.withValues(alpha: 0.8),
          ),
        ),
        if (busy) ...<Widget>[
          const SizedBox(height: kSpace2),
          PhotoStatusLine(
            key: const Key('profile-photo-busy'),
            text: _photoBusy!,
            busy: true,
          ),
        ] else if (line != null) ...<Widget>[
          const SizedBox(height: kSpace2),
          PhotoStatusLine(
            key: const Key('profile-photo-line'),
            text: line.text,
            refusal: line.refusal,
          ),
        ],
      ],
    );
  }

  Widget _counter(Key key, IconData icon, int value, String label) {
    final TextTheme textTheme = Theme.of(context).textTheme;
    final String number = MaterialLocalizations.of(context)
        .formatDecimal(value);
    return Expanded(
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: HomeColors.lilac.withValues(alpha: 0.35),
          borderRadius: BorderRadius.circular(kRadiusControl),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: kSpace3),
          child: Column(
            children: <Widget>[
              Icon(icon, color: HomeColors.violet, size: 22),
              const SizedBox(height: kSpace1),
              Text(
                number,
                key: key,
                style: textTheme.titleLarge?.copyWith(
                  color: HomeColors.night,
                  fontWeight: FontWeight.w700,
                ),
              ),
              Text(
                label,
                textAlign: TextAlign.center,
                style: textTheme.bodySmall?.copyWith(color: HomeColors.night),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _friendsCard(AppLocalizations loc, AccountProfile profile) {
    final TextTheme textTheme = Theme.of(context).textTheme;
    final List<FriendEntry>? friends = _friends;
    final _FriendLine? line = _friendLine;
    return _card(
      key: const Key('profile-friends'),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Semantics(
            header: true,
            child: Text(
              loc.profileFriendsTitle,
              style: textTheme.titleMedium?.copyWith(
                color: HomeColors.night,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(height: kSpace3),
          Row(
            children: <Widget>[
              Expanded(
                child: MergeSemantics(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        loc.profileFriendCode,
                        style: textTheme.bodySmall?.copyWith(
                          color: HomeColors.night,
                        ),
                      ),
                      // The code is Latin letters and digits in either
                      // language, so it always reads left to right.
                      Directionality(
                        textDirection: TextDirection.ltr,
                        child: Text(
                          profile.friendCode,
                          key: const Key('profile-friend-code'),
                          style: textTheme.titleLarge?.copyWith(
                            color: HomeColors.violet,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 2,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              HomeGoldFrame(
                child: TextButton.icon(
                  key: const Key('profile-share-code'),
                  onPressed: () {
                    FeedbackScope.of(context).play(FeedbackCue.tap);
                    unawaited(_shareCode(profile.friendCode));
                  },
                  style: homeGoldButtonStyle(minimumSize: const Size(48, 48)),
                  icon: const Icon(Icons.share_rounded),
                  label: Text(loc.profileShareCode),
                ),
              ),
            ],
          ),
          const SizedBox(height: kSpace3),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Expanded(
                child: TextField(
                  key: const Key('profile-code-field'),
                  controller: _code,
                  textCapitalization: TextCapitalization.characters,
                  autocorrect: false,
                  enableSuggestions: false,
                  maxLength: 12,
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => _addByCode(),
                  decoration: InputDecoration(
                    hintText: loc.profileAddFriendHint,
                    counterText: '',
                    filled: true,
                    fillColor: HomeColors.sheet,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(kRadiusControl),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: kSpace2),
              HomeGoldFrame(
                strong: true,
                child: Semantics(
                  button: true,
                  label: loc.profileAddFriendSpoken,
                  excludeSemantics: true,
                  onTap: _addByCode,
                  child: TextButton.icon(
                    key: const Key('profile-add-friend'),
                    onPressed: _addByCode,
                    style: homeGoldButtonStyle(minimumSize: const Size(48, 56)),
                    icon: _adding
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.person_add_alt_1_rounded),
                    label: Text(loc.profileAddFriend),
                  ),
                ),
              ),
            ],
          ),
          if (line != null) ...<Widget>[
            const SizedBox(height: kSpace2),
            _lineRow(
              const Key('profile-friend-line'),
              line.text,
              refusal: line.refusal,
            ),
          ],
          const SizedBox(height: kSpace3),
          if (friends == null && _friendsProblem != null)
            _lineRow(
              const Key('profile-friends-problem'),
              _problemText(loc, _friendsProblem!),
              refusal: true,
            )
          else if (friends == null || friends.isEmpty)
            Text(
              loc.profileFriendsEmpty,
              key: const Key('profile-friends-empty'),
              textAlign: TextAlign.center,
              style: textTheme.bodyMedium?.copyWith(
                color: HomeColors.night.withValues(alpha: 0.8),
              ),
            )
          else
            for (final FriendEntry friend in friends) _friendRow(loc, friend),
        ],
      ),
    );
  }

  Widget _lineRow(Key key, String text, {required bool refusal}) {
    final TextTheme textTheme = Theme.of(context).textTheme;
    return Row(
      key: key,
      children: <Widget>[
        if (refusal)
          const RefusalNoticeMark(size: 20)
        else
          const ExcludeSemantics(
            child: Icon(
              Icons.check_circle_rounded,
              color: HomeColors.violet,
              size: 20,
            ),
          ),
        const SizedBox(width: kSpace2),
        Expanded(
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

  Widget _friendRow(AppLocalizations loc, FriendEntry friend) {
    final TextTheme textTheme = Theme.of(context).textTheme;
    final bool busy = _removing.contains(friend.id);
    final bool hidden = hiddenPlayers.isHidden(
      name: friend.name,
      photo: friend.photo,
    );
    final String name = _shownName(loc, friend);
    void open() => _openPlayer(friend);
    final Widget player = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 48),
      child: HiddenChangeFade(
        hidden: hidden,
        child: Row(
          children: <Widget>[
            // The row's words already say the level, so the frame is quiet.
            LevelAvatarFrame(
              key: Key('profile-friend-frame-${friend.id}'),
              level: friend.level,
              avatarSize: 40,
              excludeSemantics: true,
              child: PhotoAvatar(
                name: name,
                size: 40,
                origin: widget.account.origin,
                photo: hidden ? null : friend.photo,
              ),
            ),
            const SizedBox(width: kSpace3),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.titleSmall?.copyWith(
                      color: HomeColors.night,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(
                    loc.profileLevel(friend.level),
                    style: textTheme.bodySmall?.copyWith(
                      color: HomeColors.night,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    return Padding(
      key: Key('profile-friend-${friend.id}'),
      padding: const EdgeInsets.only(top: kSpace2),
      child: Row(
        children: <Widget>[
          Expanded(
            child: MergeSemantics(
              key: Key('profile-friend-open-${friend.id}'),
              child: Semantics(
                button: true,
                onTap: open,
                onTapHint: loc.playerOpenHint,
                child: Material(
                  type: MaterialType.transparency,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(kRadiusControl),
                    excludeFromSemantics: true,
                    onTap: open,
                    child: Row(
                      children: <Widget>[
                        Expanded(child: player),
                        const SizedBox(width: kSpace1),
                        _friendOpenMark(friend.id),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          IconButton(
            key: Key('profile-remove-${friend.id}'),
            onPressed: busy ? null : () => _remove(friend),
            tooltip: loc.profileRemoveFriend(name),
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            icon: busy
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(
                    Icons.person_remove_alt_1_rounded,
                    color: HomeColors.violet,
                  ),
          ),
        ],
      ),
    );
  }

  Widget _friendOpenMark(String id) {
    return ExcludeSemantics(
      child: DirectionalIcon(
        Icons.chevron_right_rounded,
        key: Key('profile-friend-open-mark-$id'),
        size: 20,
        color: HomeColors.night.withValues(alpha: 0.6),
      ),
    );
  }

  Widget _emptyHistory(AppLocalizations loc) {
    final TextTheme textTheme = Theme.of(context).textTheme;
    return _card(
      key: const Key('profile-empty'),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          const ExcludeSemantics(
            child: Icon(
              Icons.casino_rounded,
              size: 40,
              color: HomeColors.violet,
            ),
          ),
          const SizedBox(height: kSpace2),
          Text(
            loc.profileEmptyTitle,
            textAlign: TextAlign.center,
            style: textTheme.titleMedium?.copyWith(
              color: HomeColors.night,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: kSpace1),
          Text(
            loc.profileEmptyBody,
            textAlign: TextAlign.center,
            style: textTheme.bodyMedium?.copyWith(color: HomeColors.night),
          ),
        ],
      ),
    );
  }
}

/// The level ring: a track, and an arc to the next level that fills once
/// when it first shows (at once under reduced motion). The words in the
/// middle carry the level; the arc is never the only signal of it.
class _LevelRing extends StatelessWidget {
  const _LevelRing({required this.progress, required this.label});

  final double progress;
  final String label;

  @override
  Widget build(BuildContext context) {
    final bool reduce = MediaQuery.disableAnimationsOf(context);
    final TextTheme textTheme = Theme.of(context).textTheme;
    Widget ring(double value) => CustomPaint(
      painter: _RingPainter(value),
      child: SizedBox(
        width: 124,
        height: 124,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(kSpace4),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                label,
                key: const Key('profile-level-label'),
                textAlign: TextAlign.center,
                style: textTheme.titleMedium?.copyWith(
                  color: HomeColors.night,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    if (reduce) {
      return ring(progress);
    }
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: progress),
      duration: kProfileRingFill,
      curve: Curves.easeOutCubic,
      builder: (BuildContext context, double value, Widget? _) => ring(value),
    );
  }
}

class _RingPainter extends CustomPainter {
  const _RingPainter(this.value);

  final double value;

  static const double _stroke = 10;

  @override
  void paint(Canvas canvas, Size size) {
    final Rect rect = (Offset.zero & size).deflate(_stroke / 2);
    final Paint track = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = _stroke
      ..color = HomeColors.lilac.withValues(alpha: 0.6);
    canvas.drawArc(rect, 0, 6.283185307179586, false, track);
    if (value <= 0) {
      return;
    }
    final Paint arc = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = _stroke
      ..strokeCap = StrokeCap.round
      ..shader = const SweepGradient(
        colors: <Color>[HomeColors.sunTop, HomeColors.sunBottom],
      ).createShader(rect);
    // Starts at the top and runs clockwise in either text direction: a
    // progress ring, like a clock face, is not mirrored.
    canvas.drawArc(
      rect,
      -1.5707963267948966,
      6.283185307179586 * value,
      false,
      arc,
    );
  }

  @override
  bool shouldRepaint(_RingPainter oldDelegate) => oldDelegate.value != value;
}

/// One recorded game: won or lost (an icon and a word, never colour alone),
/// when, how many seats, the points it gave, who else played, and the link
/// to check it.
class _GameRow extends StatelessWidget {
  const _GameRow({super.key, required this.entry, required this.onCheck});

  final GameRecordEntry entry;
  final Future<void> Function(String url) onCheck;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations loc = AppLocalizations.of(context);
    final MaterialLocalizations material = MaterialLocalizations.of(context);
    final TextTheme textTheme = Theme.of(context).textTheme;
    final DateTime at = DateTime.fromMillisecondsSinceEpoch(entry.atMs);
    final String when =
        '${material.formatMediumDate(at)} '
        '${material.formatTimeOfDay(TimeOfDay.fromDateTime(at))}';
    final String separator =
        Localizations.localeOf(context).languageCode == 'ar' ? '، ' : ', ';
    final String names = entry.opponents
        .map((RecordOpponent o) => o.name)
        .where((String n) => n.trim().isNotEmpty)
        .join(separator);
    return HomeGoldFrame(
      tone: HomeTone.card,
      radius: 16,
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(
          kSpace3,
          kSpace3,
          kSpace3,
          kSpace1,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            MergeSemantics(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  ExcludeSemantics(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: entry.won
                            ? const LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: <Color>[
                                  HomeColors.sunTop,
                                  HomeColors.sunBottom,
                                ],
                              )
                            : null,
                        color: entry.won ? null : HomeColors.lilac,
                      ),
                      child: SizedBox(
                        width: 40,
                        height: 40,
                        child: Icon(
                          entry.won
                              ? Icons.emoji_events_rounded
                              : Icons.casino_rounded,
                          color: HomeColors.night,
                          size: 22,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: kSpace3),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          _resultLine(loc, entry),
                          style: textTheme.titleSmall?.copyWith(
                            color: HomeColors.night,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          when,
                          style: textTheme.bodySmall?.copyWith(
                            color: HomeColors.night.withValues(alpha: 0.75),
                          ),
                        ),
                        if (names.isNotEmpty)
                          Text(
                            loc.profileGameWith(names),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: textTheme.bodySmall?.copyWith(
                              color: HomeColors.night,
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (entry.placePoints > 0)
                    Semantics(
                      label: loc.profileGamePointsSpoken(entry.placePoints),
                      excludeSemantics: true,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          const Icon(
                            Icons.star_rounded,
                            color: LudoColors.gold,
                            size: 20,
                          ),
                          Text(
                            loc.profileGamePoints(entry.placePoints),
                            style: textTheme.titleSmall?.copyWith(
                              color: LudoColors.goldInk,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            if (entry.verifyUrl.isNotEmpty)
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: TextButton.icon(
                  key: const Key('profile-check-game'),
                  onPressed: () {
                    FeedbackScope.of(context).play(FeedbackCue.tap);
                    unawaited(onCheck(entry.verifyUrl));
                  },
                  style: TextButton.styleFrom(
                    foregroundColor: HomeColors.violet,
                    minimumSize: const Size(48, 48),
                  ),
                  icon: const Icon(Icons.verified_rounded, size: 18),
                  label: Text(loc.profileCheckGame),
                ),
              )
            else
              const SizedBox(height: kSpace2),
          ],
        ),
      ),
    );
  }
}

/// One history row's first line: won or lost, then the seat count, both
/// already translated.
String _resultLine(AppLocalizations loc, GameRecordEntry entry) {
  final String result = entry.won ? loc.profileGameWon : loc.profileGameLost;
  final String line = '$result · ${loc.profileGameSeats(entry.seats)}';
  return line;
}
