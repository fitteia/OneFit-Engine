use v6;

# onefite doctor --install: (re)build the fitting engine of this
# OneFit-Engine's root (installed, or --ofe-path DIR), as onefite-go's
# doctor --install does for its own:
#
#  1. the minuit and onefite-c-code checkouts - from the network (a source
#     install: onefite-c-code at the tag its INSTALL pins, as INSTALL does),
#     or with --sources DIR from a package's bundled sources (DIR/sources.json
#     and git bundles; checkouts only move forward). A package installs only
#     from its bundled sources;
#  2. the per-fit makefile's machine settings (what INSTALL's `make set`
#     writes there);
#  3. onefite-c-code's tools/engine.pl install, which builds minuit, the core
#     and the extensions, link-tests them and puts the previous engine back
#     when anything fails. --if-changed, --keep-minuit, the MINUIT limit and
#     the extension options go to it unchanged.
#
# The checkouts and engine.pl's command line come from OneFit::EngineBuild,
# which INSTALL uses too. Nothing outside the engine files is touched: the
# command links are --relink's.

unit module OneFit::DoctorInstall;

use JSON::Fast;
use OneFit::Path;
use OneFit::EngineBuild;

class X::OFE::DoctorInstall is Exception {
    has Str $.message is required;
}
sub fail-install(Str $m) { die X::OFE::DoctorInstall.new(message => $m) }

# The checkouts an install of this layout builds from: a package's inside
# src/, a source install's siblings (an existing C checkout found by
# c-code-root, else ../C, where INSTALL puts it).
sub engine-checkouts(--> List) {
    my $root = ofe-path();
    return ("$root/src/c-code", "$root/src/minuit") if ofe-layout() eq 'package';
    my $c = c-code-root();
    $c = "$root/../C" unless $c.IO.d;
    ($c, minuit-dir())
}

# DIR/sources.json, as onefite-go's doctor and a package's build write it.
sub read-sources(Str $dir --> Hash) {
    my $f = "$dir/sources.json".IO;
    fail-install("--sources: no $f") unless $f.f;
    my %s = try { from-json($f.slurp) } // fail-install("--sources: $f is not readable JSON");
    for <minuit onefite-c-code> -> $k {
        fail-install("--sources: $f lacks $k")
            unless %s{$k} ~~ Associative && %s{$k}<bundle> && %s{$k}<commit>;
    }
    %s
}

our sub doctor-install(
    :$minuit,                 # MINUIT's limit, only when given (else engine.pl keeps the recorded one)
    Bool :$keep-minuit = False,
    Str  :$sources = '',
    Bool :$if-changed = False,
    :@extension,              # NAME[=URL[@REF]], repeatable
    Bool :$no-default-extensions = False,
    Str  :$enable-extensions = '',
    Str  :$extensions-ref = 'main',
) is export {
    my $root = ofe-path();
    fail-install("--install: $root is not a folder") unless $root.IO.d;
    fail-install("--install: $root is not writable (an install there needs sudo)") unless $root.IO.w;
    my $package = ofe-layout() eq 'package';
    my ($c, $minuit-dir) = engine-checkouts();
    my $src = $sources ?? $sources.IO.absolute.Str !! '';

    # 1. the sources
    if $src {
        fail-install("--sources: $src is not a folder") unless $src.IO.d;
        my %s = read-sources($src);
        # a previous build left minuit's d506cm.inc patched
        run('git', '-C', $minuit-dir, 'checkout', '--', 'minuit/d506cm.inc', :out, :err)
            if "$minuit-dir/.git".IO.d;
        for (%s<onefite-c-code>, $c, 'onefite-c-code'), (%s<minuit>, $minuit-dir, 'minuit') -> ($e, $dir, $what) {
            update-from-bundle($dir, "$src/{ $e<bundle> }", repo => ($e<repo> // ''),
                commit => ~$e<commit>, branch => ($e<branch> // ''), :$what);
        }
    }
    elsif $package {
        fail-install("--install: a package builds its engine from its own bundled sources:\n"
            ~ "  onefite-rakupp doctor --install --sources=$root/share/engine-sources");
    }
    else {
        my $tag = pinned-c-code($root);
        fail-install("--install: no onefite-c-code tag pinned in $root/INSTALL") unless $tag;
        unless $keep-minuit && "$root/lib/libminuit.a".IO.f && !$minuit.defined {
            update-checkout($minuit-dir, MINUIT-URL, :reset(['minuit/d506cm.inc']));
        }
        update-checkout($c, C-CODE-URL, :$tag);
    }
    fail-install("--install: no tools/engine.pl in $c (onefite-c-code too old for doctor --install)")
        unless "$c/tools/engine.pl".IO.f;

    # 2. the per-fit makefile, as `make set` writes it
    my $arch = machine-arch();
    my $perlcore = perl-core();
    set-fit-makefile($root, :$arch, pv => perl-version(), :$perlcore);

    # 3. the build
    my $enable = $enable-extensions;
    $enable = 'false' if $no-default-extensions;
    my @ext = extension-args(:git, enable-extensions => $enable,
        extension => @extension.join(','), default-extensions => !$no-default-extensions,
        :$extensions-ref);
    my @cmd = engine-install-command(:$c, :$root, :$minuit-dir, :$minuit,
        os => engine-os(), :$arch, bindir => tools-bin-dir(), :$perlcore,
        extensions => @ext, :$keep-minuit, sources => $src, :$if-changed);
    note "===> { @cmd.join(' ') }";
    fail-install("installing the engine failed - the previously installed engine, if any, is unchanged")
        if run(|@cmd, :cwd($c)).exitcode;

    # a source install records its engine files as INSTALL does
    if !$package && "$root/Build.rakumod".IO.f {
        try {
            EVALFILE("$root/Build.rakumod").new.write-site-manifest($root, bindir => tools-bin-dir(), :strict);
            CATCH { default { note "===> could not write $root/MANIFEST.site: { .message }" } }
        }
    }
}
