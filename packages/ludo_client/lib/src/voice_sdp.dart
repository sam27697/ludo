// In-room voice, the SDP edit (DESIGN-X250 section 1, order 767). Every
// offer and answer this phone writes keeps Opus alone and asks for DTX and
// at most 24 kb/s. Pure text work, so a unit test pins it without a phone.

/// Opus's ceiling for one voice stream, bits per second (study section 2).
const int kVoiceMaxBitrate = 24000;

/// The `voice_sig` payload ceiling, UTF-8 bytes (PROTOCOL.md 46.4 rule 5).
const int kVoiceSigMaxBytes = 4096;

/// Returns [sdp] with every audio section cut down to Opus and Opus's
/// `fmtp` carrying `usedtx=1` and `maxaveragebitrate=<maxBitrate>`. Other
/// sections and every other attribute pass through unchanged. An SDP with
/// no Opus at all comes back as it was: there is nothing safe to cut.
///
/// Line endings are kept: CRLF in, CRLF out, as RFC 4566 asks.
String mungeOpusSdp(String sdp, {int maxBitrate = kVoiceMaxBitrate}) {
  final String eol = sdp.contains('\r\n') ? '\r\n' : '\n';
  final List<String> lines = sdp.split(eol);
  final bool trailing = lines.isNotEmpty && lines.last.isEmpty;
  if (trailing) {
    lines.removeLast();
  }

  final RegExp opusMap = RegExp(
    r'^a=rtpmap:(\d+) opus/48000(/\d+)?$',
    caseSensitive: false,
  );
  final RegExp anyPt = RegExp(r'^a=(rtpmap|fmtp|rtcp-fb):(\d+)[ ]');

  final List<String> out = <String>[];
  int i = 0;
  // The session part, up to the first m= line, is copied as it is.
  while (i < lines.length && !lines[i].startsWith('m=')) {
    out.add(lines[i]);
    i++;
  }
  while (i < lines.length) {
    // One media section: its m= line and everything up to the next one.
    final int start = i;
    i++;
    while (i < lines.length && !lines[i].startsWith('m=')) {
      i++;
    }
    final List<String> section = lines.sublist(start, i);
    out.addAll(_mungeSection(section, opusMap, anyPt, maxBitrate));
  }
  return out.join(eol) + (trailing ? eol : '');
}

List<String> _mungeSection(
  List<String> section,
  RegExp opusMap,
  RegExp anyPt,
  int maxBitrate,
) {
  final String mLine = section.first;
  if (!mLine.startsWith('m=audio ')) {
    return section;
  }
  String? opus;
  for (final String line in section) {
    final RegExpMatch? m = opusMap.firstMatch(line);
    if (m != null) {
      opus = m.group(1);
      break;
    }
  }
  if (opus == null) {
    return section;
  }
  // m=audio <port> <proto> <pt> <pt> ...: the first three fields stay.
  final List<String> fields = mLine.split(' ');
  if (fields.length < 4) {
    return section;
  }
  final String newM = <String>[...fields.take(3), opus].join(' ');

  final List<String> out = <String>[newM];
  bool sawFmtp = false;
  int rtpmapAt = -1;
  for (final String line in section.skip(1)) {
    final RegExpMatch? pt = anyPt.firstMatch(line);
    if (pt != null && pt.group(2) != opus) {
      // A codec that is not Opus: its rtpmap, fmtp and feedback go.
      continue;
    }
    if (pt != null && pt.group(1) == 'fmtp') {
      sawFmtp = true;
      out.add(_opusFmtp(line, opus, maxBitrate));
      continue;
    }
    if (pt != null && pt.group(1) == 'rtpmap') {
      rtpmapAt = out.length;
    }
    out.add(line);
  }
  if (!sawFmtp && rtpmapAt >= 0) {
    out.insert(
      rtpmapAt + 1,
      'a=fmtp:$opus usedtx=1;maxaveragebitrate=$maxBitrate',
    );
  }
  return out;
}

/// `a=fmtp:<pt> k=v;k=v` with `usedtx` and `maxaveragebitrate` set, every
/// other parameter kept in its place.
String _opusFmtp(String line, String opus, int maxBitrate) {
  final String prefix = 'a=fmtp:$opus ';
  final String body = line.substring(prefix.length).trim();
  final List<String> kept = <String>[];
  for (final String part in body.split(';')) {
    final String p = part.trim();
    if (p.isEmpty) {
      continue;
    }
    final String key = p.split('=').first.trim().toLowerCase();
    if (key == 'usedtx' || key == 'maxaveragebitrate') {
      continue;
    }
    kept.add(p);
  }
  kept
    ..add('usedtx=1')
    ..add('maxaveragebitrate=$maxBitrate');
  final String fmtpLine = '$prefix${kept.join(';')}';
  return fmtpLine;
}
