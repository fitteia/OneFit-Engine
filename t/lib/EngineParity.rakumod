use v6;
use Test;
use JSON::Fast;
use FitParity;

unit module EngineParity;

# Additional entry points and Florence, after the portable CLI fits.
sub check-engine-interfaces(IO::Path:D $tree, $rakupp, $go, :%cli-results) is export {

    my $gui    = installed('ONEFITE_GUI_BIN', '/opt/onefite-go/bin/onefite-gui', 'onefite-gui', '/opt/homebrew/bin/onefite-gui');

    my $tmp = $*TMPDIR.add("OneFit-Engine-test-engines-$*PID").resolve;
    $tmp.mkdir;
    my @services;   # what this test started, stopped at its end whatever happens
    LEAVE {
        for @services { try .kill(SIGKILL) }
        run 'rm', '-rf', '--', ~$tmp if $tmp && $tmp.d && !%*ENV<ONEFITE_PARITY_KEEP>;
    }

    # This tree through links, with a log folder of its own (see t/45)
    my $root = $tmp.add('root/OneFit-Engine');
    $root.mkdir;
    $root.parent.add('log').mkdir;
    .symlink($root.add(.basename)) for $tree.dir.grep({ .basename ne '.precomp' });
    for <C bin minuit> -> $d { my $s = $tree.parent.add($d); $s.symlink($root.parent.add($d)) if $s.d }
    # the aliases of this version, not a user's own or older file
    $root.parent.add('etc').mkdir;
    $tree.add('etc/OFE/default/aliases.json').copy($root.parent.add('etc/aliases.json'));

    # every program gets a home of its own: no real service, history or setting
    # is seen or changed
    my %base = %*ENV;
    %base{$_}:delete for <ONEFITE_TEST_BIN OFE_PATH XDG_STATE_HOME XDG_CACHE_HOME XDG_CONFIG_HOME XDG_RUNTIME_DIR XDG_DATA_HOME>;
    %base<RAKULIB> = ("$tree/lib", "inst#$*HOME/.raku", |(%*ENV<RAKULIB> // Empty)).join(',');
    sub env-of(Str $who) { my $h = $tmp.add("home-$who"); $h.mkdir; %( |%base, HOME => ~$h ) }

    # OFE-GUI takes one program, so this tree's command line is one
    sub shell-quote(Str $arg) { "'" ~ $arg.subst("'", "'\\''", :g) ~ "'" }
    my $raku = $tmp.add('onefite-this-tree');
    my $raku-command = ($*EXECUTABLE.Str, "-I$tree/lib", "$tree/bin/onefite", "--ofe-path=$root").map(&shell-quote).join(' ');
    $raku.spurt: "#!/bin/sh\nexec $raku-command \"\$@\"\n";
    $raku.chmod(0o755);

    my %bin = raku => ~$raku;
    %bin<rakupp> = $_ with $rakupp;
    %bin<go> = $_ with $go;
    my @engines = <raku rakupp go>.grep({ %bin{$_} });
    my %title = raku => 'OFE-Raku', rakupp => 'OFE-Rakupp', go => 'OFE-Go';

    my atomicint $id = 0;
    sub next-id() { ++⚛$id }
    sub output(Str $who, *@args, :$cwd = ~$tmp) {
        my $o = $tmp.add("out-$who-{next-id()}");
        my $started = now;
        my $p = run 'timeout', '300', %bin{$who}, |@args, :$cwd, env => env-of($who), :in(open('/dev/null')),
            :out(open("$o", :w)), :err(open("$o.err", :w));
        my $seconds = now - $started;
        my ($out, $err) = slurp("$o", :enc<utf8-c8>), slurp("$o.err", :enc<utf8-c8>);
        unlink "$o", "$o.err";
        $p.exitcode, $out, $err, $seconds
    }

    # Homebrew puts the executable in the Cellar and builds the engine under var.
    # Give the same Go launcher to the CLI tests and the GUI subprocess.
    if $go {
        my $go-root = go-engine-root($go.IO);
        with $go-root {
            my $launcher = $tmp.add('onefite-go');
            my ($exe, $path) = (~$go, .IO.absolute.Str).map(&shell-quote);
            $launcher.spurt: "#!/bin/sh\nOFE_PATH=$path exec $exe \"\$@\"\n";
            $launcher.chmod(0o755);
            %bin<go> = ~$launcher;
        }
    }

    # ---- who is who --------------------------------------------------------------
    my %says = raku => / 'OneFit-Engine version' /, rakupp => / 'onefite-rakupp package' /, go => / 'onefite-go' /;
    my %root;
    for @engines -> $e {
        my ($rc, $v) = output($e, '--version');
        ok $rc == 0 && $v ~~ %says{$e} && ($e ne 'raku' || $v !~~ %says<rakupp>),
            "%title{$e} is %bin{$e}: {$v.lines.first(*.chars) // '?'}" or diag $v;
        my ($path-status, $path-out, $path-err) = output($e, 'path', '--src');
        my $path = $path-out.trim.lines.tail // '';
        my $valid = $path-status == 0 && $path.chars && $path.IO.d
            && ($e ne 'go' || $path.IO.add('etc/OFE/default/makefile').f);
        %root{$e} = $path.IO.resolve.Str if $valid;
        ok $valid, "... its engine root: $path" or diag $path-err || 'engine files not found';
    }
    is %root.values.unique.elems, +@engines, 'every program has an engine root of its own';
    skip("$_ is not installed: not compared") for <rakupp go>.grep({ !%bin{$_} }).map({ %title{$_} });

    # ---- the fits ----------------------------------------------------------------
    my $fm = 'simp scan min minos';
    my $data = $tmp.add('data'); $data.mkdir;
    $data.add('linear.dat').spurt: "1 3.1 0.1\n2 4.9 0.1\n3 7.2 0.1\n4 8.8 0.1\n5 11 0.1\n";
    $data.add('blocks.dat').spurt: (1..3).map(-> $b { "# DATA T = {280 + 10 * $b}\n# TAG = b$b\n"
        ~ (1..8).map(-> $x { "$x {$b * $x + 0.5 + 0.02 * (($x * $b) % 3)} 0.05" }).join("\n") ~ "\n" }).join("\n");
    $data.add('decay.dat').spurt: (^40).map({ my $x = 0.0005 * (2 / 0.0005) ** ($_ / 39);
        sprintf('%.8g %.8g 0.005', $x, 0.6 * exp(-$x / 0.01) + 0.4 * exp(-$x / 0.2) + 0.003 * (($_ * 7) % 5 - 2)) }).join("\n") ~ "\n";

    my @fits =
        { name => 'linear', case => 'fit',     data => 'linear.dat', model => 'y(x,a:1,b:1)=a+b*x', true => %( a => 1, b => 2 ) },
        { name => 'individual', case => 'fit blocks', data => 'blocks.dat', model => 'y(x,a:1,b:1)=a+b*x' },
        { name => 'global', case => 'fit global',     data => 'blocks.dat', model => 'y(x,a:1,b:1)=a+b*x*(T_1-280)/10', global => True },
        { name => 'hybrid', case => 'fit hybrid',     data => 'blocks.dat', model => 'y(x,a:1,b_:1)=a+b_*x', hybrid => True },
        { name => 'two exponentials', data => 'decay.dat',
          model => 'M(t,A1:0.5[0<2],Ta:0.005[1e-4<0.05],A2:0.5[0<2],Tb:0.5[0.05<10])=A1*exp(-t/Ta)\+A2*exp(-t/Tb)',
          true => %( A1 => 0.6, Ta => 0.01, A2 => 0.4, Tb => 0.2 ) };

    # Florence: the extension's own reference fit (models/florence/tests/
    # fit-reference in OneFit-Engine-Florence), its data and its known answers
    my $florence = (%*ENV<ONEFITE_FLORENCE_REFERENCE> || ~$tree.parent.add('C/extensions/florence/models/florence/tests/fit-reference')).IO.add('FlorenceLS-R1.dat');
    if $florence.f {
        $florence.copy($data.add('florence.dat'));
        @fits.push: { name => 'Florence reference', data => 'florence.dat',
            model => 'R1(f[1e4<1e9],TR:2e-11[1e-12<1e-9],D2:0.03[1e-4<1],S:0.6[0<1])='
                ~ 'FlorenceLS(0,f,0.5,2.675222e8,3.5,D2,TR,2.86e-12,1e-7,2,0,0,2.003,2.003,2.003,0,0,0,0.001,3.1,0,0,0.748,12,0,0,S,5e-12,1)',
            true => %( TR => 2.88e-11, D2 => 0.0236, S => 0.7 ), chi2 => 38.331 };
    }
    else { skip "the Florence reference fit: no $florence (the extension's sources)" }

    my @mine;   # this tree's results, what every other is compared with
    sub differences($i, %r) {
        return ('no fit result',) unless %r<par> && %r<chi2>;
        @mine[$i] ?? differs(@mine[$i], %r) !! ('no result of this tree to compare with',)
    }
    sub check($i, %r, Str $how, Str $engine, Numeric $seconds) {
        my %f = @fits[$i];
        my @d = differences($i, %r);
        my $timing = sprintf '%s %.2f s', %title{$engine}, $seconds;
        ok !@d, "$how, %f<name>: as {%title<raku>}'s command line | $timing" or diag @d.join("\n");
    }

    sub check-together(Int $i, Str $route, &fit, Bool :$reference = False, :@selected = @engines) {
        my %f = @fits[$i];
        my $start = Promise.new;
        my @jobs = @selected.map(-> $e { start { await $start; fit($e) } }).eager;
        $start.keep;
        my @runs = @jobs.map({ await $_ }).eager;
        @mine[$i] = @runs[0]<r> if $reference;
        my @errors;
        for @runs -> %run {
            my $name = %title{%run<engine>};
            my %r = %run<r>;
            if %run<rc> {
                @errors.push: "$name exited %run<rc>\n" ~ %run<err>.lines.tail(5).join("\n");
            }
            unless %r<par> && %r<chi2> {
                @errors.push: "$name returned no fit result" ~ (%run<said> ?? "\n" ~ %run<said>.lines.tail(12).join("\n") !! '');
                next
            }
            with %f<expected-type> -> $expected {
                @errors.push: "$name: FitType %r<type>, expected $expected" unless %r<type> eq $expected;
            }
            unless $reference && %run<engine> eq 'raku' {
                @errors.append: differences($i, %r).map({ "$name: $_" });
            }
            if $reference {
                with %f<true> -> %true {
                    for %r<par>.grep({ %true{.<name>}:exists && abs(.<value> - %true{.<name>}) > 3 * .<err> }) {
                        @errors.push: "$name: {.<name>} = {.<value>} +- {.<err>}, expected {%true{.<name>}}";
                    }
                }
                with %f<chi2> {
                    @errors.push: "$name: chi2 {%r<chi2>.head}, expected $_" unless near($_, %r<chi2>.head // 0, 0.002);
                }
            }
        }
        my $timings = @runs.map({ sprintf '%s %.2f s', %title{.<engine>}, .<seconds> }).join(' | ');
        ok !@errors, "$route %f<name> | $timings" or diag @errors.join("\n");
    }

    # ---- 1. the command line -------------------------------------------------------
    my $cli = $tmp.add('cli'); $cli.mkdir;
    for @fits.kv -> $i, %f {
        # These fixtures use the same model and data as the CLI suite.
        # Reuse its numerical reference and run the APIs with the same methods.
        my %previous = %cli-results{%f<case> // ''} // %();
        if %previous<methods> {
            @mine[$i] = %previous;
            %f<methods> = %previous<methods>;
            with %previous<saved> {
                my $dir = $cli.add("{$i}-raku");
                $dir.mkdir;
                $dir.add('r.json').spurt($_, :bin);
            }
            with %f<true> -> %true {
                my @wrong = %previous<par>.grep({ %true{.<name>}:exists && abs(.<value> - %true{.<name>}) > 3 * .<err> });
                ok !@wrong, "CLI %f<name>: known parameters" or diag @wrong.raku;
            }
            next;
        }
        my @cli-engines = %f<chi2>.defined ?? @engines !! ('raku',);
        for @cli-engines -> $e {
            my $dir = $cli.add("$i-$e"); $dir.mkdir;
            $data.add(%f<data>).copy($dir.add(%f<data>));
        }
        my @input = %f<model>, %f<data>, "--fit-methods=$fm", '--num=100', '--SymbSize=1.0';
        check-together($i, 'CLI', -> $engine {
            my $dir = $cli.add("$i-$engine");
            my ($rc, $out, $err, $seconds) = output($engine, 'fit', |@input, '--no-plot',
                |('--global' if %f<global>), |('--hybrid' if %f<hybrid>), '--save-to=r.json', :cwd(~$dir));
            %( :$engine, :$rc, :$seconds, :$err, r => ((try result($dir.add('r.json'))) // %()) )
        }, :reference, selected => @cli-engines);
    }

    # ---- HTTP, with curl -----------------------------------------------------------
    sub curl(*@args) {
        my $p = run 'curl', '-sS', '--max-time', '600', '--noproxy', '*', |@args, :out, :err, :bin;
        my $o = $p.out.slurp(:close);
        my $e = $p.err.slurp(:close);
        $p.exitcode == 0 ?? $o.decode('utf8-c8') !! "curl: {$e.decode('utf8-c8')}"
    }
    sub status(Str $url) { curl('-o', '/dev/null', '-w', '%{http_code}', $url) }
    sub free-port(Int $from) {
        ($from .. $from + 4000).first(-> $p {
            my $s = try IO::Socket::INET.new(:listen, :localhost<127.0.0.1>, :localport($p));
            $s.close if $s; $s.defined })
    }
    my $next-port = 21000 + $*PID % 20000;

    # a service in the background; its output as it comes
    sub serve(Str $program, %env, *@args) {
        my $p = Proc::Async.new($program, |@args);
        my $text = '';
        my $lock = Lock.new;
        $p.stdout(:enc<utf8-c8>).tap(-> $t { $lock.protect: { $text ~= $t } });
        $p.stderr(:enc<utf8-c8>).tap(-> $t { $lock.protect: { $text ~= $t } });
        my $done = $p.start(:ENV(%env), :cwd(~$tmp));
        @services.push: $p;
        %( proc => $p, done => $done, text => -> { $lock.protect: { $text } } )
    }
    sub wait-for(&ready, $seconds = 90) {
        for ^($seconds * 4) { with ready() { return $_ if $_ }; sleep 0.25 }
        Nil
    }

    # ---- 2. OFE-GUI, /api/run -------------------------------------------------------
    if $gui {
        my $port = free-port($next-port);
        my $base = "http://127.0.0.1:$port";
        my %g = serve($gui, env-of('gui'), "-addr=127.0.0.1:$port", "-onefite=%bin<raku>", '-no-open', '-no-update-notice', "-job-dir={$tmp.add('gui-jobs')}");
        if wait-for({ status("$base/api/config") eq '200' }) {
            for ^@fits -> $i {
                my %f = @fits[$i];
                check-together($i, 'GUI', -> $engine {
                    my $dir = $tmp.add("gui-$i-$engine"); $dir.mkdir;
                    $data.add(%f<data>).copy($dir.add(%f<data>));
                    # noBwrap: the GUI's sandbox shows a fit the installed engines only
                    my %rq = mode => 'function', function => %f<model>, dataFiles => [~$dir.add(%f<data>)], workFolder => ~$dir,
                        binary => %bin{$engine}, noBwrap => $engine eq 'raku', noPlot => True, fitMethods => (%f<methods> // $fm), num => 100, symbSize => '1.0',
                        global => so(%f<global>), hybrid => so(%f<hybrid>), saveTo => ~$dir.add('r.json');
                    my $request = to-json(%rq);
                    my $started = now;
                    my $answer = curl('-H', 'Content-Type: application/json', '--data-binary', $request, "$base/api/run");
                    my $id = (try from-json($answer)<jobID id>.first(*.defined)) // '';
                    my $said = $id ?? curl('-N', "$base/api/jobs/$id/stream") !! $answer;   # ends when the fit does
                    my $seconds = now - $started;
                    # its last event names the saved file
                    my $event = $said.lines.grep(*.starts-with('data: {')).tail // '';
                    my $saved = ($event.chars ?? (try from-json($event.substr(6))<saveTo>) !! '') // '';
                    my %r = ($saved && (try result($saved.IO))) || %();
                    %( :$engine, :$seconds, :$said, :%r )
                });
            }
        }
        else { flunk 'OFE-GUI starts'; diag %g<text>() }
        %g<proc>.kill(SIGTERM);
    }
    else { skip 'OFE-GUI is not installed: /api/run not checked' }

    # ---- 3. the Raku engines' own web services --------------------------------------
    # Both are asked for the same port: the first gets it, the second must move,
    # say so, and answer where it said.
    sub start-web(Str $e, Int $port) {
        my %s = serve(%bin{$e}, env-of($e), 'start-web-engine', '--ip=127.0.0.1', "--port=$port");
        %s<port> = wait-for({
            %s<text>() ~~ / 'Starting onefite web service on' .*? 'port' \s+ (\d+) / ?? +$0 !!
                (%s<done> ?? -1 !! Nil)
        }, 300) // 0;
        %s<port> max= 0;
        %s<url> = "http://127.0.0.1:%s<port>";
        %s<up> = so %s<port> && wait-for({ status("%s<url>/") eq '200' });
        %s
    }
    sub check-web-fit($i, %s, Str $engine, Str $how) {
        my %f = @fits[$i];
        my $out = $tmp.add("web-{next-id()}.json");
        # --form-string: curl reads "@", "<" and ";" in a plain -F value
        my $started = now;
        my $code = curl('-o', ~$out, '-w', '%{http_code}', '-F', 'file=@' ~ $data.add(%f<data>), '--form-string', "function=%f<model>",
            '--form-string', "fit-methods={%f<methods> // $fm}", '--form-string', 'download=json', '--form-string', 'no-plot=yes',
            |(<--form-string global=yes> if %f<global>), |(<--form-string hybrid=yes> if %f<hybrid>), "%s<url>/fit");
        my $seconds = now - $started;
        my %r = (try result($out)) // %();
        check($i, %r, $how, $engine, $seconds);
        diag "HTTP $code: " ~ ($out.e ?? $out.slurp(:enc<utf8-c8>).lines.head(5).join("\n") !! '') unless %r<par>;
    }
    if $rakupp {
        my $asked = free-port($next-port + 5000);
        my %raku = start-web('raku', $asked);
        ok %raku<up>, "OFE-Raku's web service answers on port %raku<port>" or diag %raku<text>();
        is %raku<port>, $asked, '... the port asked for';
        my %pp = start-web('rakupp', $asked);
        ok %pp<up>, "OFE-Rakupp's web service answers on port %pp<port>" or diag %pp<text>();
        ok %pp<port> != %raku<port> && %pp<text>() ~~ / WARNING .* "port $asked" /, '... another port, as that one is taken, and it says so' or diag %pp<text>();
        for raku => %raku, rakupp => %pp -> (:key($e), :value(%s)) {
            like output($e, 'doctor')[1], / 'web service' \N+ 'on 127.0.0.1:' $(%s<port>) >> /, "{%title{$e}}'s doctor names its own service's port";
            is output($e, 'service', 'PID')[1].trim, ~(%s<proc>.pid.result // ''), "... and its process" if $e eq 'rakupp';
            check-web-fit($_, %s, $e, "{%title{$e}} web service") for ^@fits;
        }
        for '/list', '/help/BPP', '/help/BPP/parameters' -> $path {
            # JSON keys come in any order: line by line, sorted
            my @t = (%raku, %pp).map(-> %s { curl("%s<url>$path").lines.map(*.subst(/ ',' \s* $ /, '')).sort.List });
            ok @t[0].join.chars > 5 && @t[0] eqv @t[1], "GET $path: the same from both"
                or diag (@t[0] (^) @t[1]).keys.head(4).map(*.substr(0, 200)).join("\n");
        }
        for <convert plot> -> $what {
            my $f = $cli.add('0-raku/r.json');
            my @n = (%raku, %pp).map(-> %s {
                my $o = $tmp.add("web-$what-{next-id()}");
                my $code = curl('-o', ~$o, '-w', '%{http_code}', '-F', 'file=@' ~ $f, "%s<url>/$what");
                my $text = $o.e ?? $o.slurp(:bin) !! Blob.new;
                %( :$code, size => $text.elems, text => $text.decode('latin-1') )
            });
            if $what eq 'convert' {
                my @t = @n.map({ .<text>.lines.grep({ !/ ^ \w* '-log=' / }).sort.join("\n") });
                ok @n[0]<code> eq '200' && @t[0].chars > 200 && @t[0] eq @t[1], 'POST /convert: the same .sav from both' or diag @n.map({ "HTTP {.<code>}, {.<size>} bytes" }).join("\n");
            }
            else {
                ok (@n.all.<code> eq '200' && @n.all.<text>.starts-with('PK')), 'POST /plot: a zip from both' or diag @n.map({ "HTTP {.<code>}: {.<text>.substr(0, 300)}" }).join("\n");
            }
        }

        # one stops and starts again; the other must not notice
        for ('rakupp', %pp, 'raku', %raku), ('raku', %raku, 'rakupp', %pp) -> ($e, %s, $other, %o) {
            my $pid = %o<proc>.pid.result;
            output($e, 'stop-web-engine');
            ok wait-for({ status("%s<url>/") ne '200' }, 20), "{%title{$e}}'s stop-web-engine stops its service";
            is status("%o<url>/"), '200', "... {%title{$other}} still answers on port %o<port>";
            my %again = start-web($e, %s<port>);
            ok %again<up> && %again<port> == %s<port>, "... {%title{$e}} starts again on its port %s<port>" or diag %again<text>();
            check-web-fit(0, %again, $e, "{%title{$e}} web service, restarted");
            check-web-fit(0, %o, $other, "{%title{$other}} web service, never stopped");
            ok !%o<done>, "... the same process, $pid";
            %s = %again;
        }
    }
    else { skip 'OFE-Rakupp is not installed: the web services are not compared' }

    say "# " ~ (+@engines > 1
        ?? "compared: {@engines.map({ %title{$_} }).join(', ')}"
        !! "NOTHING TO COMPARE WITH: only {%title<raku>} is here. Its own ways of running a fit and the known answers were checked.");
}
