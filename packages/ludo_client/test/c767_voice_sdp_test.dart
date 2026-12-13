// Order 767: every offer and answer keeps Opus alone, with DTX on and at
// most 24 kb/s. Pure text, no phone.

import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/src/voice_sdp.dart';

const String _offer =
    'v=0\r\n'
    'o=- 1 2 IN IP4 127.0.0.1\r\n'
    's=-\r\n'
    't=0 0\r\n'
    'a=group:BUNDLE 0\r\n'
    'm=audio 9 UDP/TLS/RTP/SAVPF 111 63 9 0 8 13 110 126\r\n'
    'c=IN IP4 0.0.0.0\r\n'
    'a=mid:0\r\n'
    'a=sendonly\r\n'
    'a=rtpmap:111 opus/48000/2\r\n'
    'a=rtcp-fb:111 transport-cc\r\n'
    'a=fmtp:111 minptime=10;useinbandfec=1\r\n'
    'a=rtpmap:63 red/48000/2\r\n'
    'a=fmtp:63 111/111\r\n'
    'a=rtpmap:9 G722/8000\r\n'
    'a=rtpmap:0 PCMU/8000\r\n'
    'a=rtpmap:8 PCMA/8000\r\n'
    'a=rtpmap:13 CN/8000\r\n'
    'a=rtpmap:110 telephone-event/48000\r\n'
    'a=rtpmap:126 telephone-event/8000\r\n';

void main() {
  test('keeps Opus alone and asks for DTX and 24 kb/s', () {
    final String out = mungeOpusSdp(_offer);
    final List<String> lines = out.split('\r\n');
    expect(lines, contains('m=audio 9 UDP/TLS/RTP/SAVPF 111'));
    expect(
      lines,
      contains(
        'a=fmtp:111 minptime=10;useinbandfec=1;usedtx=1;'
        'maxaveragebitrate=24000',
      ),
    );
    expect(lines, contains('a=rtpmap:111 opus/48000/2'));
    expect(lines, contains('a=rtcp-fb:111 transport-cc'));
    for (final String gone in <String>['red/', 'G722', 'PCMU', 'PCMA', 'CN/']) {
      expect(out, isNot(contains(gone)));
    }
    expect(out, isNot(contains('a=fmtp:63')));
    expect(out, isNot(contains('telephone-event')));
    // Session lines and the section's own attributes stay.
    expect(lines, containsAll(<String>['v=0', 'a=mid:0', 'a=sendonly']));
    expect(out.endsWith('\r\n'), isTrue);
  });

  test('replaces a dtx or bitrate the browser already wrote', () {
    const String sdp =
        'v=0\r\n'
        'm=audio 9 UDP/TLS/RTP/SAVPF 96\r\n'
        'a=rtpmap:96 opus/48000/2\r\n'
        'a=fmtp:96 usedtx=0;maxaveragebitrate=64000;stereo=1\r\n';
    expect(
      mungeOpusSdp(sdp),
      contains('a=fmtp:96 stereo=1;usedtx=1;maxaveragebitrate=24000\r\n'),
    );
  });

  test('adds an fmtp line when Opus had none', () {
    const String sdp =
        'v=0\r\n'
        'm=audio 9 UDP/TLS/RTP/SAVPF 111 0\r\n'
        'a=rtpmap:111 opus/48000/2\r\n'
        'a=rtpmap:0 PCMU/8000\r\n';
    final List<String> lines = mungeOpusSdp(sdp).split('\r\n');
    final int at = lines.indexOf('a=rtpmap:111 opus/48000/2');
    expect(lines[at + 1], 'a=fmtp:111 usedtx=1;maxaveragebitrate=24000');
  });

  test('leaves an SDP with no Opus, and non-audio sections, alone', () {
    const String noOpus =
        'v=0\r\nm=audio 9 RTP/AVP 0\r\na=rtpmap:0 PCMU/8000\r\n';
    expect(mungeOpusSdp(noOpus), noOpus);
    const String video =
        'v=0\r\nm=video 9 RTP/AVP 96\r\na=rtpmap:96 VP8/90000\r\n';
    expect(mungeOpusSdp(video), video);
  });

  test('a munged offer fits a voice_sig payload', () {
    expect(mungeOpusSdp(_offer).length, lessThan(kVoiceSigMaxBytes));
  });
}
