# Service operation

OneFit-Engine includes a small Cro HTTP application. It's intended for
trusted/local integration, not direct public exposure.

> [!WARNING]
> The service has no authentication or authorization, and it compiles and
> runs generated native model code from client input. Read
> [security](security.md) before starting it.

## Foreground operation

```bash
onefite start-web-engine --ip=127.0.0.1 --port=8142
```

Foreground mode is easiest to supervise and debug. The defaults are
`--ip=127.0.0.1` and `--port=8142`. A non-loopback address requires
`--allow-public` and logs a warning. Extra HTTP hostnames go in the
comma-separated `--allowed-hosts=NAME[,NAME...]` option. Unknown hostnames
receive HTTP 403.

Stop foreground operation with `Ctrl-C`.

## Background operation

```bash
onefite service start --ip=127.0.0.1 --port=8142
```

Without `-d`/`--systemd-daemon`, this command stops the recorded instance
for this engine root and starts a new one with `nohup` from
`$HOME/public_html`.

```bash
onefite service PID
onefite service log
onefite service stop
```

`service PID` reports the recorded process if its identity still matches.
`doctor` also reports the running packaged systemd service when available.

## Systemd operation

### Rakudo source install

Use the command that matches how you install or upgrade:

```bash
./INSTALL -d
onefite-raku upgrade -d
```

The installer writes the service settings into
`/etc/systemd/system/onefite.service`. On an upgrade, omitted `--ip` and
`--port` values come from the existing unit or running service. An
existing `0.0.0.0:8142` binding therefore stays in place. If the upgrade
keeps a non-loopback address, a `NOTICE` explains that it also retains
network access by applying `--allow-public`.

On a fresh install, a `NOTE` explains that the service defaults to
`127.0.0.1:8142`, which is reachable only from the same machine. Pass
`--ip` or `--port` to change those settings. An explicitly requested
non-loopback address requires `--allow-public`.

Start or restart the configured unit:

```bash
onefite-raku service start --systemd-daemon
sudo systemctl status onefite
sudo systemctl restart onefite
```

The CLI reloads systemd, enables the unit, and restarts it with the unit's
settings. To change the bind address or port, pass the corresponding
option to `INSTALL -d` or `upgrade -d`.

### Debian package

The package enables and starts `onefite-rakupp.service` and reads
`/etc/default/onefite-rakupp`. On a first install the file contains
`IP=127.0.0.1`, `PORT=8142`, and empty `ALLOW_PUBLIC` and
`ALLOWED_HOSTS`. Debian preserves local edits to this conffile on
upgrade. To carry over settings from a source install, set them explicitly
in the package's file. Use `ALLOW_PUBLIC=--allow-public` for a non-loopback
`IP`, and set `ALLOWED_HOSTS` to any extra comma-separated hostnames.

```bash
sudo systemctl restart onefite-rakupp
onefite-rakupp doctor
```

## Logs

```bash
onefite path --log
onefite service log
```

The Cro application appends the peer address, route activity, upload name,
and elapsed time to the service log. Apply normal retention and permission
rules to it - request metadata may be sensitive.

## RAM-backed service work

```bash
onefite service start --use-ramdisk
```

This backs up `$HOME/public_html`, creates a RAM disk, replaces
`public_html` with a symlink to it, and copies the backup into the
RAM-backed storage. Check available memory and persistence expectations
first - a RAM disk's contents don't survive a reboot.

## Network deployment

The default requested port is 8142. If the port is occupied, the service
logs a warning and takes the next free port, skipping OFE-GUI's 8143.
Check the actual port with `doctor`. Prefer loopback (`--ip=127.0.0.1`), and
place any remote access behind a hardened reverse proxy providing TLS,
authentication, request limits, timeouts, and logging - the application
itself provides none of these. See [security](security.md) before doing
this at all.

Don't rely on the form's `username` field for identity - it only selects an
existing persistent directory relative to the service's working directory.
Each request gets a unique retained child there; it is not a login, and the
operator must manage retention and disk usage.

Every uploaded saved fit (`.json`/`.sav`) also stays in the service's
folder (`$HOME/public_html`) under its own name - an older different file of
that name is renamed to `NAME.YYYYmmdd-HHMMSS.EXT` first (see
[HTTP API](http-api.md#uploaded-saved-fits)). These accumulate: include
them in the same retention policy.

## Health checking

A minimal local check:

```bash
curl --fail --silent http://127.0.0.1:8142/list/models >/dev/null
```

This confirms routing and model-metadata access, not the compiler or
fitting pipeline. A full health check needs a small trusted fit (see
[HTTP API](http-api.md)) and appropriate resource limits.

See [HTTP API](http-api.md) for routes, and
[troubleshooting](troubleshooting.md) for startup failures.
