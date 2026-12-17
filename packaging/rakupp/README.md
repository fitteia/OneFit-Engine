# OFE-Raku Debian preview

This folder builds the first ARM64 prototype from the OFE-Raku checkout
using a Debian 13 container. The preview has a development version and
is intended for unpacking and inspection. The maintainer script requires
the separate OFE-Raku doctor work before a package can be configured.
The preview workflow template uploads an artifact and does not publish releases.
It is kept here for review; a maintainer with GitHub workflow permission
can activate it under .github/workflows/rakupp-package-preview.yml.

```sh
docker build --tag ofe-rakupp-builder packaging/rakupp
out=$(mktemp -d)
docker run --rm --volume "$PWD:/src:ro" --volume "$out:/out" \
  ofe-rakupp-builder bash /src/packaging/rakupp/build.sh /out
docker build --target smoke --tag ofe-rakupp-smoke packaging/rakupp
docker run --rm --network none --volume "$out:/out:ro" ofe-rakupp-smoke sh -ec '
  cd /out
  sha256sum -c SHA256SUMS
  dpkg-deb -x ./onefite-rakupp_*.deb /
  onefite-rakupp --version
  onefite-raku++ inverse-laplace --protocol-version
  onefite-rakupp path --src
'
```

The pinned Rakupp release and third-party module archives are verified before
use. The module installer resolves against the locked, unpacked
distributions. The temporary Cookie patch applies to Cro::HTTP 0.8.13 only.
Remove it after verifying a Rakupp release that fixes
[issue #340](https://github.com/ash/rakupp/issues/340).

The package carries the engine source commits in `sources.lock`, using the
same manifest as OFE-Go's offline installer. The MINUIT pin records the
revision used for the OFE-Raku 1.2.2 comparison on .116. The initial workflow
checks unpacking, version, protocol, and runtime path. The preview defaults
to the interpreter bundle. Set `OFE_RAKUPP_MODE=exe` in the build container
to compare native code generation after the source changes land. The build
records the native routine count and ELF version requirements for review.
The Cro binding needs the unversioned `libssl.so`, supplied by `libssl-dev`
on Debian. The launcher puts packaged C and plotting helpers first on PATH.

After the doctor work merges, add the offline package configure and upgrade
checks, exercise actual fits with the built binary through
`ONEFITE_TEST_BIN`, and review the resulting artifact before wiring it into
the suite release. Run Debian install and removal checks in throwaway
containers. A package smoke test should never replace a running OFE service.
