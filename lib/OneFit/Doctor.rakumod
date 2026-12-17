use v6;

# onefite doctor: is everything a fit needs there? Read-only.
#
# The same checks, in the same order and the same OK/MISSING lines as
# OFE-Go's `onefite doctor` (onefite-native cmd/onefite/doctor.go), on this
# OneFit-Engine's own root (OneFit::Path: the installed tree, or
# --ofe-path DIR; never OFE_PATH). Then the checks only OFE-Raku has: the
# engine record, the Raku modules (under Rakudo), the aliases, and the log
# and archive folders. Optional items carry "(optional: what needs it)" and
# never fail; a missing required item makes doctor exit 1.

unit module OneFit::Doctor;

use OneFit::Path;
use OneFit::WebState;
use nqp;

# A file that is there (a missing path: False, never a Failure).
sub is-file($p --> Bool) { my $io = $p.IO; so($io.e && $io.f) }

class Check is export {
    has Str $.name is required;
    has Str $.detail is required;
    has Bool $.ok is required;
    has Str $.optional = '';
}

# The first of @names that is an executable file on PATH, or Nil.
sub on-path(*@names) is export {
    my @dirs = (%*ENV<PATH> // '').split(':').grep(*.chars);
    for @names -> $name {
        for @dirs -> $d {
            my $f = "$d/$name".IO;
            return $f.Str if is-file($f) && so($f.x);
        }
    }
    Nil
}

sub command(Str $name, Str $optional, *@alternatives) {
    with on-path(|@alternatives) {
        return Check.new(:$name, detail => $_, :ok, :$optional);
    }
    Check.new(:$name, detail => "not found on PATH (tried: { join-names(@alternatives) })", :!ok, :$optional)
}

# "a", "a or b", "a, b or c" - as OFE-Go's joinNames.
sub join-names(@n) {
    @n < 2 ?? @n.join !! @n[0 .. *-2].join(', ') ~ ' or ' ~ @n[*-1]
}

sub file(Str $name, Str $path) {
    Check.new(:$name, detail => $path, ok => is-file($path))
}

sub glob-check(Str $name, Str $dir, Regex $re, Str $pattern) {
    my @m = $dir.IO.d ?? dir($dir, test => $re).sort.map(*.Str) !! ();
    Check.new(:$name, detail => (@m[0] // "$dir/$pattern"), ok => so @m)
}

# LIBNUMBER from <root>/etc/engine.mk ("LIBNUMBER := 6.1.0"), or Nil.
sub engine-libnumber(Str $root) is export {
    my $mk = "$root/etc/engine.mk".IO;
    return Nil unless is-file($mk);
    for $mk.lines -> $line {
        if $line ~~ / ^ \h* 'LIBNUMBER' \h* ':=' \h* (\S+) / { return ~$0 }
    }
    Nil
}

# Where a symbolic link points, as written (no IO::Path.readlink in Rakudo
# 2024.09): nqp's readlink, else /usr/bin/readlink - never one found on PATH.
sub link-target(Str $link) {
    with try nqp::readlink($link) { return ~$_ }
    for </usr/bin/readlink /bin/readlink> -> $rl {
        next unless is-file($rl);
        my $p = run $rl, $link, :out, :err;
        my $t = $p.out.slurp(:close).trim;
        $p.err.slurp(:close);
        return $t;
    }
    ''
}

sub engine-library-checks(Str $root, Str $libnumber) {
    my (@checks, @links);
    for <libonefit libonefit-modelos libonefit-util> -> $name {
        my $current = "$name-$libnumber.a";
        my $path = "$root/lib/$current";
        @checks.push: Check.new(:$name, detail => $path, ok => is-file($path));
        my @m = "$root/lib".IO.d
            ?? dir("$root/lib", test => / ^ $name '-' \d <-[-]>* '.a' $ /).sort !! ();
        for @m -> $m {
            next unless $m.l;
            my $target = link-target(~$m);
            my $ok = $target eq $current && $m.e;
            my $detail = "$m -> $target" ~ ($ok ?? '' !! " (not $current)");
            @links.push: Check.new(name => 'legacy link', :$detail, :$ok,
                optional => 'older onefite-go/OneFit-Engine releases');
        }
    }
    |@checks, |@links
}

# " (plot-go 1.2.0)" from `plot-go -version`, or " (version unknown)".
sub plot-go-version(Str $path) {
    my $p = run $path, '-version', :out, :err;
    my $out = $p.out.slurp(:close).trim;
    $p.err.slurp(:close);
    my $v = $out.split(':')[0];
    $p.exitcode == 0 && $v.starts-with('plot-go ') ?? " ($v)" !! ' (version unknown)'
}

# plot-go writes its PDFs itself from v1.2.0-pre4 on (and a "dev" build).
sub plot-go-writes-pdf(Str $v) is export {
    return True if $v.starts-with(' (plot-go dev');
    return False unless $v ~~ / ^ ' (plot-go ' (\d+) '.' (\d+) '.' (\d+) [ '-pre' (\d+) ]? /;
    my ($a, $b, $c) = (+$0, +$1, +$2);
    return $a > 1 if $a != 1;
    return $b > 2 if $b != 2;
    return True if $c > 0 || !$3.defined;
    +$3 >= 4
}

constant @URW-DIRS = <
    /usr/share/fonts/opentype/urw-base35
    /usr/local/share/fonts/opentype/urw-base35
    /usr/share/fonts/urw-base35
    /usr/share/fonts/gsfonts
    /usr/share/fonts/truetype
    /opt/homebrew/share/fonts/urw-base35
    /usr/local/share/fonts/urw-base35
>;

sub urw-fonts-check() {
    my @dirs = |(%*ENV<OFE_URW_FONTS> // ()), |@URW-DIRS, "$*HOME/Library/Fonts";
    for @dirs -> $d {
        return Check.new(name => 'URW base-35 fonts', detail => $d, :ok, optional => 'fonts embedded in plot PDFs')
            if is-file("$d/NimbusSans-Regular.otf");
    }
    Check.new(name => 'URW base-35 fonts', detail => 'NimbusSans-Regular.otf not found', :!ok,
        optional => 'fonts embedded in plot PDFs')
}

# A folder doctor does not create: there and writable, or creatable.
sub writable-dir(Str $name, Str $dir, Str $optional) {
    my $io = $dir.IO;
    if so $io.d {
        return Check.new(:$name, detail => $dir, ok => True, :$optional) if so $io.w;
        return Check.new(:$name, detail => "$dir (not writable)", :!ok, :$optional);
    }
    my $p = $io.parent;
    $p = $p.parent until $p.e || $p.Str eq '/';
    so($p.d && $p.w)
        ?? Check.new(:$name, detail => "$dir (made on first use)", :ok, :$optional)
        !! Check.new(:$name, detail => "$dir (cannot be made: {$p} is not writable)", :!ok, :$optional)
}

# The engine was built from the C sources this install has: the core commit
# in <root>/etc/engine.json against the C checkout's HEAD (source layout) or
# the package's pinned share/engine-sources/sources.json (package layout).
sub engine-sources-check(Str $root) {
    my $name = 'engine build';
    my $rec = "$root/etc/engine.json".IO;
    my $optional = 'rebuild: onefite doctor --install';
    return Check.new(:$name, detail => "$rec not found (an engine built before engine.pl)", :!ok, :$optional)
        unless is-file($rec);
    my $built = ($rec.slurp ~~ / '"core"' \s* ':' \s* '{' <-[}]>*? '"commit"' \s* ':' \s* '"' (<xdigit>+) '"' /) ?? ~$0 !! '';
    my $want = '';
    my $from;
    if ofe-layout() eq 'package' {
        my $s = "$root/share/engine-sources/sources.json".IO;
        $from = ~$s;
        $want = ~$0 if is-file($s) && $s.slurp ~~ / '"onefite-c-code"' \s* ':' \s* '{' <-[}]>*? '"commit"' \s* ':' \s* '"' (<xdigit>+) '"' /;
    }
    else {
        my $c = c-code-root();
        $from = $c;
        if "$c/.git".IO.e {
            my $p = run 'git', '-C', $c, 'rev-parse', 'HEAD', :out, :err;
            $want = $p.out.slurp(:close).trim;
            $p.err.slurp(:close);
        }
    }
    return Check.new(:$name, detail => "built from {$built.substr(0, 12) || 'an unrecorded commit'}; sources at $from not checked", :ok, :$optional)
        unless $want;
    $built eq $want
        ?? Check.new(:$name, detail => "built from {$built.substr(0, 12)}, as $from", :ok, :$optional)
        !! Check.new(:$name, detail => "built from {$built.substr(0, 12)}, but $from is at {$want.substr(0, 12)}", :!ok, :$optional)
}

# Under Rakudo: the Raku modules bin/onefite loads, installed? (A compiled
# onefite-rakupp carries them inside.)
sub raku-module(Str $module, Str $optional) {
    my $spec = CompUnit::DependencySpecification.new(short-name => $module);
    my $found = try $*REPO.resolve($spec);
    Check.new(name => $module, detail => $found ?? 'installed' !! 'not installed (zef install ' ~ $module ~ ')',
        ok => so($found), :$optional)
}

sub runtime() is export {
    my $c = $*RAKU.compiler;
    $c.name.lc eq 'rakudo' ?? "Rakudo v{$c.version}" !! "{$c.name} {$c.version}"
}

# Every check, in order.
sub doctor-checks() is export {
    my $root = ofe-path();
    my @c;
    # build toolchain: required for every fit
    @c.push: command('C compiler', '', 'gcc');
    @c.push: command('Fortran compiler', '', 'gfortran');
    @c.push: command('make', '', 'make');
    @c.push: command('archiver', '', 'ar');

    # the engine at the root: required
    @c.push: file('per-fit makefile', "$root/etc/OFE/default/makefile");
    with engine-libnumber($root) -> $n {
        @c.append: engine-library-checks($root, $n);
    }
    else {
        @c.push: glob-check('libonefit', "$root/lib", / ^ 'libonefit-' \d <-[-]>* '.a' $ /, 'libonefit-*.a');
        @c.push: glob-check('libonefit-modelos', "$root/lib", / ^ 'libonefit-modelos-' .* '.a' $ /, 'libonefit-modelos-*.a');
        @c.push: glob-check('libonefit-util', "$root/lib", / ^ 'libonefit-util-' .* '.a' $ /, 'libonefit-util-*.a');
    }
    @c.push: file('libuserlib.a', "$root/lib/libuserlib.a");
    @c.push: file('libminuit.a', "$root/lib/libminuit.a");
    @c.push: glob-check('engine headers', "$root/include", / '.h' $ /, '*.h');
    @c.push: file('pdf2mp4 helper', pdf2mp4());

    # plotting: on by default, so required
    my $plotter = command('Plotter (plot-go or Grace)', '', 'plot-go', 'grace', 'gracebat', 'xmgrace');
    my $pdf-tools = '';
    if $plotter.ok && $plotter.detail.IO.basename eq 'plot-go' {
        my $v = plot-go-version($plotter.detail);
        $plotter = Check.new(name => $plotter.name, detail => $plotter.detail ~ $v, :ok);
        $pdf-tools = 'Grace plots (OFE_PLOTTER=grace)' if plot-go-writes-pdf($v);
    }
    @c.push: $plotter;
    @c.push: command('Ghostscript', $pdf-tools, 'gs');
    @c.push: command('Perl', '', 'perl');
    @c.push: urw-fonts-check();
    with on-path('epstopdf') {
        @c.push: Check.new(name => 'epstopdf', detail => $_, :ok, optional => $pdf-tools);
    }
    else {
        my $installed = tools-bin-dir() ~ '/epstopdf';
        @c.push: is-file($installed)
            ?? Check.new(name => 'epstopdf', detail => "installed at $installed but not on PATH - add {tools-bin-dir()} to PATH", :!ok, optional => $pdf-tools)
            !! Check.new(name => 'epstopdf', detail => "not found on PATH or at $installed", :!ok, optional => $pdf-tools);
    }

    # only for the feature named
    @c.push: command('FFmpeg', '--mp4', 'ffmpeg');
    @c.push: command('PDF rasterizer', '--mp4', 'pdftoppm');
    @c.push: command('PDF inspector', '--mp4', 'pdfinfo');
    @c.push: command('HDF5 dump', 'HDF5 import (create/convert on a .hdf5 file)', 'h5dump');
    @c.push: command('zip', '--zip-to/archiving', 'zip');

    # OFE-Raku's own
    @c.push: engine-sources-check($root);
    if $*RAKU.compiler.name.lc eq 'rakudo' {
        @c.push: raku-module('JSON::Fast', '');
        @c.push: raku-module('Cro::HTTP::Router', '');
        @c.push: raku-module('Pod::To::Man', 'onefite man --man');
    }
    my $aliases = aliases-file();
    @c.push: Check.new(name => 'built-in aliases', detail => $aliases,
        ok => is-file($aliases) && so($aliases.IO.r), optional => "'#alias' models");
    @c.push: writable-dir('log folder', log-dir(), 'the web service log');
    @c.push: writable-dir('archive folder', archive-dir(), '--archive');
    @c.push: web-service-check();
    @c
}

# Where this install's web service runs (from its record), and
# whether it had to move off the port asked for.
# This install's own web service (its record), and for a package the
# system service onefite-rakupp.service, which runs as its own user and
# keeps its record where others cannot read it.
sub web-service-check() {
    my %s = web-state();
    my %sys = system-service();
    my @parts;
    @parts.push: "running, PID %s<pid>, on %s<ip>:%s<port>"
        ~ (%s<asked> && %s<asked> != %s<port> ?? " - WARNING: not on port %s<asked>, which was in use when it started" !! '')
        if %s;
    if %sys && !(%s && %s<pid> == %sys<pid>) {
        @parts.push: "system service {SERVICE-UNIT} running, PID %sys<pid>, "
            ~ (%sys<port>
                ?? "on %sys<ip>:%sys<port>"
                   ~ (%sys<port> != %sys<asked> ?? " - WARNING: not on port %sys<asked> (PORT= in {service-settings-file()}), which was in use when it started" !! '')
                !! "port %sys<asked> or the next free one (journalctl -u {SERVICE-UNIT} says which)");
    }
    my $detail = @parts ?? @parts.join('; ') !! "not running (default port {DEFAULT-PORT})";
    with unit-bind-problem() { $detail ~= " - WARNING: $_" if ofe-layout() eq 'source' }
    Check.new(name => 'web service', :$detail, ok => True, optional => 'onefite service start')
}

# The report: a header line, one line per check, the verdict. Returns the
# number of missing required items.
sub doctor-report(Str :$program = 'onefite', Str :$executable = ~$*PROGRAM-NAME.IO.absolute, Str :$version = '?') is export {
    say "$program $version - $executable - {runtime()} - engine root {ofe-path()} ({ofe-layout()} layout)";
    my $failed = 0;
    for doctor-checks() -> $c {
        my $status = $c.ok ?? 'OK' !! 'MISSING';
        $failed++ if !$c.ok && !$c.optional;
        my $tag = $c.optional ?? " (optional: {$c.optional})" !! '';
        say sprintf('%-8s %-20s %s%s', $status, $c.name, $c.detail, $tag);
    }
    if $failed {
        note "$program: doctor found $failed missing required dependenc{ $failed == 1 ?? 'y' !! 'ies' }";
    }
    else {
        say "$program: all required dependencies present";
    }
    $failed
}
