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
# INSTALL's rules (and OFE-Go's doctor --relink's): a missing link is made, a
# link of ours that leads elsewhere is corrected, a link or file that is not
# ours is reported and never taken over.
#
#  - a source install to the site: in /usr/local/bin, onefite-raku and each
#    --alias name, and onefite only while it is missing or already leads to a
#    Raku launcher (the engine installed first keeps the plain name: OFE-Go's
#    is left alone);
#  - a source install to one user: onefite in the install's own bin folder;
#  - a package: its commands are dpkg's (/usr/bin/onefite-rakupp and
#    onefite-raku++), so nothing to link.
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

# A link that leads to a Raku launcher (or to nothing any more): INSTALL's
# raku-onefite-link - a script run by rakudo.
sub leads-to-raku(IO::Path $link --> Bool) {
    return False unless $link.l;
    my $target = $link.resolve;
    return True unless $target.e;
    my $head = try { my $fh = $target.open(:bin); LEAVE $fh.close; $fh.read(512).decode('latin-1') } // '';
    so $head ~~ / rakudo | perl6 | 'CompUnit::RepositoryRegistry' /
}

# What --relink would do for one name: ('link', why) or ('keep', why).
sub link-plan(IO::Path $dst, Str $src, Bool :$ours --> List) {
    my $dst-shown = ~$dst;
    if !$dst.l && !$dst.e {
        return 'link', "linked $dst-shown -> $src";
    }
    if $dst.l {
        my $now = (try nqp::readlink(~$dst)) // '';
        return 'ok', "$dst-shown -> $src" if $now eq $src;
        return 'link', "relinked $dst-shown -> $src (was -> $now)" if $ours || leads-to-raku($dst);
        return 'keep', "keeping $dst-shown -> $now (not this engine's)";
    }
    'keep', "WARNING: $dst-shown exists and is not a link - leaving it alone (wanted -> $src)"
}

our sub doctor-relink(Str :$alias = '' --> Int) is export {
    if ofe-layout() eq 'package' {
        fail-install("--relink: a package's commands are the package's (/usr/bin/onefite-rakupp, /usr/bin/onefite-raku++) - nothing to link")
            if $alias;
        note "===> a package's commands are the package's (/usr/bin/onefite-rakupp, onefite-raku++): nothing to link";
        return 0;
    }
    my $launcher = raku-launcher();
    fail-install("--relink: no installed onefite launcher found (INSTALL installs it with zef)") unless $launcher && $launcher.IO.e;
    my $to-user = $launcher.starts-with("$*HOME/") && !%*ENV<ONEFITE_LINK_DIR>;
    my $dir = $to-user ?? tools-bin-dir().IO !! (%*ENV<ONEFITE_LINK_DIR> // '/usr/local/bin').IO;

    my @names = $to-user ?? ('onefite',) !! ('onefite-raku', 'onefite');
    my %ours = 'onefite-raku' => True;
    for $alias.split(/\s+ | ',' | ';'/).grep(*.chars) -> $a {
        next if $a eq any(@names);
        fail-install("--relink: '$a' is not a command name") unless $a ~~ /^ <[\w.+]> <[\w.+-]>* $/;
        @names.push: $a;
    }
    my @todo;
    for @names -> $name {
        my ($what, $msg) = link-plan($dir.add($name), $launcher, ours => %ours{$name} // $to-user);
        note "===> $msg" unless $what eq 'link';
        @todo.push: ($name, $msg) if $what eq 'link';
    }
    return 0 unless @todo;
    my @script = @todo.map(-> ($name, $msg) {
        my $dst = $dir.add($name).Str;
        "rm -f '$dst' && ln -s '$launcher' '$dst' && echo '===> $msg' >&2"
    });
    my $sh = @script.join(' && ');
    my $direct = $dir.w || $*USER eq 'root' || (try { +$*USER } // -1) == 0;
    my $p = $direct ?? run('sh', '-c', $sh) !! run('sudo', 'sh', '-c', $sh);
    fail-install("--relink: could not link in $dir" ~ ($direct ?? '' !! ' (sudo)')) if $p.exitcode;
    0
}
