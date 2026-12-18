# OFE-Raku Debian package

This folder builds the `onefite-rakupp` Debian package from the OFE-Raku
checkout in a Debian 13 container, for the build machine's architecture
(ARM64 or amd64). Its install script uses the bundled fitting sources to
configure the engine offline.

**Releases.** On each version tag, the
[package workflow](../../.github/workflows/rakupp-package.yml) builds and
tests the package on ARM64 and amd64 and attaches both `.deb` files and
their `.sha256` checksums to the tag's GitHub release page. A tag with no
release page (a pre-release) keeps them as workflow artifacts. With `OFE_RAKUPP_RELEASE=TAG`,
`build.sh` makes the Debian version the tag (`1.3.0-pre1` becomes
`1.3.0~pre1`, which sorts before `1.3.0`) and refuses sources that differ
from the tag's outside `packaging/` and `.github/`. A tag pushed before
the workflow existed is built by pushing a branch `release-package/TAG`
at such a commit; delete the branch afterwards.

**Previews.** Without `OFE_RAKUPP_RELEASE`, the version is
`0.0.0+git.` followed by the commit timestamp and short hash. A rebased or
cherry-picked commit can sort out of order relative to the commits it
replaces. Installing a preview over a real release is a Debian downgrade.
The [preview workflow template](workflow-preview.yml) uploads the tested
package, checksums and build information as an unpublished artifact for
review. Copy the template to `.github/workflows/rakupp-package-preview.yml`
to enable the build with a workflow-scoped GitHub credential.

Build from a clean checkout. The build checks that the C engine tag in
`sources.lock` matches `INSTALL`.

```sh
docker build --tag ofe-rakupp-builder packaging/rakupp
out=$(mktemp -d)
docker run --rm --volume "$PWD:/src:ro" --volume "$out:/out" \
  ofe-rakupp-builder bash /src/packaging/rakupp/build.sh /out
docker build --target package-test --tag ofe-rakupp-package-test packaging/rakupp
docker run --rm --network none --volume "$out:/out:ro" \
  --env CONFIGURE_PACKAGE=1 --env CHECK_PACKAGED_ALIASES=1 \
  --volume "$PWD/packaging/rakupp/smoke-preview.sh:/smoke-preview.sh:ro" \
  ofe-rakupp-package-test sh /smoke-preview.sh
```

The build compiles the Rakupp fork revision in `build-compiler.sh`.
Third-party module archives are checked against `modules.lock`, and the
module installer resolves against the locked, unpacked distributions.

## Rechecking Rakupp workarounds

When updating the Rakupp pin, check both upstream issues and test the exact
release being pinned. An upstream fix may land before a release includes it.

- **Cro Cookie parser.** The temporary patch applies to Cro::HTTP 0.8.13.
  Build the package without the patch and verify that the packaged web
  service starts before dropping it. Check multipart uploads separately
  through `/fit`, `/plot`, and `/convert`.
  [Rakupp #340](https://github.com/ash/rakupp/issues/340)
- **Nested array attribute assignment.** Run the issue reproducer in
  `--bundle` and `--exe` mode. Both should store a hash through the nested
  assignment. If restoring that assignment in OFE-Raku, verify that both
  Inverse Laplace stack paths render in each mode: drawing during the
  solve and drawing from saved results with `--stack-results`.
  [Rakupp #342](https://github.com/ash/rakupp/issues/342)

## Package contents and build modes

The package carries the engine source commits in `sources.lock`, using the
same manifest as OFE-Go's offline installer. The MINUIT pin includes the
clean-target fix for fresh builds. Both workflows
check installation, version, protocol, runtime path, a real fit, reinstall,
removal and purge. Plain removal keeps the private engine tree for a
reinstall. Purge removes that tree, including its extension checkouts.
Extension repositories stored elsewhere and each user's
`~/.local/share/onefite-rakupp` stay in place.

On systemd hosts, installation enables and starts `onefite-rakupp.service`
after the fitting engine is configured. It listens on loopback and reads
its preferred port from `/etc/default/onefite-rakupp` (`PORT=8142` by
default). Edit that file and run `sudo systemctl restart onefite-rakupp`
to change the port. If the preferred port is taken, the service moves to
a free port, skips OFE-GUI's port 8143 and reports the port in its journal.
The same file sets the address (`IP=127.0.0.1`). The service refuses a
non-loopback address unless `ALLOW_PUBLIC=--allow-public` is also set, and
then logs a WARNING: anyone who reaches it can run fits, so open it only on
a trusted, firewalled network. `ALLOWED_HOSTS` lists extra host names
browsers may use (IP addresses, localhost and the machine's own name
always work). Debian preserves local edits to this conffile on upgrade.
To carry over a Rakudo source service's bind settings, set them in this
file before restarting the packaged service.
It runs under a dynamic systemd account and keeps its
web jobs and logs in `/var/lib/onefite-rakupp`. Package removal and purge
preserve that service data. Installation respects the local Debian
service policy and upgrades preserve an administrator's disablement.

The release and preview build default to `--exe --standalone` and check
the executable manifest for native mode. Previews can set
`OFE_RAKUPP_MODE=bundle` in the build container. The build records the
compiler revision, native routine count and ELF version requirements.
The Cro binding needs the unversioned `libssl.so`, supplied by `libssl-dev`
on Debian. The launcher puts packaged C and plotting helpers first on PATH.

The preview stages the layout marker and default aliases inside the engine
root. The workflow checks both files on every build. With the Phase 0 path
module present, it also checks that the installed CLI resolves its packaged
alias directory and lists the built-in `2exp` alias.
To repeat that part locally after Phase 0, pass `--env CHECK_PACKAGED_ALIASES=1`
to the smoke container.

Before wiring the package into the suite release, test upgrades and run the test suite
through `ONEFITE_TEST_BIN` and review the resulting artifact. Exercise both launcher
names and the spawned CLI invocations in parallel fits, jobs files, and
HTTP fit, plot and convert. Include a child run with an explicit engine
root to verify it carries through from the parent. Run Debian install and
removal checks in throwaway containers.
