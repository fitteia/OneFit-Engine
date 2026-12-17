use v6;
unit module OneFit::WebState;

# The web service's port and its record (core Raku only: doctor reads it).
#
# start-web-engine serves on the port asked for (8142 unless --port says
# otherwise) when it is free. When it is taken it moves up one port at a time
# - never onto OFE-GUI's 8143 - and says so loudly, on the terminal and in the
# service log (Pedro, 17 Dec: a change of port must be explicit, with a
# warning). The port really used, the one asked for and the process are
# recorded in <log folder>/web-service.json, so service stop / PID stop only
# this install's own service, and doctor shows where it serves.

use OneFit::Path;
use JSON::Fast;

our constant DEFAULT-PORT is export = 8142;
our constant GUI-PORT is export = 8143;   # OFE-GUI's default port: never taken by moving up
our constant PORT-TRIES = 20;

our sub web-state-file(--> Str) is export { log-dir() ~ '/web-service.json' }

# Whether IP:PORT can be listened on now.
our sub port-free(Str $ip, Int $port --> Bool) is export {
    my $s = try IO::Socket::INET.new(:listen, :localhost($ip), :localport($port));
    return False without $s;
    $s.close;
    True
}

# The port to serve on and, when it is not the one asked for, the warning.
# A port asked for is used when free, 8143 included; only moving up skips
# 8143.
our sub choose-port(Str $ip, Int $asked --> List) is export {
    return $asked, Str if port-free($ip, $asked);
    my @skipped;
    my $p = $asked;
    for ^PORT-TRIES {
        $p++;
        if $p == GUI-PORT { @skipped.push: "$p (OFE-GUI's port)"; next }
        return $p, "WARNING: port $asked on $ip is in use - serving on port $p instead"
            ~ (@skipped ?? ", skipping @skipped.join(', ')" !! '')
            ~ ". Clients must use $p. To choose the port: --port=N."
            if port-free($ip, $p);
    }
    die "port $asked on $ip and the next {PORT-TRIES} are in use (8143, OFE-GUI's, never taken): choose one with --port=N\n";
}

# This install's running service: its record when the process still runs,
# else an empty hash.
our sub web-state(--> Hash) is export {
    my $f = web-state-file().IO;
    return %() unless $f.f;
    my %s = (try from-json($f.slurp)) // %();
    return %() unless %s<pid> && pid-alive(+%s<pid>);
    %s
}

our sub write-web-state(Str :$ip!, Int :$port!, Int :$asked!) is export {
    my $f = web-state-file().IO;
    $f.parent.mkdir unless $f.parent.d;
    $f.spurt: to-json({ pid => $*PID, :$ip, :$port, :$asked,
        started => DateTime.now.utc.Str }, :sorted-keys) ~ "\n";
}

our sub clear-web-state() is export {
    my $f = web-state-file().IO;
    $f.unlink if $f.f;
}

# A live process with that id, and a web service (Linux: its command line).
sub pid-alive(Int $pid --> Bool) {
    my $cmdline = "/proc/$pid/cmdline".IO;
    return so ((try $cmdline.slurp) // '').contains('start-web-engine') if '/proc'.IO.d;
    run('kill', '-0', ~$pid, :out, :err).exitcode == 0
}
