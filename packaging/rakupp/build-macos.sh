#!/bin/bash
# Build the standalone native Rakupp executable and test it with a fresh engine root.
set -euo pipefail

if [[ $# != 3 ]]; then
    printf 'Usage: %s SOURCE_CHECKOUT RELEASE_TAG OUTPUT_DIRECTORY\n' "$0" >&2
    exit 2
fi
if [[ $(uname -s) != Darwin || $(uname -m) != arm64 ]]; then
    printf 'Build on Apple Silicon macOS.\n' >&2
    exit 2
fi

source_tree=$(cd "$1" && pwd -P)
version=$2
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
revision=$(git -C "$source_tree" rev-parse HEAD)
if [[ -n $(git -C "$source_tree" status --porcelain) ||
      $(jq -er .version "$source_tree/META6.json") != "$version" ]]; then
    printf 'The source must be a clean checkout with version %s.\n' "$version" >&2
    exit 1
fi
if [[ ${OFE_RAKUPP_CANDIDATE:-0} != 1 ]]; then
    [[ $(git -C "$source_tree" rev-parse "refs/tags/$version^{commit}") == "$revision" ]]
fi

recipe="$source_tree/packaging/rakupp"
plot_version=1.2.0
if ! grep -Fxq "our constant PLOT-GO-VERSION = 'v$plot_version';" "$source_tree/INSTALL"; then
    printf 'The macOS plot-go pin differs from the release.\n' >&2
    exit 1
fi
core_tag=$(sed -n "s/^our constant C-CODE-VERSION = '\([^']*\)';$/\1/p" "$source_tree/INSTALL")
if [[ -z $core_tag || $(awk '$1 == "onefite-c-code" { print $3 }' "$recipe/sources.lock") != "refs/tags/$core_tag" ]]; then
    printf 'The C source tag in INSTALL differs from sources.lock.\n' >&2
    exit 1
fi

mkdir -p "$3"
output=$(cd "$3" && pwd -P)
work=$(mktemp -d "${TMPDIR:-/tmp}/ofe-rakupp-macos.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
work=$(cd "$work" && pwd -P)
name="onefite-rakupp-$version-darwin-arm64"
stage="$work/$name"
mkdir -p "$stage/bin" "$stage/defaults" "$stage/man" "$stage/licenses"

verify_sha256() {
    printf '%s  %s\n' "$2" "$1" | shasum -a 256 -c
}

download() {
    curl --proto '=https' -fLsS --retry 2 -o "$1" "$3"
    verify_sha256 "$1" "$2"
}

copy_notices() {
    local source_dir=$1 dest=$2 notice count=0
    mkdir -p "$dest"
    for notice in "$source_dir"/*; do
        [[ -f $notice ]] || continue
        case $(basename "$notice" | tr '[:upper:]' '[:lower:]') in
            license*|licence*|copying*|notice*|copyright*)
                cp "$notice" "$dest/"
                count=$((count + 1))
                ;;
        esac
    done
    if [[ $count == 0 ]]; then
        for notice in "$source_dir"/README*; do
            [[ -f $notice ]] && cp "$notice" "$dest/"
        done
        printf 'No separate license file in %s; see its META6.json and README.\n' "$source_dir"
    fi
}

unset RAKULIB RAKUPP_NO_AOT
export CXX=/usr/bin/clang++
export SDKROOT
SDKROOT=$(xcrun --sdk macosx --show-sdk-path)
export MACOSX_DEPLOYMENT_TARGET=15.0
export RAKUPP_HOME="$work/tool"
bash "$recipe/build-compiler.sh" "$work" "$RAKUPP_HOME" > "$output/rakupp-compiler.log" 2>&1 || {
    tail -100 "$output/rakupp-compiler.log" >&2
    exit 1
}
rakupp="$RAKUPP_HOME/bin/rakupp"
"$rakupp" --version
copy_notices "$RAKUPP_HOME/share/doc/rakupp" "$stage/licenses/rakupp"

modules=()
while IFS=$'\t' read -r module identity checksum url; do
    [[ -z $module || $module == \#* ]] && continue
    module_dir="$work/modules/$module"
    mkdir -p "$module_dir"
    download "$work/$module.tar.gz" "$checksum" "$url"
    tar -xzf "$work/$module.tar.gz" --strip-components 1 -C "$module_dir"
    actual=$(jq -er '"\(.name):ver<\(.version)>:auth<\(.auth // "")>"' "$module_dir/META6.json")
    if [[ $module == Crypt-Random ]]; then
        # The archive omits auth, although REA identifies its author.
        [[ $actual == 'Crypt::Random:ver<0.4.1>:auth<>' ]]
    else
        [[ $actual == "$identity" ]]
    fi
    copy_notices "$module_dir" "$stage/licenses/raku-modules/$module"
    cp "$module_dir/META6.json" "$stage/licenses/raku-modules/$module/"
    modules+=("$module_dir")
done < "$recipe/modules.lock"
cp "$recipe/modules.lock" "$stage/licenses/raku-modules/"

cro="$work/modules/Cro-HTTP"
cookie="$cro/lib/Cro/HTTP/Cookie.rakumod"
verify_sha256 "$cookie" 919c136adff78385541f98c13cabecbcdd3cedfd802b8b74fe15d4f925bf7401
patch -f -F 0 -d "$cro" -p1 < "$recipe/cookie-0.8.13.patch"
"$rakupp" -c "$cookie"
cp "$recipe/cookie-0.8.13.patch" "$stage/licenses/raku-modules/Cro-HTTP/"

printf '[]\n' > "$work/empty-index.json"
export RAKUPP_INSTALL_INDEX="$work/empty-index.json"
export RAKUPP_INSTALL_REA_INDEX="$work/empty-index.json"
store="$work/module-store"
"$rakupp" install --no-test --to="$store" "${modules[@]}"

# This default also lets the binary run directly with standard Homebrew.
# The formula passes its own engine root so other prefixes work as well.
mkdir "$work/source"
git -C "$source_tree" archive HEAD | tar -xf - -C "$work/source"
FILE="$work/source/bin/onefite" python3 - <<'PY'
import os
from pathlib import Path

path = Path(os.environ["FILE"])
source = path.read_text()
placeholder = '"%OFE-PATH%"'
if source.count(placeholder) != 1:
    raise SystemExit("Expected one engine-root placeholder in bin/onefite")
path.write_text(source.replace(placeholder, '"/opt/homebrew/var/onefite-rakupp"'))
PY
(
    cd "$work/source"
    "$rakupp" --exe --standalone -Ilib "-Iinst#$store" bin/onefite -o "$stage/bin/onefite-rakupp"
) 2>&1 | tee "$work/build.log"
grep -Eq '^--exe: embedded .*Cro::HTTP::Cookie( |$)' "$work/build.log"
"$rakupp" --exe-info "$stage/bin/onefite-rakupp" > "$output/rakupp-exe-info.txt"
if ! sed 's/^RAKUPP-EXE-MANIFEST //' "$output/rakupp-exe-info.txt" | jq -e '.mode == "native"' >/dev/null; then
    cat "$output/rakupp-exe-info.txt" >&2
    echo "Rakupp fell back to bundle mode." >&2
    exit 1
fi
lipo "$stage/bin/onefite-rakupp" -verify_arch arm64
{
    printf 'OFE-Raku: %s (%s)\nplot-go: %s\n' "$version" "$revision" "$plot_version"
    cat "$RAKUPP_HOME/share/doc/rakupp/source.txt" "$output/rakupp-exe-info.txt"
    otool -L "$stage/bin/onefite-rakupp"
} > "$stage/build-info.txt"

plot_archive="plot-go-$plot_version-darwin-arm64.zip"
download "$work/$plot_archive" f13e43486fd59c66cf3d939fb89d3402cd57393438628feef3da48c072455368 \
    "https://github.com/fitteia/OneFit-Engine-plot/releases/download/v$plot_version/$plot_archive"
unzip -q "$work/$plot_archive" -d "$work/plot-go"
plot_dir="$work/plot-go/${plot_archive%.zip}"
install -m 755 "$plot_dir/plot-go" "$stage/bin/plot-go"
copy_notices "$plot_dir" "$stage/licenses/plot-go"
cp "$plot_dir/THIRD-PARTY-LICENSES.txt" "$stage/licenses/plot-go/"

cp "$source_tree/LICENSE" "$stage/licenses/OneFit-Engine.txt"
cp "$source_tree/etc/OFE/default/"{makefile,aliases.json} "$source_tree/META6.json" "$stage/defaults/"
cp "$source_tree/onefite.1" "$stage/man/onefite-rakupp.1"
bash "$recipe/bundle-sources.sh" "$stage/engine-sources"

archive="$name.tar.gz"
COPYFILE_DISABLE=1 tar -czf "$output/$archive" -C "$work" "$name"
(
    cd "$output"
    shasum -a 256 "$archive" > "$archive.sha256"
)
