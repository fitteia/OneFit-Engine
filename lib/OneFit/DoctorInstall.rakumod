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

use nqp;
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

# ---- onefite doctor --relink ------------------------------------------------
#
# Restores this install's own command links without building anything, with
# INSTALL's rules (and OFE-Go's doctor --relink's): a missing link is made, and
# a link that leads to a live OneFit-Engine Raku launcher (this install's, or an
# older path of it) is pointed at this one. Anything else - a file, a link to
# another program, a dead link (nothing shows whose it was) - is reported and
# never replaced.
#
#  - a source install to the site: /usr/local/bin/onefite-raku and ofe, and
#    /usr/local/bin/onefite while it is missing or already a Raku launcher's
#    (the engine installed first keeps the plain name: OFE-Go's is left alone);
#  - a source install to one user: onefite in the install's own bin folder;
#  - a package: its commands are dpkg's (/usr/bin/onefite-rakupp,
#    ofepp and onefite-raku++), so nothing to link.
#
# ONEFITE_LAUNCHER and ONEFITE_LINK_DIR, when set, replace the launcher and
# /usr/local/bin - for the tests only.

# The Raku launcher zef installed for onefite (INSTALL's search, in its order).
sub raku-launcher(--> Str) {
    with %*ENV<ONEFITE_LAUNCHER> { return $_ }
    my $home = "$*HOME/.raku/bin/onefite";
    return $home if $home.IO.e;
    for <site home> -> $name {
        with CompUnit::RepositoryRegistry.repository-for-name($name) -> $repo {
            my $l = "$repo/bin/onefite";
            return $l if $l.IO.e;
        }
    }
    ''
}

# A live OneFit-Engine Raku launcher: the script zef writes for onefite
# (#!/usr/bin/env rakudo ... CompUnit::RepositoryRegistry.run-script("onefite")).
sub onefite-launcher(IO::Path $file --> Bool) {
    return False unless $file.f;
    my $head = try { my $fh = $file.open(:bin); LEAVE $fh.close; $fh.read(1024).decode('latin-1') } // '';
    so $head ~~ / [ rakudo | perl6 ] / && $head ~~ / 'run-script(' \s* <["']> 'onefite' <["']> /
}

# What --relink does with one name: link / ok / keep, and what to say.
sub link-plan(IO::Path $dst, Str $src --> List) {
    return 'link', "linked $dst -> $src" if !$dst.l && !$dst.e;
    if $dst.l {
        my $now = (try nqp::readlink(~$dst)) // '';
        return 'ok', "$dst -> $src" if $now eq $src;
        my $target = $now.IO.is-absolute ?? $now.IO !! $dst.parent.add($now);
        return 'keep', "keeping $dst -> $now (a dead link: nothing shows it is this engine's - remove it to have it linked)"
            unless $target.e;
        return 'link', "relinked $dst -> $src (was -> $now, a OneFit-Engine Raku launcher)"
            if onefite-launcher($target.resolve);
        return 'keep', "keeping $dst -> $now (not this engine's)";
    }
    'keep', "WARNING: $dst exists and is not a link - leaving it alone (wanted -> $src)"
}

our sub doctor-relink(--> Int) is export {
    if ofe-layout() eq 'package' {
        note "===> a package's commands are the package's (/usr/bin/onefite-rakupp, ofepp, onefite-raku++): nothing to link";
        return 0;
    }
    my $launcher = raku-launcher();
    fail-install("--relink: no installed onefite launcher found (INSTALL installs it with zef)") unless $launcher && $launcher.IO.e;
    my $to-user = $launcher.starts-with("$*HOME/") && !%*ENV<ONEFITE_LINK_DIR>;
    my $dir = $to-user ?? tools-bin-dir().IO !! (%*ENV<ONEFITE_LINK_DIR> // '/usr/local/bin').IO;
    my @names = $to-user ?? ('onefite',) !! ('onefite-raku', 'ofe', 'onefite');
    for @names -> $name {
        my $dst = $dir.add($name);
        my ($what, $msg) = link-plan($dst, $launcher);
        if $what ne 'link' { note "===> $msg"; next }
        # the paths as arguments, never inside a shell command; sudo only
        # when this folder is not writable
        my @ln = 'ln', '-sfn', '--', $launcher, ~$dst;
        my $p = $dir.w ?? run(|@ln, :out, :err) !! run('sudo', |@ln, :out, :err);
        my $err = $p.err.slurp(:close); $p.out.slurp(:close);
        fail-install("--relink: could not link $dst" ~ ($dir.w ?? '' !! ' (with sudo)') ~ ($err ?? ":\n$err" !! ''))
            if $p.exitcode;
        note "===> $msg";
    }
    0
}
