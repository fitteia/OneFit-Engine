#!/usr/bin/env bash
# Run with the package installed in a disposable build environment.
set -euo pipefail

cli=$(command -v ofepp)
root=$1
version=$2
work=$(mktemp -d)
work=$(cd "$work" && pwd -P)
listener=
cleanup() {
    if [[ -n $listener ]]; then
        kill "$listener" 2>/dev/null || true
        wait "$listener" 2>/dev/null || true
    fi
    rm -rf -- "$work"
}
trap cleanup EXIT
export XDG_STATE_HOME="$work/state" XDG_CACHE_HOME="$work/cache"
export XDG_CONFIG_HOME="$work/config" XDG_DATA_HOME="$work/data"
cd "$work"

"$cli" --version | grep -F "OneFit-Engine version: $version"
test "$("$cli" path --src)" = "$root"
mkdir 'alternate root'
test "$("$cli" path --src --ofe-path "$work/alternate root")" = "$work/alternate root"
test "$("$cli" inverse-laplace --protocol-version)" = 5
test "$("$cli" test list)" = $'fit\nparity'
"$cli" test | grep -Fx 'onefite-rakupp: linear test fit passed'
grep -Fq 'RAKUPP-EXE-MANIFEST' "$3"
sed -n 's/^RAKUPP-EXE-MANIFEST //p' "$3" | jq -e '.mode == "native"' >/dev/null

printf '1 3.1 0.1\n2 4.9 0.1\n3 7.2 0.1\n4 8.8 0.1\n5 11 0.1\n' > linear.dat
model='y(x,a:1,b:1)=a+b*x'
if ! "$cli" fit "$model" linear.dat --no-plot --workers=1 --no-parallel \
    '--fit-methods=simp scan min' --save-to="$work/job-a.json" > fit.log 2> fit.err; then
    cat fit.log fit.err >&2
    exit 1
fi
grep '^linear, 5, 9.1,' fit.log
if grep -E 'not defined.*continue|without match' fit.err; then
    exit 1
fi
test -s job-a.json
cp job-a.json job-b.json
"$cli" fit job-a.json job-b.json --no-plot --jobs=2 | tee batch.log
find . -name batch.json -exec jq -e '
    (.fits | length == 2) and
    all(.fits[]; .state == "done" and .exit == 0)
' {} + > batch-check.log
grep -Fxq true batch-check.log

# The disposable runner has no other OFE service. Port 8142 is its default.
port=8142
"$cli" start-web-engine --ip=127.0.0.1 --port="$port" > web.log 2>&1 &
listener=$!
for retry in {1..60}; do
    if curl --noproxy '*' -sf --connect-timeout 1 "http://127.0.0.1:$port/list" > models.out; then
        break
    fi
    if ! kill -0 "$listener" 2>/dev/null; then cat web.log; exit 1; fi
    sleep .25
done
if ! curl --noproxy '*' -fsS --max-time 40 -o web-fit.log \
    -F file=@linear.dat -F "function=$model" -F no-plot=yes "http://127.0.0.1:$port/fit"; then
    cat web.log >&2
    exit 1
fi
grep '^linear, 5, 9.1,' web-fit.log
