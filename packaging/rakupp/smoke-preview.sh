#!/bin/sh
# Run only in the fresh smoke container with the preview mounted at /out.
set -eu

cd /out
sha256sum -c SHA256SUMS
dpkg-deb -x ./onefite-rakupp_*.deb /
test -z "$(command -v raku || true)"
test -z "$(command -v rakudo || true)"
test -z "$(command -v rakupp || true)"

root=/opt/onefite-rakupp
version=$(onefite-rakupp --version)
printf '%s\n' "$version" | grep -F 'OneFit-Engine version:'
test "$(onefite-raku++ inverse-laplace --protocol-version)" = 5
test "$(OFE_PATH=/opt/onefite-go onefite-rakupp path --src)" = "$root"
test -f "$root/etc/package-layout"
grep -Fq '"2exp"' "$root/etc/aliases.json"
if [ "${CHECK_PACKAGED_ALIASES:-0}" = 1 ]; then
    test "$(onefite-rakupp path --aliases)" = "$root/etc"
    aliases=$(onefite-rakupp list aliases)
    printf '%s\n' "$aliases" | grep -Eq '"2exp"[[:space:]]*:'
else
    printf '%s\n' 'Packaged alias lookup awaits Phase 0; staged aliases verified.'
fi
