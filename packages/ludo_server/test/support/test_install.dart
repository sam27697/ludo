// One shared source of install strings for the server tests.
//
// docs/PROTOCOL.md section 43 item 3 refuses a second live seat for one
// install, so every seat in a room needs its own install. Each call returns
// a string never returned before in this isolate: 16-64 characters drawn from
// [A-Za-z0-9_-], deterministic (a counter, no seed, no clock).

int _installCounter = 0;

/// A fresh, valid install string, distinct from every earlier call.
String freshTestInstall() {
  _installCounter++;
  return 'testinstall-${_installCounter.toString().padLeft(12, '0')}';
}
