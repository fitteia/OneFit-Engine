#!/usr/bin/env bash
# Build the OFE-Raku Debian package on Debian 13, ARM64 or amd64 (the build
# machine's architecture). A preview by default; with OFE_RAKUPP_RELEASE=TAG
# a release: the Debian version is the tag (a pre-release 1.3.0-pre1 becomes
# 1.3.0~pre1, so it sorts before 1.3.0), and the packaged sources must be
# the tag's.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
source_tree=$(cd "$here/../.." && pwd)
output=${1:?usage: build.sh OUTPUT_DIRECTORY}
source_git=(git -c "safe.directory=$source_tree" -C "$source_tree")
dirty=$("${source_git[@]}" --no-optional-locks status --porcelain)
if [[ -n "$dirty" ]]; then
    printf 'Build from a clean OFE-Raku checkout. Uncommitted files:\n%s\n' "$dirty" >&2
    exit 1
fi

source_c_tag=$(sed -n "s/^our constant C-CODE-VERSION = '\([^']*\)';$/\1/p" "$source_tree/INSTALL")
bundle_c_ref=$(awk '$1 == "onefite-c-code" { print $3 }' "$here/sources.lock")
if [[ -z "$source_c_tag" || "$bundle_c_ref" != "refs/tags/$source_c_tag" ]]; then
    printf 'C source pin mismatch: INSTALL uses %s, sources.lock uses %s.\n' \
        "$source_c_tag" "$bundle_c_ref" >&2
    exit 1
fi

mkdir -p "$output"
output=$(cd "$output" && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT

target=/opt/onefite-rakupp
arch=$(dpkg --print-architecture)
plot_version=1.2.0
case "$arch" in
    arm64)
        plot_zip="plot-go-$plot_version-linux-arm64.zip"
        plot_sha=18bd45c818f012e7ef85d57b7646b60d5d1332f6be4496029fbbed07f2909bd6 ;;
    amd64)
        plot_zip="plot-go-$plot_version-linux-amd64.zip"
        plot_sha=cca8d71bf166bff4c601e97e3023d069ec5d5ae3c0dea6fe502b33d901652184 ;;
    *) echo "Build on Debian 13 ARM64 or amd64 (this is $arch)" >&2; exit 1 ;;
esac
revision=$("${source_git[@]}" rev-parse --short=12 HEAD)
commit_time=$("${source_git[@]}" show -s --format=%ct "$revision")
ofe_version=$(jq -er .version "$source_tree/META6.json")
release=${OFE_RAKUPP_RELEASE:-}
candidate=${OFE_RAKUPP_CANDIDATE:-0}
if [[ -n "$release" ]]; then
    [[ "$release" = "$ofe_version" ]] || {
        printf 'Release %s but META6.json says %s\n' "$release" "$ofe_version" >&2
        exit 1
    }
    # Candidate builds have the final package version before the tag exists.
    if [[ "$candidate" != 1 ]]; then
        "${source_git[@]}" rev-parse -q --verify "refs/tags/$release^{commit}" >/dev/null || {
            printf 'No tag %s\n' "$release" >&2
            exit 1
        }
        "${source_git[@]}" diff --quiet "refs/tags/$release" HEAD -- . ':(exclude)packaging' ':(exclude).github' || {
            printf 'The sources differ from tag %s outside packaging/:\n' "$release" >&2
            "${source_git[@]}" diff --stat "refs/tags/$release" HEAD -- . ':(exclude)packaging' ':(exclude).github' >&2
            exit 1
        }
    fi
    version=${release//-/\~}
    build_kind="release $release"
else
    version="0.0.0+git.$commit_time.$revision"
    build_kind="development build"
fi
artifact="$output/onefite-rakupp_${version}_${arch}.deb"
mode=${OFE_RAKUPP_MODE:-exe}
if [[ -n "$release" && "$mode" != exe ]]; then
    echo "Release packages require Rakupp native compilation." >&2
    exit 1
fi
case "$mode" in
    bundle|exe) ;;
    *) printf 'Unsupported Rakupp build mode: %s\n' "$mode" >&2; exit 1 ;;
esac

(
    . /etc/os-release
    [[ "$ID" = debian && "$VERSION_CODENAME" = trixie ]]
) || { echo 'Build on Debian 13 (trixie)' >&2; exit 1; }

download() {
    local file=$1 digest=$2 url=$3
    if [[ -n ${OFE_RAKUPP_DOWNLOAD_CACHE:-} && -f "$OFE_RAKUPP_DOWNLOAD_CACHE/${file##*/}" ]]; then
        cp "$OFE_RAKUPP_DOWNLOAD_CACHE/${file##*/}" "$file"
    else
        curl --proto '=https' -fLsS --retry 2 -o "$file" "$url"
    fi
    printf '%s  %s\n' "$digest" "$file" | sha256sum --status -c || {
        printf 'Checksum mismatch: %s\n' "$url" >&2
        return 1
    }
}

export RAKUPP_HOME="$scratch/tool"
unset RAKULIB RAKUPP_NO_AOT
bash "$here/build-compiler.sh" "$scratch" "$RAKUPP_HOME" > "$output/rakupp-compiler.log" 2>&1 || {
    tail -100 "$output/rakupp-compiler.log" >&2
    exit 1
}
rakupp="$RAKUPP_HOME/bin/rakupp"
"$rakupp" --version

notice="$scratch/THIRD-PARTY-LICENSES.txt"
cat "$RAKUPP_HOME/share/doc/rakupp/"{source.txt,LICENSE} > "$notice"
dist_paths=()
while IFS=$'\t' read -r name identity checksum url; do
    [[ -z "$name" || "$name" = \#* ]] && continue
    archive="$scratch/$name.tar.gz"
    download "$archive" "$checksum" "$url"
    module_dir="$scratch/modules/$name"
    mkdir -p "$module_dir"
    tar --no-same-owner --strip-components=1 -xzf "$archive" -C "$module_dir"
    got=$(jq -r '"\(.name):ver<\(.version)>:auth<\(.auth // "")>"' "$module_dir/META6.json")
    # The archived Crypt::Random META6.json omits auth, although REA identifies its author.
    if [[ "$name" = Crypt-Random ]]; then
        [[ "$got" = 'Crypt::Random:ver<0.4.1>:auth<>' ]]
    else
        [[ "$got" = "$identity" ]] || { printf 'Module identity mismatch: %s\n' "$name" >&2; exit 1; }
    fi
    dist_paths+=("$module_dir")
    printf '\n\n%s\nSource: %s\nSHA256: %s\n\n' "$identity" "$url" "$checksum" >> "$notice"
    mapfile -d '' -t licenses < <(find "$module_dir" -maxdepth 1 -type f \
        \( -iname 'license*' -o -iname 'licence*' -o -iname 'copying*' -o -iname 'notice*' -o -iname 'copyright*' \) -print0 | sort -z)
    if ((${#licenses[@]})); then
        for license in "${licenses[@]}"; do
            printf '%s\n' "${license##*/}" >> "$notice"
            cat "$license" >> "$notice"
            printf '\n' >> "$notice"
        done
    else
        # These releases carry their license and copyright notice in README.md.
        case "$name" in Crypt-Random|File-Temp) cat "$module_dir/README.md" >> "$notice" ;; *)
            printf 'No license file found for %s\n' "$identity" >&2
            exit 1
        esac
    fi
done < "$here/modules.lock"

cookie="$scratch/modules/Cro-HTTP/lib/Cro/HTTP/Cookie.rakumod"
printf '%s  %s\n' 919c136adff78385541f98c13cabecbcdd3cedfd802b8b74fe15d4f925bf7401 "$cookie" \
    | sha256sum -c
patch --batch --forward --fuzz=0 -d "$scratch/modules/Cro-HTTP" -p1 < "$here/cookie-0.8.13.patch"
"$rakupp" -c "$cookie"
printf '\nCro::HTTP::Cookie build patch: https://github.com/ash/rakupp/issues/340\n' >> "$notice"

# Only the locked local distributions are available to the resolver.
printf '[]\n' > "$scratch/empty-index.json"
export RAKUPP_INSTALL_INDEX="$scratch/empty-index.json"
export RAKUPP_INSTALL_REA_INDEX="$scratch/empty-index.json"
store="$scratch/store"
"$rakupp" install --no-test --to="$store" "${dist_paths[@]}"

# Stage committed CLI sources without local engine files or precomp caches.
mkdir -p "$scratch/src/bin"
"${source_git[@]}" archive "$revision" bin/onefite lib | tar -xf - -C "$scratch/src"
path_file="$scratch/src/bin/onefite"
TARGET_ROOT="$target" perl -0777 -pi -e '
    my $count = s/(constant OFE-PATH[ \t]*=[^\n]*?)%OFE-PATH%/${1}$ENV{TARGET_ROOT}/g;
    die "Expected one OFE-PATH placeholder in bin/onefite\n" unless $count == 1;
' "$path_file"

stage="$scratch/package"
root="$stage$target"
mkdir -p "$stage/DEBIAN" "$stage/usr/bin" "$stage/usr/share/doc/onefite-rakupp" "$stage/usr/share/man/man1"
mkdir -p "$root/bin" "$root/etc/OFE/default" "$root/share/engine-sources"
install -m 644 /dev/null "$root/etc/package-layout"
install -m 644 "$source_tree/etc/OFE/default/aliases.json" "$root/etc/aliases.json"
jq -e 'type == "object" and has("2exp")' "$root/etc/aliases.json" > /dev/null
(
    cd "$scratch/src"
    "$rakupp" "--$mode" --standalone -Ilib "-Iinst#$store" bin/onefite -o "$root/bin/onefite-rakupp"
) 2>&1 | tee "$output/rakupp-build.log"
grep -q -E '^--(exe|bundle): embedded .*Cro::HTTP::Cookie( |$)' "$output/rakupp-build.log"
if [[ "$mode" = bundle ]]; then
    printf '%s\n' 'Native Raku routines: 0 (explicit interpreter bundle)' > "$output/native-routines.txt"
else
    grep 'routines compiled natively' "$output/rakupp-build.log" > "$output/native-routines.txt" \
        || printf '%s\n' 'Native Raku routines: no count reported by Rakupp' > "$output/native-routines.txt"
fi
"$rakupp" --exe-info "$root/bin/onefite-rakupp" > "$output/rakupp-exe-info.txt"
if [[ "$mode" = exe ]] && ! sed 's/^RAKUPP-EXE-MANIFEST //' "$output/rakupp-exe-info.txt" | jq -e '.mode == "native"' >/dev/null; then
    cat "$output/rakupp-exe-info.txt" >&2
    echo "Rakupp fell back to bundle mode." >&2
    exit 1
fi
cat "$RAKUPP_HOME/share/doc/rakupp/source.txt" "$output/rakupp-exe-info.txt"     > "$stage/usr/share/doc/onefite-rakupp/build-info.txt"
readelf --version-info "$root/bin/onefite-rakupp" > "$output/library-versions.txt"

download "$scratch/$plot_zip" "$plot_sha" \
    "https://github.com/fitteia/OneFit-Engine-plot/releases/download/v$plot_version/$plot_zip"
unzip -q "$scratch/$plot_zip" -d "$scratch/plot"
mapfile -t plot_bins < <(find "$scratch/plot" -type f -name plot-go)
[[ ${#plot_bins[@]} = 1 ]]
install -m 755 "${plot_bins[0]}" "$root/bin/plot-go"
find "$scratch/plot" -type f \( -iname 'license*' -o -iname 'notice*' -o -iname 'copying*' \) \
    -print0 | while IFS= read -r -d '' license; do
        printf '\nOFE-Plot %s (%s)\n' "$plot_version" "${license##*/}" >> "$notice"
        cat "$license" >> "$notice"
    done

"$here/bundle-sources.sh" "$root/share/engine-sources"
install -m 644 "$source_tree/etc/OFE/default/makefile" "$root/etc/OFE/default/"
install -m 644 "$source_tree/META6.json" "$root/"
install -m 644 "$source_tree/LICENSE" "$stage/usr/share/doc/onefite-rakupp/copyright"
install -m 644 "$notice" "$stage/usr/share/doc/onefite-rakupp/"
install -m 644 "$source_tree/onefite.1" "$stage/usr/share/man/man1/onefite-rakupp.1"
ln -s onefite-rakupp.1 "$stage/usr/share/man/man1/ofepp.1"
install -m 755 "$here/launcher" "$stage/usr/bin/onefite-rakupp"
ln -s onefite-rakupp "$stage/usr/bin/onefite-raku++"
ln -s onefite-rakupp "$stage/usr/bin/ofepp"
install -m 755 "$here/postinst" "$stage/DEBIAN/postinst"
install -m 755 "$here/prerm" "$stage/DEBIAN/prerm"
install -m 755 "$here/postrm" "$stage/DEBIAN/postrm"
install -Dm 644 "$here/onefite-rakupp.service" "$stage/usr/lib/systemd/system/onefite-rakupp.service"
install -Dm 644 "$here/onefite-rakupp.default" "$stage/etc/default/onefite-rakupp"
printf '%s\n' /etc/default/onefite-rakupp > "$stage/DEBIAN/conffiles"

# Derive the linked system dependencies from the actual executable.
(
    cd "$scratch"
    mkdir debian
    printf 'Source: onefite-rakupp\n\nPackage: onefite-rakupp\nArchitecture: %s\n' "$arch" > debian/control
    dpkg-shlibdeps -O -e"$root/bin/onefite-rakupp"
) > "$scratch/shlibs"
linked=$(sed -n 's/^shlibs:Depends=//p' "$scratch/shlibs")
[[ -n "$linked" ]]
cat > "$stage/DEBIAN/control" <<CONTROL
Package: onefite-rakupp
Version: $version
Section: science
Priority: optional
Architecture: $arch
Maintainer: Pedro Sebastiao <pedro.jose.sebastiao@tecnico.ulisboa.pt>
Depends: $linked, gcc, gfortran, make, binutils, git, perl, libperl-dev, libssl-dev, fonts-urw-base35, zip, unzip, init-system-helpers, procps
Suggests: grace, ghostscript, hdf5-tools, poppler-utils, ffmpeg
Description: OneFit-Engine ${ofe_version} CLI built with Rakupp ($build_kind)
 Nonlinear fitting CLI with the native engine sources pinned for offline setup.
 Built from OFE-Raku commit $revision ($build_kind).
CONTROL

dpkg-deb --root-owner-group --build "$stage" "$artifact"
(cd "$output" && sha256sum "${artifact##*/}" > SHA256SUMS)
