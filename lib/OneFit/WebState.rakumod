use v6;
unit module OneFit::WebState;

# The web service's port and its record (core Raku only: doctor reads it).
#
# start-web-engine serves on the port asked for (8142 unless --port says
# otherwise) when it is free. When it is taken it moves up one port at a time
# - never onto OFE-GUI's 8143 - and says so loudly, on the terminal and in the
# service log (Pedro, 17 Dec: a change of port must be explicit, with a
# warning). The port really used, the one asked for and the process are
# recorded in a file per engine root, so service stop / PID stop only
# this install's own service, and doctor shows where it serves.

use OneFit::Path;
use JSON::Fast;
use nqp;

our constant DEFAULT-PORT is export = 8142;
our constant GUI-PORT is export = 8143;   # OFE-GUI's default port: never taken by moving up
our constant PORT-TRIES = 20;

sub engine-root(--> Str) { ofe-path().IO.resolve.Str }

our sub web-state-file(--> Str) is export {
    log-dir() ~ '/web-service-' ~ nqp::sha1(engine-root()) ~ '.json'
}

# Whether IP:PORT can be listened on now.
our sub port-free(Str $ip, Int $port --> Bool) is export {
    my $s = try IO::Socket::INET.new(:listen, :localhost($ip), :localport($port));
    return False without $s;
    $s.close;
    # WSL 1 can bind a second listening socket on the same address.
    # Check for an existing TCP listener after closing our own probe socket.
    state $wsl1 = $*KERNEL.release.Str.lc.ends-with('-microsoft');
    return True unless $wsl1;
    my $host = $ip eq any('0.0.0.0', '*') ?? '127.0.0.1' !! $ip eq '::' ?? '::1' !! $ip;
    my $connection = try IO::Socket::INET.new(:$host, :$port);
    return True without $connection;
    $connection.close;
    False
}

# The port to serve on and, when it is not the one asked for, the warning.
# A port asked for is used when free, 8143 included; only moving up skips
# 8143.
# $how: how the person running it chooses the port - --port=N on the
# command line, PORT= in the packaged service's settings file
# (port-setting()).
our sub choose-port(Str $ip, Int $asked, Str :$how = '--port=N' --> List) is export {
    return $asked, Str if port-free($ip, $asked);
    my @skipped;
    my $p = $asked;
    for ^PORT-TRIES {
        $p++;
        if $p == GUI-PORT { @skipped.push: "$p (OFE-GUI's port)"; next }
        return $p, "WARNING: port $asked on $ip is in use - serving on port $p instead"
            ~ (@skipped ?? ", skipping @skipped.join(', ')" !! '')
            ~ ". Clients must use $p. To choose the port: $how."
            if port-free($ip, $p);
    }
    die "port $asked on $ip and the next {PORT-TRIES} are in use (8143, OFE-GUI's, never taken): choose one with $how\n";
}

# Who may reach the service (Pedro, 17 Dec: as OFE-GUI). It listens on
# loopback unless --allow-public says otherwise: anyone who reaches it can
# run fits, and a fit compiles and runs model code.
our sub is-loopback(Str $ip --> Bool) is export {
    my $h = $ip.lc.subst(/^ '[' | ']' $/, '', :g);
    so $h eq 'localhost' || $h eq '::1' || $h ~~ /^ '127.' \d+ '.' \d+ '.' \d+ $/
}

# Refuse a non-loopback address unless allowed; the WARNING when allowed.
# Returns the warning (Str) or a type object.
our sub check-bind(Str $ip, Bool $allow-public --> Str) is export {
    return Str if is-loopback($ip);
    die "refusing to listen on $ip: the web service stays on loopback (127.0.0.1) unless --allow-public is given"
      ~ " - anyone who reaches it can run fits, which compile and run model code\n"
        unless $allow-public;
    "WARNING: listening publicly on $ip (--allow-public): anyone who reaches it can run fits."
      ~ " Use only on a trusted network, behind a firewall."
}

# Host names a browser may use (against DNS rebinding, as OFE-GUI): IP
# addresses, localhost and *.localhost, host.docker.internal, this machine's
# own name (and NAME.local), and the --allowed-hosts names.
our sub allowed-hosts(Str $extra = '' --> Hash) is export {
    my %a = localhost => True, 'host.docker.internal' => True;
    with (try $*KERNEL.hostname) -> $n {
        if $n.chars {
            %a{$n.lc} = True;
            %a{$n.lc.subst(/ '.local' $/, '') ~ '.local'} = True;
        }
    }
    %a{$_} = True for $extra.split(',').map(*.trim.lc).grep(*.chars);
    %a
}

our sub host-allowed(Str $host-header, %allowed --> Bool) is export {
    my $h = $host-header.trim.lc;
    $h = $h ~~ /^ '[' (<-[\]]>+) ']' / ?? ~$0                        # [IPv6]:port
      !! ($h.comb(':').elems == 1 ?? $h.split(':').head !! $h);       # name:port, bare IPv6
    $h .= subst(/ '.' $/, '');
    return False unless $h.chars;
    return True if $h ~~ /^ \d+ '.' \d+ '.' \d+ '.' \d+ $/ || $h.contains(':') || $h.ends-with('.localhost');
    so %allowed{$h}
}

# A source install's systemd unit (INSTALL -d writes it) made before
# 1.3.0 can start the service on a non-loopback IP without --allow-public,
# which the service now refuses: the fix, or a type object.
our sub unit-bind-problem(Str $unit = %*ENV<ONEFITE_SERVICE_UNIT_FILE> // '/etc/systemd/system/onefite.service' --> Str) is export {
    my $f = $unit.IO;
    return Str unless $f.f;
    for ((try $f.lines) // ()).grep(*.starts-with('ExecStart=')) -> $l {
        next unless $l ~~ / '--ip=' (\S+) /;
        my $ip = ~$0;
        next if is-loopback($ip) || $l.contains('--allow-public');
        return "$unit starts the service with --ip=$ip but no --allow-public: since 1.3.0 the service refuses that"
          ~ " - add --allow-public to its ExecStart (sudo systemctl edit --full onefite) or use --ip=127.0.0.1";
    }
    Str
}

# The packaged service (onefite-rakupp.service) takes its port from PORT= in
# this file.
our constant SERVICE-UNIT is export = 'onefite-rakupp';
our sub service-settings-file(--> Str) is export { %*ENV<ONEFITE_SERVICE_SETTINGS> // '/etc/default/onefite-rakupp' }

# How to choose the port, for the warning: the settings file when this is
# the packaged service run by systemd (which sets INVOCATION_ID), else
# --port=N.
our sub port-setting(--> Str) is export {
    ofe-layout() eq 'package' && %*ENV<INVOCATION_ID>
        ?? "PORT= in {service-settings-file()}, then systemctl restart {SERVICE-UNIT}"
        !! '--port=N'
}

# PORT= in the service's settings file (shell syntax: optional quotes,
# comments), else the default.
our sub service-port(Str $settings = service-settings-file() --> Int) is export {
    my $f = $settings.IO;
    return DEFAULT-PORT unless $f.f;
    for (try $f.lines) // () -> $l {
        return +$0 if $l ~~ / ^ \s* [ 'export' \s+ ]? 'PORT=' <["']>? (\d+) <["']>? \s* [ '#' .* ]? $ /;
    }
    DEFAULT-PORT
}

# The TCP ports user UID listens on, from /proc/net/tcp and tcp6 (readable
# by anyone - the service runs as its own user, whose files are not), as
# "IP:PORT" (IPv4 only; IPv6 as [::]/[::1] when that is all).
our sub listening-ports(Int $uid, :@tables = </proc/net/tcp /proc/net/tcp6> --> List) is export {
    my @found;
    for @tables -> $t {
        next unless $t.IO.f;
        for ((try $t.IO.lines) // ()).skip -> $l {
            my @f = $l.words;
            next unless @f >= 8 && @f[3] eq '0A' && @f[7] eq ~$uid;   # 0A: LISTEN
            my ($hex-ip, $hex-port) = @f[1].split(':');
            my $port = :16($hex-port);
            my $ip = $hex-ip.chars == 8
                ?? $hex-ip.comb(2).reverse.map({ :16($_) }).join('.')
                !! ($hex-ip ~~ /^ '0'+ $/ ?? '[::]' !! $hex-ip eq '00000000000000000000000001000000' ?? '[::1]' !! "[$hex-ip]");
            @found.push: "$ip:$port";
        }
    }
    @found.unique.List
}

# The packaged system service, as anyone can see it: %() when it is not
# running (or there is no systemd), else pid, ip, port (where its user
# listens, the asked port or the first above it) and asked (PORT=).
our sub system-service(--> Hash) is export {
    return %() unless ofe-layout() eq 'package';
    my $p = try run 'systemctl', 'show', SERVICE-UNIT, '-p', 'ActiveState', '-p', 'MainPID', :out, :err;
    return %() without $p;
    my %v = $p.out.slurp(:close).lines.map({ .split('=', 2) }).flat;
    my $ = $p.err.slurp(:close);
    return %() unless (%v<ActiveState> // '') eq 'active' && (%v<MainPID> // 0) > 0;
    my $pid = +%v<MainPID>;
    my $line = try "/proc/$pid/status".IO.lines.first(*.starts-with('Uid:'));
    my $uid = $line ?? +$line.words[1] !! Int;
    my $asked = service-port();
    my %s = :$pid, :$asked;
    with $uid {
        my @ports = listening-ports($_).map({ .split(':').tail.Int => $_ });
        with @ports.grep({ .key >= $asked }).sort(*.key).head {
            %s<port> = .key;
            %s<ip> = .value.substr(0, .value.rindex(':'));
        }
    }
    %s
}

# Verify the engine root and the current process identity before reporting a PID.
our sub web-state(--> Hash) is export {
    my $f = web-state-file().IO;
    return %() unless $f.f;
    my %s = (try from-json($f.slurp)) // %();
    return %() unless %s<root> eqv engine-root() && %s<pid> ~~ Int && %s<pid> > 0;
    return %() unless %s<process> && %s<process> eqv process-identity(%s<pid>);
    %s
}

our sub write-web-state(Str :$ip!, Int :$port!, Int :$asked!) is export {
    my $f = web-state-file().IO;
    $f.parent.mkdir unless $f.parent.d;
    my $process = process-identity($*PID);
    die "Cannot identify the web service process $*PID\n" unless $process;
    my $pending = ($f.Str ~ ".$*PID.tmp").IO;
    LEAVE $pending.unlink if $pending.defined && $pending.e;
    $pending.spurt: to-json({ pid => $*PID, :$ip, :$port, :$asked,
        root => engine-root(), :$process, started => DateTime.now.utc.Str }, :sorted-keys) ~ "\n";
    $pending.rename($f);
}

# Both Linux and macOS report the process start time and complete command.
# Set the locale so two invocations agree on the start time's format.
sub process-identity(Int:D $pid --> Str) {
    my %env = %*ENV;
    %env<LC_ALL> = 'C';
    (try {
        my $p = run('ps', '-ww', '-p', ~$pid, '-o', 'lstart=', '-o', 'command=',
            :out, :err, :%env);
        my $stamp = $p.out.slurp(:close).trim;
        my $ = $p.err.slurp(:close);
        $p.exitcode == 0 ?? $stamp !! ''
    }) // ''
}
