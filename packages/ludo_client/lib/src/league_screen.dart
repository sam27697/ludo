// The weekly league (docs/PROTOCOL.md section 51.3): the player's league,
// its table of up to 30 rows with the player's own row marked, the time
// left in the week, and last week's result with whether the league changed.
// Reached only from the profile screen; a guest never sees it.
//
// The server owns every number. The one thing worked out here is the move
// between leagues, by comparing last week's league with this week's
// (51.3 item 3), and the time left, counted down from `seconds_left`.
// Every mark comes with words, the own row says "You" as well as standing
// out, and each row reads as one sentence to TalkBack.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/gen/app_localizations.dart';
import 'account.dart';
import 'account_record.dart';
import 'code_ban_notice.dart' show RefusalNoticeMark;
import 'directional_icon.dart';
import 'feedback.dart';
import 'hidden_players.dart';
import 'home_brand.dart';
import 'home_style.dart';
import 'level_frame.dart';
import 'photo_avatar.dart';
import 'player_sheet.dart';
import 'system_bars.dart';
import 'theme.dart';

/// Opens the league screen over [account]; [api] reuses the caller's routes.
Future<void> openLeagueScreen(
  BuildContext context, {
  required AccountService account,
  AccountRecordApi? api,
  Future<bool> Function(Uri url)? openUrl,
}) {
  return Navigator.of(context).push<void>(
    MaterialPageRoute<void>(
      builder: (BuildContext _) =>
          LeagueScreen(account: account, api: api, openUrl: openUrl),
    ),
  );
}

/// How often the time left is counted down on screen.
const Duration kLeagueTick = Duration(seconds: 30);

/// The words for [seconds] left in the week: days while two or more remain,
/// then hours, then minutes.
String leagueTimeLeft(AppLocalizations loc, int seconds) {
  final int left = seconds < 0 ? 0 : seconds;
  if (left >= 2 * Duration.secondsPerDay) {
    return loc.leagueDaysLeft(left ~/ Duration.secondsPerDay);
  }
  if (left >= Duration.secondsPerHour) {
    return loc.leagueHoursLeft(left ~/ Duration.secondsPerHour);
  }
  return loc.leagueMinutesLeft(
    (left + Duration.secondsPerMinute - 1) ~/ Duration.secondsPerMinute,
  );
}

/// The name of league [league].
String leagueNameOf(AppLocalizations loc, int league) =>
    loc.leagueName('$league');

class LeagueScreen extends StatefulWidget {
  const LeagueScreen({
    super.key,
    required this.account,
    this.api,
    this.openUrl,
  });

  final AccountService account;

  /// The record routes; null builds one over [account].
  final AccountRecordApi? api;

  /// Stands in for opening the report mail (tests); null opens it outside.
  final Future<bool> Function(Uri url)? openUrl;

  @override
  State<LeagueScreen> createState() => _LeagueScreenState();
}

class _LeagueScreenState extends State<LeagueScreen> {
  late final AccountRecordApi _api =
      widget.api ?? AccountRecordApi(widget.account);

  bool _loading = true;
  LeagueTable? _table;
  RecordProblem? _problem;
  int _loadRun = 0;

  /// When the table was read, so the time left counts down from it.
  final Stopwatch _since = Stopwatch();
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    hiddenPlayers.addListener(_hiddenChanged);
    unawaited(_load());
    _tick = Timer.periodic(kLeagueTick, (Timer _) {
      if (mounted && _table != null) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    hiddenPlayers.removeListener(_hiddenChanged);
    super.dispose();
  }

  void _hiddenChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _load() async {
    final int run = ++_loadRun;
    if (run > 1 && _table == null) {
      setState(() => _loading = true);
    }
    // Read before any row is drawn, so a hidden photo never shows.
    final Future<void> hidden = hiddenPlayers.load();
    final RecordResult<LeagueTable> answer = await _api.league();
    await hidden;
    if (!mounted || run != _loadRun) {
      return;
    }
    setState(() {
      _loading = false;
      if (answer.ok) {
        _table = answer.value;
        _problem = null;
        _since
          ..reset()
          ..start();
      } else {
        _problem = answer.problem;
        if (_problem == RecordProblem.signInAgain ||
            _problem == RecordProblem.signInOff) {
          _table = null;
        }
      }
    });
    if (!answer.ok) {
      FeedbackScope.of(context).play(FeedbackCue.invalidTap);
    }
  }

  String _problemText(AppLocalizations loc, RecordProblem problem) {
    return switch (problem) {
      RecordProblem.signInAgain => loc.profileSignInAgainTitle,
      RecordProblem.signInOff => loc.profileSignInOff,
      RecordProblem.rateLimited => loc.profileRateLimited,
      RecordProblem.offline => loc.profileOffline,
      _ => loc.profileFailed,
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
          key: const Key('league-screen'),
          backgroundColor: HomeColors.skyMid,
          body: HomeBackdrop(
            child: SafeArea(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  _topBar(loc),
                  Expanded(
                    child: RefreshIndicator(
                      key: const Key('league-refresh'),
                      onRefresh: _load,
                      color: HomeColors.violet,
                      child: Align(
                        alignment: Alignment.topCenter,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 520),
                          child: ListView(
                            key: const Key('league-list'),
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
              key: const Key('league-back'),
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
                loc.leagueTitle,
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
            key: const Key('league-loading'),
            label: loc.leagueLoading,
            child: const CircularProgressIndicator(color: HomeColors.onSky),
          ),
        ),
      ];
    }
    final LeagueTable? table = _table;
    final RecordProblem? problem = _problem;
    if (table == null) {
      return <Widget>[_problemCard(loc, problem ?? RecordProblem.failed)];
    }
    return <Widget>[
      if (problem != null) ...<Widget>[
        _problemCard(loc, problem),
        const SizedBox(height: kSpace3),
      ],
      _leagueCard(loc, table),
      const SizedBox(height: kSpace3),
      _lastWeekCard(loc, table),
      const SizedBox(height: kSpace5),
      Semantics(
        header: true,
        child: Text(
          loc.leagueTableTitle,
          style: Theme.of(context).textTheme.titleMedium
              ?.copyWith(color: HomeColors.onSky, fontWeight: FontWeight.w700),
        ),
      ),
      const SizedBox(height: kSpace2),
      if (table.rows.isEmpty)
        _card(
          key: const Key('league-no-rows'),
          child: Text(
            loc.leagueNoRows,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyMedium
                ?.copyWith(color: HomeColors.night),
          ),
        )
      else
        for (int i = 0; i < table.rows.length; i++) ...<Widget>[
          if (i > 0) const SizedBox(height: kSpace2),
          LeagueRowTile(
            key: Key('league-row-${table.rows[i].rank}'),
            row: table.rows[i],
            origin: widget.account.origin,
            // My own row is never hidden, even by a shared name.
            hidden:
                !table.rows[i].me &&
                hiddenPlayers.isHidden(
                  name: table.rows[i].name,
                  photo: table.rows[i].photo,
                ),
            onOpen: table.rows[i].me ? null : () => _openPlayer(table.rows[i]),
          ),
        ],
    ];
  }

  void _openPlayer(LeagueRow row) {
    FeedbackScope.of(context).play(FeedbackCue.tap);
    unawaited(
      showPlayerSheet(
        context,
        name: row.name,
        level: row.level,
        origin: widget.account.origin,
        place: PlayerPlace.league,
        photo: row.photo,
        openUrl: widget.openUrl,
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
    return _card(
      key: Key('league-problem-${problem.name}'),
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
                    _problemText(loc, problem),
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
          if (problem != RecordProblem.signInOff &&
              problem != RecordProblem.signInAgain) ...<Widget>[
            const SizedBox(height: kSpace3),
            HomeGoldFrame(
              child: TextButton.icon(
                key: const Key('league-retry'),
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
        ],
      ),
    );
  }

  /// The league's name and levels, how many play, the time left, and the
  /// player's place, or how to join when they have no game this week.
  Widget _leagueCard(AppLocalizations loc, LeagueTable table) {
    final TextTheme textTheme = Theme.of(context).textTheme;
    final String name = leagueNameOf(loc, table.league);
    final int left = table.secondsLeft - _since.elapsed.inSeconds;
    final LeagueStanding? me = table.me;
    final Color soft = HomeColors.night.withValues(alpha: 0.8);
    final String levels =
        '${loc.leagueLevels('${table.league}')} · '
        '${loc.leaguePlayers(table.players)}';
    return _card(
      key: const Key('league-card'),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Center(
            child: ExcludeSemantics(
              child: LevelAvatarFrame(
                level: _bandLevel(table.league),
                avatarSize: 48,
                excludeSemantics: true,
                child: const DecoratedBox(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: HomeColors.violet,
                  ),
                  child: Icon(
                    Icons.emoji_events_rounded,
                    color: LudoColors.actionOn,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: kSpace2),
          Semantics(
            header: true,
            child: Text(
              name,
              key: const Key('league-name'),
              textAlign: TextAlign.center,
              style: textTheme.titleLarge?.copyWith(
                color: HomeColors.night,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          Text(
            levels,
            key: const Key('league-levels'),
            textAlign: TextAlign.center,
            style: textTheme.bodyMedium?.copyWith(color: soft),
          ),
          const SizedBox(height: kSpace2),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              const ExcludeSemantics(
                child: Icon(
                  Icons.timer_outlined,
                  size: 18,
                  color: HomeColors.violet,
                ),
              ),
              const SizedBox(width: kSpace1),
              Text(
                leagueTimeLeft(loc, left),
                key: const Key('league-time-left'),
                style: textTheme.titleSmall?.copyWith(
                  color: HomeColors.night,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          const SizedBox(height: kSpace2),
          Text(
            loc.leagueHowItWorks,
            textAlign: TextAlign.center,
            style: textTheme.bodySmall?.copyWith(color: soft),
          ),
          const SizedBox(height: kSpace3),
          if (me != null)
            DecoratedBox(
              key: const Key('league-me'),
              decoration: BoxDecoration(
                color: HomeColors.lilac.withValues(alpha: 0.35),
                borderRadius: BorderRadius.circular(kRadiusControl),
              ),
              child: Padding(
                padding: const EdgeInsets.all(kSpace3),
                child: MergeSemantics(
                  child: Column(
                    children: <Widget>[
                      Text(
                        loc.leagueYourPlace(me.rank, table.players),
                        textAlign: TextAlign.center,
                        style: textTheme.titleMedium?.copyWith(
                          color: HomeColors.night,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        loc.leagueYourPoints(me.points),
                        textAlign: TextAlign.center,
                        style: textTheme.bodyMedium?.copyWith(
                          color: HomeColors.night,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            )
          else
            DecoratedBox(
              key: const Key('league-empty'),
              decoration: BoxDecoration(
                color: HomeColors.lilac.withValues(alpha: 0.35),
                borderRadius: BorderRadius.circular(kRadiusControl),
              ),
              child: Padding(
                padding: const EdgeInsets.all(kSpace3),
                child: MergeSemantics(
                  child: Column(
                    children: <Widget>[
                      const ExcludeSemantics(
                        child: Icon(
                          Icons.casino_rounded,
                          size: 32,
                          color: HomeColors.violet,
                        ),
                      ),
                      const SizedBox(height: kSpace1),
                      Text(
                        loc.leagueEmptyTitle,
                        textAlign: TextAlign.center,
                        style: textTheme.titleMedium?.copyWith(
                          color: HomeColors.night,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        loc.leagueEmptyBody(name),
                        textAlign: TextAlign.center,
                        style: textTheme.bodyMedium?.copyWith(
                          color: HomeColors.night,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// Last week's place and whether the league moved up, down or stayed.
  String _lastResult(AppLocalizations loc, LeagueLastWeek last) {
    final String place = loc.leagueLastWeekResult(
      last.rank,
      last.players,
      leagueNameOf(loc, last.league),
    );
    final String line = '$place · ${loc.profilePoints(last.points)}';
    return line;
  }

  Widget _lastWeekCard(AppLocalizations loc, LeagueTable table) {
    final TextTheme textTheme = Theme.of(context).textTheme;
    final LeagueLastWeek? last = table.lastWeek;
    final String now = leagueNameOf(loc, table.league);
    final (IconData icon, String words) = switch (table.move) {
      LeagueMove.up => (Icons.trending_up_rounded, loc.leagueMovedUp(now)),
      LeagueMove.down => (
        Icons.trending_down_rounded,
        loc.leagueMovedDown(now),
      ),
      LeagueMove.same => (Icons.trending_flat_rounded, loc.leagueStayed(now)),
      LeagueMove.none => (Icons.event_busy_rounded, loc.leagueNoLastWeek),
    };
    return _card(
      key: const Key('league-last-week'),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Semantics(
            header: true,
            child: Text(
              loc.leagueLastWeekTitle,
              style: textTheme.titleMedium?.copyWith(
                color: HomeColors.night,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(height: kSpace2),
          if (last != null)
            Text(
              _lastResult(loc, last),
              key: const Key('league-last-result'),
              style: textTheme.bodyMedium?.copyWith(color: HomeColors.night),
            ),
          if (last != null) const SizedBox(height: kSpace1),
          Row(
            key: Key('league-move-${table.move.name}'),
            children: <Widget>[
              ExcludeSemantics(
                // The arrows point along the reading direction in both
                // languages.
                child: DirectionalIcon(icon, color: HomeColors.violet),
              ),
              const SizedBox(width: kSpace2),
              Expanded(
                child: Text(
                  words,
                  style: textTheme.titleSmall?.copyWith(
                    color: HomeColors.night,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// The lowest level of league [league], so its badge wears that band's
/// frame (the bands of section 51.3 item 3 match the frame tiers).
int _bandLevel(int league) => switch (league) {
  <= 1 => 1,
  2 => 3,
  3 => 5,
  4 => 7,
  _ => 10,
};

/// The most a row's points take of it.
const double _kPointsMaxWidth = 88;

/// The most the "You" badge takes of my own row.
const double _kYouMaxWidth = 56;

/// One row of the table: place, the player's photo in their level frame,
/// name and level, and the week's points. The player's own row has a
/// stronger ground, a gold edge and the word "You".
class LeagueRowTile extends StatelessWidget {
  const LeagueRowTile({
    super.key,
    required this.row,
    required this.origin,
    this.hidden = false,
    this.onOpen,
  });

  final LeagueRow row;
  final Uri origin;

  /// The player is hidden on this phone: neither photo nor name is shown.
  final bool hidden;

  /// Opens the player's sheet; null for my own row, which does not react.
  final VoidCallback? onOpen;

  Widget _openMark(BuildContext context) {
    return ExcludeSemantics(
      child: DirectionalIcon(
        Icons.chevron_right_rounded,
        key: const Key('league-row-open-mark'),
        size: 20,
        color: HomeColors.night.withValues(alpha: 0.6),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations loc = AppLocalizations.of(context);
    final MaterialLocalizations material = MaterialLocalizations.of(context);
    final TextTheme textTheme = Theme.of(context).textTheme;
    final String name = hidden ? loc.hiddenPlayer : row.name;
    final String spoken = row.me
        ? loc.leagueRowSpokenMe(row.rank, name, row.level, row.points)
        : loc.leagueRowSpoken(row.rank, name, row.level, row.points);
    final Widget content = Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(
        kSpace2,
        kSpace2,
        kSpace3,
        kSpace2,
      ),
      child: Row(
        children: <Widget>[
          SizedBox(
            width: 36,
            child: Text(
              material.formatDecimal(row.rank),
              key: const Key('league-row-rank'),
              textAlign: TextAlign.center,
              style: textTheme.titleMedium?.copyWith(
                color: HomeColors.night,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          const SizedBox(width: kSpace1),
          LevelAvatarFrame(
            level: row.level,
            avatarSize: 36,
            excludeSemantics: true,
            child: PhotoAvatar(
              name: name,
              size: 36,
              origin: origin,
              photo: hidden ? null : row.photo,
            ),
          ),
          const SizedBox(width: kSpace2),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Flexible(
                      child: Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.titleSmall?.copyWith(
                          color: HomeColors.night,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    if (row.me) ...<Widget>[
                      const SizedBox(width: kSpace1),
                      ConstrainedBox(
                        constraints: const BoxConstraints(
                          maxWidth: _kYouMaxWidth,
                        ),
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: DecoratedBox(
                            key: const Key('league-row-you'),
                            decoration: BoxDecoration(
                              color: HomeColors.violet,
                              borderRadius: BorderRadius.circular(
                                kHomeRadiusPill,
                              ),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: kSpace2,
                              ),
                              child: Text(
                                loc.leagueYou,
                                style: textTheme.labelSmall?.copyWith(
                                  color: LudoColors.actionOn,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                Text(
                  loc.profileLevel(row.level),
                  style: textTheme.bodySmall?.copyWith(color: HomeColors.night),
                ),
              ],
            ),
          ),
          // With large text the star's width goes to the name.
          if (MediaQuery.textScalerOf(context).scale(10) <= 13)
            const ExcludeSemantics(
              child: Icon(Icons.star_rounded, color: LudoColors.gold, size: 20),
            ),
          // Huge text shrinks a long total before it pushes the row out.
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: _kPointsMaxWidth),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                material.formatDecimal(row.points),
                key: const Key('league-row-points'),
                style: textTheme.titleSmall?.copyWith(
                  color: LudoColors.goldInk,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          ),
          const SizedBox(width: kSpace1),
          // My row keeps the width empty so the points stay in one column.
          SizedBox(
            width: 20,
            child: onOpen == null ? null : _openMark(context),
          ),
        ],
      ),
    );
    final VoidCallback? open = onOpen;
    return Semantics(
      label: spoken,
      excludeSemantics: true,
      button: open != null ? true : null,
      onTap: open,
      onTapHint: open != null ? loc.playerOpenHint : null,
      child: HomeGoldFrame(
        tone: HomeTone.card,
        radius: 16,
        strong: row.me,
        child: row.me
            ? DecoratedBox(
                key: const Key('league-row-me'),
                decoration: BoxDecoration(
                  color: HomeColors.lilac.withValues(alpha: 0.55),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: content,
              )
            : Material(
                type: MaterialType.transparency,
                child: InkWell(
                  borderRadius: BorderRadius.circular(16),
                  onTap: open,
                  child: HiddenChangeFade(hidden: hidden, child: content),
                ),
              ),
      ),
    );
  }
}
