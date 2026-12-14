# coturn relay for in-room voice (staged, not applied)

Voice media between phones behind carrier NAT needs a TURN relay we run
(DESIGN-X250-voice.md section 5). This directory holds the coturn config and
the exact steps for an Ubuntu host with ufw. Nothing here has been run on any
host. It needs root, so the `deploy` account cannot apply it; until it is
applied, keep `VOICE_ENABLED` off (or leave `VOICE_TURN_SECRET` empty, which
makes `voice_ice` answer `VOICE_UNAVAILABLE`).

The game server and coturn share one secret. The game server mints
credentials from it per request (docs/PROTOCOL.md section 46.6); coturn checks
them with `use-auth-secret`. The secret lives in two root- or deploy-only files
on the host and nowhere else: never in this repository, a log line or a chat.

## Before you start

- A DNS A record `turn.ludo.provefair.app` pointing at the host's public IPv4.
  (No AAAA record unless the host has a public IPv6 address and ufw allows it.)
- The repository checkout at `/srv/apps/ludo/repo` on the ref that holds this
  directory.

## 1. Install coturn

```
sudo apt-get update
sudo apt-get install -y coturn
sudo systemctl stop coturn
sudo cp -n /etc/turnserver.conf /etc/turnserver.conf.dist
systemctl cat coturn | grep -E 'ExecStart|User'
```

The last line must show `turnserver -c /etc/turnserver.conf` and
`User=turnserver`. On older packages that ship `/etc/default/coturn`, also run
`sudo sed -i 's/^#\?TURNSERVER_ENABLED=.*/TURNSERVER_ENABLED=1/' /etc/default/coturn`.

## 2. Make the secret once

64 hex characters, no whitespace. It is held in a shell variable only for the
next two steps and never printed:

```
SECRET="$(openssl rand -hex 32)"
sudo install -d -m 0750 -o root -g turnserver /etc/coturn
printf 'static-auth-secret=%s\n' "$SECRET" \
  | sudo sh -c 'umask 027; cat > /etc/coturn/ludo-secret.conf'
sudo chgrp turnserver /etc/coturn/ludo-secret.conf
```

## 3. Put the same secret in the game's .env

Each environment has its own `.env` (see `deploy/ludo/README.md`). Both use the
same relay, so both get the same value. Run as the account that owns the
files; `tee` and `printf` keep the value out of any command line:

```
for ENV in production staging; do
  F="/srv/apps/ludo/$ENV/.env"
  sudo -u deploy sed -i '/^VOICE_TURN_SECRET=/d' "$F"
  printf 'VOICE_TURN_SECRET=%s\n' "$SECRET" | sudo -u deploy tee -a "$F" >/dev/null
done
unset SECRET
```

`VOICE_TURN_HOST` stays unset (the default is `turn.ludo.provefair.app`).
`VOICE_ENABLED` stays as it is; switching voice on is a separate decision.

## 4. Assemble /etc/turnserver.conf

coturn has no include directive, so the repository config and the secret line
are joined into the one file coturn reads, readable by root and the
`turnserver` group only:

Without a pin coturn listens and relays on every interface, Tailscale and the
Docker bridges included. Pin both to the host's public IPv4 address in a
second host-only file (the address is the host's, so it stays out of the
repository):

```
PUB="$(ip -4 -o addr show scope global dev eth0 | awk '{print $4}' | cut -d/ -f1 | head -1)"
printf 'listening-ip=%s\nrelay-ip=%s\n' "$PUB" "$PUB" \
  | sudo sh -c 'umask 027; cat > /etc/coturn/host.conf'
sudo chgrp turnserver /etc/coturn/host.conf
sudo sh -c 'umask 027; cat /srv/apps/ludo/repo/deploy/coturn/turnserver.conf \
  /etc/coturn/host.conf /etc/coturn/ludo-secret.conf > /etc/turnserver.conf'
sudo chgrp turnserver /etc/turnserver.conf
sudo ls -l /etc/turnserver.conf
```

`ls` must show `-rw-r----- root turnserver`. If `ip -4 addr` shows only a
private address on the public interface (the host is behind 1:1 NAT), also
add `external-ip=<public ip>/<private ip>` to `/etc/coturn/host.conf` and
assemble again.

The host's own public address is deliberately not a denied peer: when both
phones are relayed, each one's peer is this same relay's public address, and
denying it would break exactly the calls the relay exists for. Nothing on the
host listens on its public address except the proxy and coturn, both public
anyway; the game container is published on loopback only, which is denied.

Repeat this step after any change to `deploy/coturn/turnserver.conf`, then
restart coturn (step 6).

## 5. Open the firewall

```
sudo ufw allow 3478/udp comment 'coturn STUN/TURN'
sudo ufw allow 3478/tcp comment 'coturn STUN/TURN'
sudo ufw allow 49160:49200/udp comment 'coturn relay'
sudo ufw status numbered
```

Nothing else opens. 5349 (TLS) stays closed until a certificate for
`turn.ludo.provefair.app` exists and the config gains a TLS listener.

A cloud firewall in front of the host (Hetzner Cloud on asam-prod-01) drops
these ports before ufw sees them: open the same three rules there too, or
step 7 times out with no packet reaching `eth0`.

## 6. Start and check

```
sudo systemctl enable --now coturn
sudo systemctl status coturn --no-pager
sudo journalctl -u coturn -n 50 --no-pager
sudo ss -lunpt | grep -E ':3478 '
```

The journal must show no `CONFIG ERROR` or unknown option and must not show
the secret. Then redeploy each environment the usual way (as `deploy`, on the
ref it already runs) so its container reads the new `.env`:

```
sudo -u deploy env LUDO_ENVIRONMENT=production bash /srv/apps/ludo/repo/deploy/ludo/deploy.sh main
sudo -u deploy bash /srv/apps/ludo/repo/deploy/ludo/deploy.sh main
```

With `VOICE_ENABLED` on and the secret set, the game logs no line naming
`VOICE_TURN_SECRET`; with voice on and the secret missing or short, it logs one
such line (never the value) and keeps running.

## 7. Check from outside

From a machine that is not the host, with the `coturn` package installed:

```
turnutils_stunclient turn.ludo.provefair.app
```

must print the machine's own public address. For TURN itself, take one
`voice_ice` reply from a voice-capable test build and paste its `urls`,
`username` and `credential` into the WebRTC "Trickle ICE" sample page from a
phone on mobile data: a `relay` candidate with the host's public address means
the relay works end to end.

## Changing the secret

Repeat steps 2, 3, 4 and 6. Credentials minted before the change stop working
at once; clients ask again on their next call.

## Undo

```
sudo systemctl disable --now coturn
sudo ufw delete allow 3478/udp
sudo ufw delete allow 3478/tcp
sudo ufw delete allow 49160:49200/udp
sudo cp /etc/turnserver.conf.dist /etc/turnserver.conf
```

and set `VOICE_TURN_SECRET=` empty in both `.env` files.
