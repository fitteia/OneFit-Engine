#!/usr/bin/env bash
# Install the pinned compiler and its matching standalone runtime.
set -euo pipefail

work=${1:?usage: build-compiler.sh WORK_DIRECTORY INSTALL_PREFIX}
prefix=${2:?usage: build-compiler.sh WORK_DIRECTORY INSTALL_PREFIX}
repository=https://github.com/fitteia/rakupp.git
revision=865d71239970e586319433de315b11ead56f19ea
source="$work/rakupp-source"
mkdir -p "$work"
git init -q "$source"
git -C "$source" fetch --no-tags --depth=1 "$repository" "$revision"
test "$(git -C "$source" rev-parse FETCH_HEAD)" = "$revision"
git -C "$source" checkout --quiet --detach FETCH_HEAD

cmake -S "$source" -B "$work/rakupp-build" -DCMAKE_BUILD_TYPE=Release
cmake --build "$work/rakupp-build" --parallel "${OFE_RAKUPP_BUILD_JOBS:-4}"
cmake --install "$work/rakupp-build" --prefix "$prefix"
mkdir -p "$prefix/share/doc/rakupp"
cp "$source/LICENSE" "$prefix/share/doc/rakupp/"
printf 'Rakupp source: %s\nRakupp revision: %s\n' "$repository" "$revision" \
    > "$prefix/share/doc/rakupp/source.txt"
