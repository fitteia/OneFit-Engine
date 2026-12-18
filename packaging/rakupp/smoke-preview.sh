#!/bin/sh
# Run only in a disposable container with the preview mounted at /out.
set -eu

cd /out
sha256sum -c SHA256SUMS
test -z "$(command -v raku || true)"
test -z "$(command -v rakudo || true)"
test -z "$(command -v rakupp || true)"

if [ "${CONFIGURE_PACKAGE:-0}" = 1 ]; then
    if [ -d /previous ]; then
        (cd /previous && sha256sum -c SHA256SUMS && dpkg -i ./onefite-rakupp_*.deb)
        onefite-rakupp --version | grep -F "OneFit-Engine version: ${PREVIOUS_VERSION:?missing PREVIOUS_VERSION}"
        printf 'PORT=8242\n' > /etc/default/onefite-rakupp
    fi
    dpkg -i ./onefite-rakupp_*.deb
else
    dpkg-deb -x ./onefite-rakupp_*.deb /
fi

root=/opt/onefite-rakupp
version=$(onefite-rakupp --version)
printf '%s\n' "$version" | grep -F 'OneFit-Engine version:'
test "$(onefite-raku++ inverse-laplace --protocol-version)" = 5
test "$(ofepp inverse-laplace --protocol-version)" = 5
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

if [ "${CONFIGURE_PACKAGE:-0}" = 1 ]; then
    onefite-rakupp doctor
    service_link=/etc/systemd/system/multi-user.target.wants/onefite-rakupp.service
    service_config=/etc/default/onefite-rakupp
    test -L "$service_link"
    if [ -d /previous ]; then
        grep -Fxq 'PORT=8242' "$service_config"
    else
        grep -Fxq 'PORT=8142' "$service_config"
    fi
    work=$(mktemp -d)
    trap 'rm -rf -- "$work"' EXIT
    (
        cd "$work"
        printf '1 3.1 0.1\n2 4.9 0.1\n3 7.2 0.1\n4 8.8 0.1\n5 11 0.1\n' > linear.dat
        onefite-rakupp fit 'y(x,a:1,b:1)=a+b*x' linear.dat --no-plot --workers=1 > fit.log 2>&1 ||
            { cat fit.log; exit 1; }
        grep '^linear, 5, 9.1,' fit.log
    )
    if [ -n "${NATIVE_VERSION:-}" ]; then
        bash /smoke-native.sh "$root" "$NATIVE_VERSION" /usr/share/doc/onefite-rakupp/build-info.txt
    fi
    printf 'PORT=8242\n' > "$service_config"
    dpkg -i ./onefite-rakupp_*.deb > "$work/reinstall.log" 2>&1 ||
        { cat "$work/reinstall.log"; exit 1; }
    grep 'nothing rebuilt' "$work/reinstall.log"
    grep -Fxq 'PORT=8242' "$service_config"
    dpkg -r onefite-rakupp
    test ! -e /usr/bin/onefite-rakupp
    test ! -L /usr/bin/onefite-raku++
    test ! -L /usr/bin/ofepp
    test -f "$root/etc/engine.json"
    grep -Fxq 'PORT=8242' "$service_config"
    state="$HOME/.local/share/onefite-rakupp"
    mkdir -p "$state"
    touch "$state/purge-test"
    dpkg --purge onefite-rakupp
    test ! -e "$root"
    test -f "$state/purge-test"
    test ! -L "$service_link"
    test ! -e "$service_config"
fi
