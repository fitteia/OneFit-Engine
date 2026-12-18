# Upgrading

## Before upgrading

1. Commit or back up local source changes.
2. Save local `aliases.json` and site-model changes (see
   [extending models](extending-models.md)).
3. Record the installed version and paths.
4. Stop active fitting jobs, and decide how the service will be restarted.
5. Back up scientific results that exist only on RAM-backed storage.

```bash
onefite --version
onefite path
git status --short --branch
```

## CLI upgrade

```bash
onefite upgrade
```

The current command can stop the service, run `git stash && git pull`,
invoke `./INSTALL`, and restart the service. Compilation, Git update, and
Debian package handling are all enabled by default. The engine is rebuilt
through onefite-c-code's `tools/engine.pl` (see [installation](installation.md)):
the extensions and the Minuit limit recorded in `etc/engine.json` are kept
unless you pass others, and a failed build leaves the previous engine
installed.

Useful controls:

```bash
onefite upgrade --no-git --no-dpkg
onefite upgrade --systemd-daemon --test
onefite upgrade --merge-site=site
onefite upgrade --minuit=1000
onefite upgrade --extension=florence-nag=git@github.com:OWNER/REPO.git@main
onefite upgrade --/default-extensions
```

Use `onefite --help`/`onefite man` for the current signature.

On a Mac run `onefite-raku upgrade`, without `sudo`: it asks for your
password where it needs it. `-d` is for Linux with systemd; elsewhere it is
ignored with a note, and the web service restarts in the background.

### Preserve source service settings

`onefite-raku upgrade -d` invokes `INSTALL -d` and restarts
`onefite.service`. Both keep the address and port (and `--allow-public`)
of the existing unit, so the service comes back as it was. This holds
also for an upgrade started from 1.2.x, whose `onefite upgrade` passes
`--ip=0.0.0.0 --port=8142` on its own. A kept public address (for example
`--ip=*` from an install before 1.3.0) gets the `--allow-public` that
1.3.0 requires, and a NOTICE says so. If `INSTALL` refuses or fails, the
upgrade tries to start the unit again as it was, says whether it came
back, and exits with an error.

```text
===> NOTICE: kept the web service's address * (public) from your onefite.service, port 8142. Since 1.3.0 a public address needs --allow-public, so it was added. For this machine only: onefite-raku upgrade -d --ip=127.0.0.1
```

A background web service (started by `onefite-raku service start`, not
by systemd) is restarted by `upgrade` without `-d` on its address and
port; the address is checked before anything is installed or stopped. If
the running service belongs to a systemd unit, `upgrade` restarts that
unit with its own settings, and `service start` without `-d` refuses to
replace it. One started by 1.2.x is recognised only as that version starts it:
`onefite start-web-engine` of your user, running the `onefite` this
upgrade replaces, in `~/public_html`, not under systemd. With two or more
such services none is chosen: the upgrade lists them and they restart
under 1.3.0's rules. When 1.2.x's own `onefite upgrade` restarts it, it asks
for `0.0.0.0:8142`; within an hour of `INSTALL`, that restart (or one
asking for the old values) gets the old address and port back, once (a
start asking for anything else leaves that for it): a
public one with `--allow-public` and a NOTICE, a loopback one with a
NOTE. Any other background service, or a
later start, follows the normal rules: loopback unless you choose an
address with `--allow-public`.

To change the settings, give them (`upgrade -d` then passes
`--change-service` to `INSTALL`):

```bash
onefite-raku upgrade -d --ip=127.0.0.1                 # this machine only
./INSTALL -d --change-service --ip=127.0.0.1          # the same, from the checkout
```

### Debian package upgrades

Upgrade `onefite-rakupp` with Debian's package manager. Its unit reads
`/etc/default/onefite-rakupp`, which Debian treats as a conffile and
preserves if locally edited. See [service settings](service.md#debian-package).

## Manual upgrade

Manual control is preferable when local changes or a production service's
state need careful handling:

```bash
onefite service stop
git status --short --branch
git pull --ff-only
./INSTALL --no-git
onefite test --no-systemd-daemon --no-post-install
onefite service start --ip=127.0.0.1
```

Choose installer flags appropriate to the original installation - this
example does not preserve every systemd, platform, or user-space setting.

## Site branch

Keep custom models on a dedicated branch, and merge upstream changes into
it deliberately rather than editing a production checkout in place.
`--merge-site=BRANCH` asks the installer/upgrade path to merge a local
branch, but it is not a substitute for reviewing conflicts and running
model tests yourself. See [extending models](extending-models.md).

## Verify after upgrade

```bash
onefite --version
onefite list models >/dev/null
onefite test --no-systemd-daemon --no-post-install
```

Then validate one representative scientific fit, plot generation, format
conversion, and - if used - the service/API.

## Recovery

If an upgrade fails, preserve logs and the worktree state. Check the
stash list, since `git stash && git pull` may have created one:

```bash
git status
git stash list
```

**Don't blindly apply or drop stashes** - inspect each with `git stash show
-p stash@{N}` first; running `./INSTALL`/`upgrade` more than once without
resolving an earlier stash keeps adding new ones on top, and it's easy to
lose track of which one holds real work. Restore the previously-tested
commit and installation flags, rebuild, and validate. Keep versioned fit
descriptions so results can be reproduced across engine changes.

The compiled engine has its own one-step undo: when an upgrade's engine
build fails, the previous engine is already back; to undo an upgrade that
built but behaves worse, run from the OneFit-Engine checkout

```bash
perl ../C/tools/engine.pl rollback --c-root ../C --root .
```

which restores the engine files (libraries, headers, `etc/engine.mk`, the
model catalog, `etc/engine.json`) as they were before the last install.
