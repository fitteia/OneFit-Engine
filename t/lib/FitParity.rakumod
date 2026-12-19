use v6;
use JSON::Fast;

unit module FitParity;

sub installed(Str $var, *@names) is export {
    with %*ENV{$var} { return .IO.x ?? .IO.absolute !! die("$var=$_ is not a program") if .chars }
    for @names -> $n {
        return $n if $n.starts-with('/') && $n.IO.x;
        with $*SPEC.path.map({ .IO.add($n) }).first({ .f && .x }) { return .absolute }
    }
    Str
}
# An explicit Go root wins. A Homebrew launcher otherwise uses var, because
# the executable in the Cellar does not contain its built fitting engine.
sub go-engine-root(IO::Path:D $go) is export {
    my $installed-root = $go.resolve.parent.parent;
    my $cellar = $installed-root.parent.parent;
    my $brew-root = $cellar.basename eq 'Cellar' && $installed-root.parent.basename eq 'onefite-go'
        ?? $cellar.parent.add('var/onefite-go').Str !! '';
    (%*ENV<OFE_PATH> // '', $brew-root).first({
        .chars && .IO.add('etc/OFE/default/makefile').f
    })
}

# A saved result as the numbers to compare
sub result(IO::Path $f) is export {
    return Nil unless $f.f;
    my %j = (try from-json($f.slurp)) // return Nil;
    my @par = |%j<par-tables>.map({ |.map({ $_ }) });
    my ($head, @rows) = %j<fit-results>.lines.grep(*.trim.chars).map(*.split(',')>>.trim);
    my $c = $head.first(/ chi2 /, :k);
    my @status = (%j<fit-status><blocks> // []).map({ "{.<migrad> // '-'}/{.<errorMatrix> // '-'}/{.<minos> // '-'}" });
    my @parameters = @par.map({
        my $err = .<err> || 0;
        %( name => .<name>, value => +.<value>,
           err => ($err eq any(<constant fixed>) ?? $err !! +$err) )
    }).eager;
    my @columns = $head.kv.map(-> $i, $key {
        ($key.subst('#', '').trim eq any(<TAG Npts R²>)) ?? $i !! Empty
    });
    %( type => %j<FitType>, methods => %j<FitMethods>, par => @parameters.List,
       chi2 => $c.defined ?? @rows.map({ +.[$c] }).eager.List !! (), status => @status.List,
       columns => $head[@columns].join(','), rows => @rows.map({ .[@columns].join(',') }).List,
       selected-cols => %j<fit-results-selected-cols>, num => %j<Num> )
}
sub near($a, $b, $tol) is export { abs($a - $b) <= $tol max 1e-12 * abs($a) }
# what differs, beyond the last printed digits
sub differs(%a, %b) is export {
    my @d;
    @d.push: "FitType %a<type> / %b<type>" if %a<type> ne %b<type>;
    @d.push: "convergence %a<status>.join(' ') / %b<status>.join(' ')" if %a<status>.join(' ') ne %b<status>.join(' ');
    @d.push: "chi2 %a<chi2>.join(' ') / %b<chi2>.join(' ')"
        if %a<chi2> != %b<chi2> || (%a<chi2>.list Z %b<chi2>.list).first({ !near(.[0], .[1], 1e-4 * abs(.[0]) max 1e-6) });
    return @d.push("parameters %a<par>».<name>.join(' ') / %b<par>».<name>.join(' ')") if %a<par>».<name>.join(' ') ne %b<par>».<name>.join(' ');
    for %a<par>.list Z %b<par>.list -> ($p, $q) {
        # Values match to a hundredth of the error, or the fifth digit.
        # MIXED also reports constant parameters without numerical errors.
        my $error = $p<err> ~~ Numeric ?? $p<err> !! 0;
        @d.push: "$p<name> = $p<value> / $q<value>" unless near($p<value>, $q<value>, 0.01 * $error max 1e-5 * abs($p<value>));
        my $same-error = $p<err> ~~ Numeric && $q<err> ~~ Numeric
            ?? near($p<err>, $q<err>, 0.01 * $error) !! $p<err> eqv $q<err>;
        @d.push: "error of $p<name> = $p<err> / $q<err>" unless $same-error;
    }
    @d
}
