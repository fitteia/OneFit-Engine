use v6;

# Preparing and building the fitting engine, shared by INSTALL and by
# `onefite doctor --install`: the minuit and onefite-c-code checkouts (from
# the network, or from a package's bundled sources), the settings the
# per-fit makefile needs, and the command line for onefite-c-code's
# tools/engine.pl, which builds and installs minuit, the core and the
# extensions safely (a failed build puts the previous engine back).
#
# Core Raku only - INSTALL loads it before any module is installed.

unit module OneFit::EngineBuild;

our constant MINUIT-URL is export = 'https://github.com/fitteia/OneFit-Engine-minuit.git';
our constant C-CODE-URL is export = 'https://github.com/fitteia/OneFit-Engine-C.git';

# The git options with which a checkout whose origin is the SSH address of
# the public repository URL (git@github.com:OWNER/REPO.git,
# ssh://git@github.com/OWNER/REPO.git) downloads from URL: no key or known
# host is needed, as under sudo, where root has neither. Only for that one
# command - the saved origin stays, so its owner still pushes over SSH. None
# for any other origin (a fork, another host). EFFECTIVE is what git would
# contact, SAVED what .git/config says (a url.*.insteadOf may differ them).
sub public-url-options (Str $effective, Str $saved, Str $url --> List) is export {
	my $path = $url.subst(/^ 'https://github.com/' /, '').subst(/ '.git' $/, '');
	return () if $path eq $url || !$saved;
	my $ssh = $effective ~~ m:i/^ [ 'ssh://' [ <-[@/]>+ '@' ]? 'github.com' [ ':' \d+ ]? '/' | [ <-[@/]>+ '@' ]? 'github.com:' '/'? ] $<path>=(.+?) '.git'? '/'? $/;
	return () unless $ssh && $<path>.lc eq $path.lc;
	('-c', "url.$url.insteadOf=$saved")
}

# Clones URL into DIR, or brings an existing checkout up to date: an origin
# still using a repository's old name (onefite-c-code, minuit - renamed to
# the OneFit-Engine- prefix in 2026-10; onefite-c-code now leads to the
# private archive of its old history) is pointed at URL, and a checkout
# whose history was replaced (OneFit-Engine-C was republished: no commit in
# common) switches to the new one when no tracked file is modified - git
# pull cannot merge unrelated histories. A pinned tag is checked out detached
# after refusing tracked local changes. :reset files are checked out first
# (a previous install patches minuit's d506cm.inc).
sub update-checkout (Str $dir, Str $url, :@reset, Str :$tag = '') is export {
	unless "$dir/.git".IO.e {
		# URL as it is, also where git's settings turn https://github.com/ into SSH
		my @as-is = '-c', "url.$url.insteadOf=$url";
		my $clone = $tag ?? run('git', |@as-is, 'clone', '--branch', $tag, $url, $dir) !! run('git', |@as-is, 'clone', $url, $dir);
		die "$dir: git clone failed for $url\n" if $clone.exitcode;
		return;
	}
	my &git = -> *@a { run 'git', '-C', $dir, |@a, :out, :err };
	my $origin = git(<remote get-url origin>).out.slurp(:close).trim;
	if $origin ~~ / 'fitteia/' [ 'onefite-c-code' | 'minuit' ] [ '.git' ]? $ / {
		git(<remote set-url origin>, $url);
		say "$dir: origin $origin -> $url (repository renamed)";
	}
	git('checkout', '--', |@reset) if @reset;
	my @public = public-url-options(git(<remote get-url origin>).out.slurp(:close).trim,
		git(<config --get remote.origin.url>).out.slurp(:close).trim, $url);
	say "$dir: downloading from $url (its SSH origin is kept)" if @public;
	if $tag {
		my $fetch = git(|@public, |<fetch --tags -q origin>);
		my $fetch-err = $fetch.err.slurp(:close);
		die "$dir: could not fetch tag $tag from origin:\n$fetch-err" if $fetch.exitcode;
		my $dirty = git(<status --porcelain --untracked-files=no>).out.slurp(:close).trim;
		die "$dir: tracked changes prevent checkout of $tag - commit or resolve them, then run INSTALL again\n" if $dirty;
		my $tag-ref = 'refs/tags/' ~ $tag ~ '^{commit}';
		my $target = git('rev-parse', $tag-ref);
		my $target-sha = $target.out.slurp(:close).trim;
		die "$dir: tag $tag is not available from origin\n" if $target.exitcode || !$target-sha;
		my $head = git('rev-parse', 'HEAD').out.slurp(:close).trim;
		if $head ne $target-sha {
			my $checkout = git('checkout', '-q', '--detach', $target-sha);
			my $err = $checkout.err.slurp(:close);
			die "$dir: could not check out $tag:\n$err" if $checkout.exitcode;
		}
		say "$dir: using pinned $tag ($target-sha)";
		return;
	}
	my $fetch = git(|@public, |<fetch -q origin>);
	my $fetch-err = $fetch.err.slurp(:close);
	die "$dir: could not download from origin:\n$fetch-err" if $fetch.exitcode;
	my $upstream = git(<rev-parse --abbrev-ref @{u}>).out.slurp(:close).trim;
	if $upstream and git('merge-base', 'HEAD', $upstream).exitcode == 1 {
		die "$dir: the repository's history was replaced, but the checkout has local changes - commit them elsewhere or discard them, then run INSTALL again\n"
			if git(<status --porcelain --untracked-files=no>).out.slurp(:close).trim;
		my $branch = git(<symbolic-ref -q --short HEAD>).out.slurp(:close).trim || 'main';
		git('checkout', '-q', '-B', $branch, $upstream);
		say "$dir: history replaced - now at $upstream";
		return;
	}
	my $pull = git(|@public, |<pull -q>);
	$pull.out.slurp(:close);
	my $err = $pull.err.slurp(:close);
	die "$dir: git pull failed:\n$err" ~ "fix the checkout (git -C $dir status), then run INSTALL again\n" if $pull.exitcode;
}

# The extension options for onefite-c-code's tools/engine.pl, from INSTALL's
# own: --extension names, the older --enable-extensions spelling (install
# florence, optionally over http/ssh; =false for none), --no-default-
# extensions, --extensions-ref/-transport. With none of them engine.pl
# updates the extensions already installed.
sub extension-args (:$git, :$enable-extensions = '', :$extension = '', :$default-extensions = True, :$extensions-ref = 'main', :$extensions-transport = '') is export {
	my @named = $extension.split(',').map(*.trim).grep(*.chars);
	my $transport = $extensions-transport;
	my $defaults = $default-extensions;
	if $enable-extensions eq 'false' { $defaults = False }
	elsif $enable-extensions.chars {
		@named.push('florence') unless @named.first(*.starts-with('florence'));
		$transport = $enable-extensions if $enable-extensions eq any('http', 'ssh');
	}
	if $transport eq 'ssh' {
		my $auth = run <gh auth status --hostname github.com>, :out, :err;
		die "ssh transport for extensions requires `gh auth login --git-protocol ssh`\n" unless $auth.exitcode == 0;
	}
	my @args = '--ref', $extensions-ref;
	@args.append: '--transport', $transport if $transport;
	@args.push: '--no-default-extensions' unless $defaults;
	@args.append: '--extension', $_ for @named;
	@args.push: '--no-fetch' unless $git;
	return @args;
}

# The onefite-c-code tag a source tree's INSTALL pins (its line
# "our constant C-CODE-VERSION = 'vX.Y.Z';", which CI reads too).
sub pinned-c-code(Str $root --> Str) is export {
    my $install = "$root/INSTALL".IO;
    return '' unless $install.f;
    with $install.lines.first(/^ 'our constant C-CODE-VERSION' \s* '=' /) {
        return ~$0 if $_ ~~ / "'" (<-[']>+) "'" /;
    }
    ''
}

# The settings `make set` writes into the per-fit makefile
# (ROOT/etc/OFE/default/makefile), with the same substitutions: the machine
# for x86_64, PERLVERSION for 5.36, and the PERLCORE line. Unchanged
# settings leave the file alone.
sub set-fit-makefile(Str $root, Str :$arch!, Str :$pv = '', Str :$perlcore = '') is export {
    my $mk = "$root/etc/OFE/default/makefile".IO;
    return unless $mk.f;
    my @lines = $mk.lines.map: -> $l is copy {
        $l = $l.subst('x86_64', $arch, :g) if $arch && $l.contains('x86_64');
        $l = $l.subst('5.36', $pv) if $pv && $l ~~ / 'PERLVERSION=5.36' /;
        $l = "PERLCORE=$perlcore" if $perlcore && $l.contains('PERLCORE=');
        $l
    };
    my $text = @lines.join("\n") ~ "\n";
    $mk.spurt($text) unless $text eq $mk.slurp;
}

# This machine as INSTALL describes it: `arch`, Perl's version and its CORE
# folder (for the per-fit makefile and engine.pl), and engine.pl's --os.
sub machine-arch(--> Str) is export {
    run('arch', :out, :err).out.lines(:close).head // ''
}
sub perl-version(--> Str) is export {
    my $archlib = run('perl', '-MConfig', '-e', 'print $Config{archlib}', :out, :err).out.slurp(:close);
    $archlib.split('/').tail // ''
}
sub perl-core(--> Str) is export {
    run('perl', '-MConfig', '-e', 'print "$Config{archlib}/CORE"', :out, :err).out.slurp(:close)
}
sub engine-os(--> Str) is export {
    $*KERNEL.name.lc eq 'darwin' ?? 'MacOSX' !! 'LINUX'
}

# The command that builds and installs the engine (onefite-c-code's
# tools/engine.pl install). :minuit is MINUIT's parameter limit, given only
# when it should be applied (INSTALL always gives it); :@extensions are
# extension-args' options.
sub engine-install-command(
    Str :$c!, Str :$root!, Str :$minuit-dir!, Str :$os!, Str :$arch!,
    Str :$bindir!, Str :$perlcore = '', :$minuit, :@extensions,
    Bool :$keep-minuit, Str :$sources = '', Bool :$if-changed,
) is export {
    'perl', "$c/tools/engine.pl", 'install', '--c-root', $c, '--root', $root,
        '--minuit-dir', $minuit-dir,
        |($minuit.defined ?? ('--minuit-max-params', ~$minuit) !! ()),
        '--os', $os, '--arch', $arch, '--bindir', $bindir,
        '--perlcore', ($perlcore.so ?? $perlcore !! '/nonexistent'),
        |@extensions,
        |('--keep-minuit' if $keep-minuit),
        |($sources ?? ('--sources', $sources) !! ()),
        |('--if-changed' if $if-changed)
}

# Brings a checkout to a package's bundled commit without the network (as
# onefite-go's doctor --install --sources does): a missing checkout is
# cloned from the bundle, origin set to the real repository; an existing
# one only moves forward - one already newer, or diverged, is kept; one on
# a replaced history (no commit in common) moves to the bundle's commit
# unless it has local changes to tracked files. It ends on the repository's
# own branch (minuit's is master), tracking origin, so a later online
# install can still pull.
sub update-from-bundle(Str $dir, Str $bundle, Str :$repo = '', Str :$commit!,
                       Str :$branch is copy = '', Str :$what = $dir.IO.basename) is export {
    $branch = 'main' if !$branch || $branch eq 'HEAD';
    my &git = -> *@a { run 'git', '-C', $dir, |@a, :out, :err };
    my &ok = -> *@a { my $p = git(|@a); $p.out.slurp(:close); $p.err.slurp(:close); $p.exitcode == 0 };
    my &out = -> *@a { my $p = git(|@a); my $o = $p.out.slurp(:close).trim; $p.err.slurp(:close); $p.exitcode == 0 ?? $o !! Str };
    my &short = { .substr(0, 7) };
    if !"$dir/.git".IO.d {
        $dir.IO.parent.mkdir;
        my $clone = run 'git', 'clone', '-q', $bundle, $dir, :out, :err;
        my $err = $clone.err.slurp(:close); $clone.out.slurp(:close);
        die "cloning $what from $bundle failed:\n$err" if $clone.exitcode;
        ok('remote', 'set-url', 'origin', $repo) if $repo;
        die "$what: no commit $commit in $bundle\n" unless ok('checkout', '-q', '-B', $branch, $commit);
        note "===> $what at { short($commit) } (bundled)";
    }
    else {
        die "updating $what from $bundle failed\n" unless ok('fetch', '-q', $bundle, 'HEAD');
        my $head = out('rev-parse', 'HEAD') // '';
        with out('remote', 'get-url', 'origin') -> $origin {
            if $repo && $origin ne $repo && $origin ~~ / 'fitteia/' [ 'onefite-c-code' | 'minuit' ] [ '.git' ]? $ / {
                ok('remote', 'set-url', 'origin', $repo);
                note "===> $what: origin $origin -> $repo (repository renamed)";
            }
        }
        if $head eq $commit {
            note "===> $what already at { short($commit) }";
        }
        elsif ok('merge-base', '--is-ancestor', $head, $commit) {
            die "$what: checking out $commit failed\n" unless ok('checkout', '-q', '-B', $branch, $commit);
            note "===> $what: { short($head) } -> { short($commit) } (bundled)";
        }
        elsif ok('rev-parse', '--verify', '-q', "$commit^\{commit}")
              && git('merge-base', 'HEAD', $commit).&{ .out.slurp(:close); .err.slurp(:close); .exitcode } == 1 {
            die "$what: the repository's history was replaced, but $dir has local changes - commit them elsewhere or discard them, then run again\n"
                if out('status', '--porcelain', '--untracked-files=no');
            die "$what: switching to the replaced history ($commit) failed\n" unless ok('checkout', '-q', '-B', $branch, $commit);
            ok('remote', 'set-url', 'origin', $repo) if $repo;
            note "===> $what: history replaced - { short($head) } -> { short($commit) }";
        }
        else {
            note "===> $what: keeping { short($head) } (newer than or diverged from the bundled { short($commit) })";
        }
    }
    # detached, or on a "main" the repository doesn't use: that same commit
    # goes on the repository's real branch; any other branch is left alone
    my $cur = out('symbolic-ref', '-q', '--short', 'HEAD') // '';
    ok('checkout', '-q', '-B', $branch) if $cur ne $branch && ($cur eq '' || $cur eq 'main');
    ok('config', "branch.$branch.remote", 'origin');
    ok('config', "branch.$branch.merge", "refs/heads/$branch");
}
