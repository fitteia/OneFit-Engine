unit module OneFit::InverseLaplace;

use JSON::Fast;
use OneFit::Engine::Blocks;
use OneFit::Engine::DataMetadata;
use OneFit::Engine::Axes;

sub finite(Num:D $value --> Bool:D) {
    $value == $value && abs($value) < Inf
}

# Use a Cholesky solve only on the current passive set. A singular
# passive system is a convergence error rather than returning a spectrum.
sub passive-solve(@gram, @rhs, @set, int $n) {
    my int $p = @set.elems;
    my num @l = 0e0 xx ($p * $p);
    my num @z = 0e0 xx $p;
    loop (my int $i = 0; $i < $p; $i++) {
        my int $a = @set[$i];
        loop (my int $j = 0; $j <= $i; $j++) {
            my num $v = @gram[$a * $n + @set[$j]];
            loop (my int $k = 0; $k < $j; $k++) {
                $v -= @l[$i * $p + $k] * @l[$j * $p + $k];
            }
            if $i == $j {
                return Nil if $v <= 1e-15 * @gram[$a * $n + $a];
                @l[$i * $p + $i] = sqrt($v);
            } else {
                @l[$i * $p + $j] = $v / @l[$j * $p + $j];
            }
        }
        my num $v = @rhs[$a];
        loop (my int $k = 0; $k < $i; $k++) {
            $v -= @l[$i * $p + $k] * @z[$k];
        }
        @z[$i] = $v / @l[$i * $p + $i];
    }
    loop (my int $j = $p - 1; $j >= 0; $j--) {
        loop (my int $k = $j + 1; $k < $p; $k++) {
            @z[$j] -= @l[$k * $p + $j] * @z[$k];
        }
        @z[$j] /= @l[$j * $p + $j];
    }
    @z.Array
}

sub nonnegative(@gram, @rhs, int $n) {
    my num @x = 0e0 xx $n;
    my int @inside = 0 xx $n;
    my num $tolerance = 2e-12 * @rhs.map(*.abs).max.Num;
    loop (my int $iteration = 0; $iteration < 4 * $n * $n; $iteration++) {
        my int $best = -1;
        my num $dual = $tolerance;
        loop (my int $j = 0; $j < $n; $j++) {
            next if @inside[$j];
            my num $v = @rhs[$j];
            loop (my int $k = 0; $k < $n; $k++) {
                $v -= @gram[$j * $n + $k] * @x[$k];
            }
            if $v > $dual {
                $best = $j;
                $dual = $v;
            }
        }
        return @x.Array if $best < 0;
        @inside[$best] = 1;
        loop {
            my @set = (^$n).grep({ @inside[$_] });
            my $solution = passive-solve(@gram, @rhs, @set, $n);
            return Nil unless $solution.defined;
            my num $alpha = 1e0;
            for @set.kv -> $i, $j {
                if $solution[$i] <= 0 {
                    $alpha = @x[$j] == 0 ?? 0e0 !! min($alpha, @x[$j] / (@x[$j] - $solution[$i]));
                }
            }
            my Bool $removed = False;
            for @set.kv -> $i, $j {
                my num $delta = $alpha * ($solution[$i] - @x[$j]);
                @x[$j] += $delta;
                if @x[$j] <= 1e-14 * abs($delta) {
                    @x[$j] = 0e0;
                    @inside[$j] = 0;
                    $removed = True;
                }
            }
            last unless $removed;
        }
    }
    Nil
}

class InversionDesign {
    has $.times;
    has $.sigma;
    has $.weights;
    has $.weight-sum;
    has $.kernel;
    has $.centered;
    has $.means;
    has $.gram;
    has $.data-gram;
    has $.differences;
}

sub make-design(@times, @sigma, @grid, Num:D $lambda, Bool:D $baseline, Str:D $penalty) {
    my int $m = @times.elems;
    my int $n = @grid.elems;
    my num @weights = 1e0 xx $m;
    if @sigma {
        my @sorted = @sigma.sort;
        my num $median = @sorted[$m div 2] / 2 + @sorted[($m - 1) div 2] / 2;
        for ^$m -> $i { @weights[$i] = $median / @sigma[$i] }
    }
    my num @kernel = 0e0 xx ($m * $n);
    my num @means = 0e0 xx $n;
    my num $weight-sum = 0e0;
    loop (my int $i = 0; $i < $m; $i++) {
        my num $time = @times[$i];
        my num $w2 = @weights[$i] * @weights[$i];
        $weight-sum += $w2 if $baseline;
        loop (my int $j = 0; $j < $n; $j++) {
            my num $tau = @grid[$j];
            my num $k = exp(-$time / $tau);
            @kernel[$i * $n + $j] = $k;
            @means[$j] += $w2 * $k if $baseline;
        }
    }
    if $baseline {
        for ^$n -> $j { @means[$j] /= $weight-sum }
    }

    # The design and its Gram matrix depend on the sampling and settings.
    # A sequence of measured signals with the same sampling can reuse them.
    my num @gram = 0e0 xx ($n * $n);
    my num @centered = 0e0 xx ($m * $n);
    loop (my int $r = 0; $r < $m; $r++) {
        my num $w = @weights[$r];
        my int $offset = $r * $n;
        loop (my int $j = 0; $j < $n; $j++) {
            my num $v = $w * (@kernel[$offset + $j] - @means[$j]);
            @centered[$offset + $j] = $v;
            loop (my int $k = 0; $k <= $j; $k++) {
                @gram[$j * $n + $k] += $v * @centered[$offset + $k];
            }
        }
    }
    my num @data-gram = @gram;
    my @d = $penalty eq "slope" ?? (-1e0, 1e0) !! (1e0, -2e0, 1e0);
    for ^($n - @d.elems + 1) -> $i {
        for ^@d.elems -> $j {
            for 0 .. $j -> $k {
                @gram[($i + $j) * $n + $i + $k] += $lambda * @d[$j] * @d[$k];
            }
        }
    }
    for ^$n -> $i {
        for 0 .. $i -> $j {
            my num $value = @gram[$i * $n + $j];
            return Nil unless finite($value);
            @gram[$j * $n + $i] = $value;
        }
    }
    InversionDesign.new(times => @times.Array, sigma => @sigma.Array,
        weights => @weights, kernel => @kernel, centered => @centered,
        means => @means, gram => @gram, data-gram => @data-gram, differences => @d, :$weight-sum)
}

sub solve-spectrum(@times, @signal, @sigma, @grid, Num:D $lambda, Bool:D $baseline, Str:D $penalty, %cache, :%upen) {
    # one design with a baseline, one without: --recovery=auto solves a
    # block both ways
    # keyed by the grid too: each block has its own support (block-support)
    my $key = ($baseline ?? 'design-baseline' !! 'design') ~ "|{@grid[0]}|{@grid.elems}";
    my $design = %cache{$key};
    unless $design.defined && $design.times eqv @times.Array && $design.sigma eqv @sigma.Array {
        $design = make-design(@times, @sigma, @grid, $lambda, $baseline, $penalty);
        return Nil unless $design.defined;
        %cache{$key} = $design;
    }
    my @weights := $design.weights;
    my @kernel := $design.kernel;
    my @centered := $design.centered;
    my @means := $design.means;
    my @gram := $design.gram;
    my @d := $design.differences;
    my int $m = @times.elems;
    my int $n = @grid.elems;
    my num $signal-mean = 0e0;
    if $baseline {
        for ^$m -> $i { $signal-mean += @weights[$i] * @weights[$i] * @signal[$i] }
        $signal-mean /= $design.weight-sum;
    }
    my num @rhs = 0e0 xx $n;
    loop (my int $r = 0; $r < $m; $r++) {
        my num $y = @weights[$r] * (@signal[$r] - $signal-mean);
        my int $offset = $r * $n;
        loop (my int $j = 0; $j < $n; $j++) {
            @rhs[$j] += @centered[$offset + $j] * $y;
        }
    }
    return Nil unless @rhs.map({ finite($_) }).all;
    my $amplitude = nonnegative(@gram, @rhs, $n);
    return Nil unless $amplitude.defined;
    return spectrum($design, @signal, @grid, $amplitude, $signal-mean, $lambda) unless %upen;
    upen($design, @signal, @grid, @rhs, $amplitude, $signal-mean, $lambda, %upen)
}

# Uniform-penalty smoothing (Borgia, Brown and Fantazzini, J. Magn. Reson.
# 132 (1998) 65 and 147 (2000) 273): the curvature penalty with one
# coefficient per grid point, lambda_i = R / (N (beta0 + betaP maxSlope² +
# betaC maxCurvature²)), the maxima over point i and its neighbours, R the
# weighted residual sum of squares and N the number of grid points. It
# starts from the fixed-lambda solution and recomputes the coefficients
# from each solution until successive solutions differ by less than 1e-3
# (relative) or 200 passes. beta0 is relative to the signal's largest
# magnitude. OFE-Go's SolveUpen is the twin.
sub upen($design, @signal, @grid, @rhs, $start, num $signal-mean, Num:D $lambda, %upen) {
    my int $n = @grid.elems;
    my int $rows = $n - 2;
    my @d := $design.differences;
    my @data-gram := $design.data-gram;
    my num $scale = @signal.map(*.abs).max.Num;
    $scale = 1e0 if $scale == 0;
    my num $beta0 = %upen<beta0>.Num * $scale * $scale;
    my num $beta-p = %upen<betaP>.Num;
    my num $beta-c = %upen<betaC>.Num;
    my $amplitude = $start;
    my num @row-lambda = $lambda xx $rows;
    my int $passes = 0;
    my Bool $converged = False;
    while $passes < 200 {
        my $current = spectrum($design, @signal, @grid, $amplitude, $signal-mean, $lambda);
        return Nil unless $current.defined;
        my num $residual = $current<weightedResidualSS>;
        for ^$rows -> $i {
            # row i is the curvature at point i+1; its neighbours are
            # points i..i+2: curvature rows i-1..i+1, slopes i..i+2
            my num $curv = 0e0;
            for max($i - 1, 0) .. min($i + 1, $rows - 1) -> $r {
                my num $c = $amplitude[$r] - 2e0 * $amplitude[$r + 1] + $amplitude[$r + 2];
                $curv = $c * $c if $c * $c > $curv;
            }
            my num $slope = 0e0;
            for $i .. min($i + 2, $n - 2) -> $b {
                my num $q = $amplitude[$b + 1] - $amplitude[$b];
                $slope = $q * $q if $q * $q > $slope;
            }
            @row-lambda[$i] = $residual / ($n * ($beta0 + $beta-p * $slope + $beta-c * $curv));
        }
        my num @gram = @data-gram;
        for ^$rows -> $row {
            for ^@d.elems -> $j {
                for 0 .. $j -> $k {
                    @gram[($row + $j) * $n + $row + $k] += @row-lambda[$row] * @d[$j] * @d[$k];
                }
            }
        }
        for ^$n -> $i {
            for 0 .. $i -> $j {
                my num $value = @gram[$i * $n + $j];
                return Nil unless finite($value);
                @gram[$j * $n + $i] = $value;
            }
        }
        my $next = nonnegative(@gram, @rhs, $n);
        return Nil unless $next.defined;
        $passes++;
        my num $change = 0e0;
        my num $size = 0e0;
        for ^$n -> $j {
            $change += ($next[$j] - $amplitude[$j]) ** 2;
            $size += $next[$j] ** 2;
        }
        $amplitude = $next;
        if $change <= 1e-6 * $size {
            $converged = True;
            last;
        }
    }
    my %result = spectrum($design, @signal, @grid, $amplitude, $signal-mean, $lambda);
    return Nil unless %result;
    %result<upen> = { :$passes, :$converged, lambda => @row-lambda.Array };
    %result<warnings>.push('upen-not-converged') unless $converged;
    %result
}

sub spectrum($design, @signal, @grid, $amplitude, num $signal-mean, Num:D $lambda) {
    my @weights := $design.weights;
    my @kernel := $design.kernel;
    my @means := $design.means;
    my @d := $design.differences;
    my int $m = @signal.elems;
    my int $n = @grid.elems;
    my num $constant = $signal-mean;
    my num $roughness = 0e0;
    for ^$n -> $j {
        $constant -= @means[$j] * $amplitude[$j];
    }
    for ^($n - @d.elems + 1) -> $i {
        my num $difference = 0e0;
        for @d.kv -> $j, $value { $difference += $value * $amplitude[$i + $j] }
        $roughness += $difference * $difference;
    }
    my @reconstructed;
    my @residuals;
    my num $residual-ss = 0e0;
    for ^$m -> $i {
        my num $fitted = $constant;
        for ^$n -> $j { $fitted += @kernel[$i * $n + $j] * $amplitude[$j] }
        my num $residual = @signal[$i] - $fitted;
        @reconstructed.push($fitted);
        @residuals.push($residual);
        my num $z = @weights[$i] * $residual;
        $residual-ss += $z * $z;
    }
    return Nil unless finite($roughness) && finite($residual-ss);
    my $width = (log10(@grid[*-1]) - log10(@grid[0])) / ($n - 1);
    my $total = $amplitude.sum;
    my @warnings;
    if $total > 0 && ($amplitude[0] + $amplitude[*-1]) / $total > 0.05 {
        @warnings.push('grid-edge-mass');
    }
    {
        amplitude => $amplitude.Array, reconstructed => @reconstructed, residuals => @residuals,
        densityPerDecade => $amplitude.map(* / $width).Array,
        baseline => $constant, :$lambda,
        weightedResidualSS => $residual-ss, roughnessSS => $roughness,
        warnings => @warnings
    }
}

sub read-number(Str:D $raw) {
    # Restrict measured fields to decimal numbers understood by both CLIs.
    return Nil unless $raw.trim ~~ /^ <[+\-]>? [ \d+ [ '.' \d* ]? | '.' \d+ ] [ <[eE]> <[+\-]>? \d+ ]? $/;
    my num $value = $raw.Num;
    finite($value) ?? $value !! Nil
}

sub block-error(%block, Str:D $code, Str:D $message) {
    %block<status> = 'error';
    %block<error> = { :$code, :$message };
    %block
}

# The part of the run's grid a block may have weight on: @grid[$from ..^ $to],
# the relaxation times at most half a decade beyond its own measured times
# (user, 2026-12-16). A component much faster than the block's first point,
# or much slower than its last, adds nothing the data can see - only the
# unmeasured signal at t = 0 - so on one grid shared by blocks measured over
# different times it would come from the smoothing, not the data. The whole
# grid when fewer than three points would be left. OFE-Go's blockSupport is
# the twin.
our sub block-support(@times, @grid --> List) {
    my @positive = @times.grep(* > 0);
    return (0, @grid.elems) unless @positive;
    my $lo = @positive.min / sqrt(10e0) * (1e0 - 1e-9);
    my $hi = @times.max * sqrt(10e0) * (1e0 + 1e-9);
    my @in = @grid.keys.grep({ $lo <= @grid[$_] <= $hi });
    return (0, @grid.elems) if @in.elems < 3;
    (@in[0], @in[*-1] + 1)
}

sub read-block(Int:D $id, Str:D $text, :%settings, Bool:D :$list, :@grid, :%cache) {
    my $tag = '';
    for $text.lines -> $line {
        if $line ~~ /^ \s* '#' \s* TAG \s* '=' (.*) $/ {
            $tag = ~$0.trim;
            last;
        }
    }
    my %block = :$id, :$tag, status => 'ok', pointCount => 0;
    with data-values($text) { %block<data> = $_ if .elems }
    with data-name($text) { %block<dataName> = $_ if .chars }
    my num @times;
    my num @observed;
    my num @sigma;
    my Bool $bad-sigma = False;
    for $text.lines -> $raw {
        my $line = $raw.trim;
        next if !$line.chars || $line.starts-with('#');
        my @fields = $line.words;
        return block-error(%block, 'invalid-data', 'expected time, signal and optional uncertainty')
            unless 2 <= @fields.elems <= 3;
        my $x = read-number(@fields[0]);
        my $y = read-number(@fields[1]);
        return block-error(%block, 'invalid-data', 'time must be finite and nonnegative and signal must be finite')
            unless $x.defined && $y.defined && $x >= 0;
        my $window = %settings<window>;
        next if $window.defined && ($x < $window[0] || $x > $window[1]);
        %block<pointCount>++;
        # The measured uncertainties are always reported (the plots draw
        # them, as a fit does); --weights=auto also weights the solve with
        # them and then requires them valid. Unweighted, an unusable one
        # only means the block has no measured error bars. (OFE-Go's
        # readInversionBlock is the twin.)
        if @fields.elems == 3 {
            my $error = read-number(@fields[2]);
            unless $error.defined && $error > 0 {
                return block-error(%block, 'invalid-uncertainty', 'uncertainty must be finite and positive')
                    if %settings<weights> eq 'auto';
                $bad-sigma = True;
            }
            @sigma.push($error // NaN);
        }
        @times.push($x);
        @observed.push($y);
    }
    if @times {
        %block<timeMin> = @times.min;
        %block<timeMax> = @times.max;
    }
    @sigma = () if %settings<weights> ne 'auto' && ($bad-sigma || @sigma.elems != @times.elems);
    return block-error(%block, 'invalid-uncertainty', 'uncertainties must be supplied for every selected point')
        if @sigma && @sigma.elems != @times.elems;
    return block-error(%block, 'insufficient-data', 'need at least three distinct measured times')
        if @times.unique.elems < 3;
    return %block if $list;
    my @weighting = %settings<weights> eq 'auto' ?? @sigma !! ();
    # A recovery: -M decays to -baseline. Solved as a decay with a
    # baseline, then given back in the measured sign. auto: each block both
    # ways, the rising fit kept only when strictly better (OFE-Go's
    # solveInversion).
    my ($from, $to) = block-support(@times, @grid);
    my @support = @grid[$from ..^ $to];
    my sub solve(Bool $rising) {
        my $solved = solve-spectrum(@times, $rising ?? @observed.map({ -$_ }).Array !! @observed, @weighting, @support,
            %settings<lambda>.Num, $rising || %settings<baseline>,
            %settings<penalty> eq 'upen' ?? 'curvature' !! %settings<penalty>, %cache, upen => %settings<upen> // {});
        if $solved.defined && $rising {
            $solved<baseline> = -$solved<baseline>;
            $solved<reconstructed> = $solved<reconstructed>.map({ -$_ }).Array;
            $solved<residuals> = $solved<residuals>.map({ -$_ }).Array;
        }
        if $solved.defined && ($from > 0 || $to < @grid.elems) {
            # on the whole grid: no weight outside the support
            for <amplitude densityPerDecade> -> $k {
                $solved{$k} = [|(0e0 xx $from), |$solved{$k}, |(0e0 xx (@grid.elems - $to))];
            }
            $solved<support> = [@grid[$from], @grid[$to - 1]];
        }
        $solved
    }
    my $mode = %settings<recovery>;
    my $solved = $mode eq 'on' ?? Nil !! solve(False);
    my $rising = False;
    if $mode eq 'on' || $mode eq 'auto' {
        my $up = solve(True);
        if $mode eq 'on' || ($up.defined && (!$solved.defined || $up<weightedResidualSS> < $solved<weightedResidualSS>)) {
            ($solved, $rising) = ($up, True);
        }
    }
    return block-error(%block, 'solver-did-not-converge', 'nonnegative least squares did not converge')
        unless $solved.defined;
    %block<recovery> = True if $rising;
    %block{.key} = .value for $solved.pairs;
    %block<times> = @times.Array;
    %block<observed> = @observed.Array;
    %block<sigma> = @sigma.Array if @sigma;
    %block
}

sub inverse-laplace(Str:D $path, Str:D :$time-unit!, Bool:D :$list-blocks!,
                   Str:D :$blocks!, Str:D :$weights!, Str:D :$penalty!, Bool:D :$baseline!, Str:D :$recovery = 'off',
                   :$min-time, :$max-time, :$lambda, Int:D :$bins!,
                   Str:D :$window!, Str:D :$version!, :%plot, :%upen-betas) is export {
    die "give one input file; --time-unit, when given, is s, ms or us"
        unless $path.chars && $time-unit eq any('', 's', 'ms', 'us');
    # a rising signal levels off at its baseline: there is always one
    die "--recovery must be off, on or auto" unless $recovery eq any('off', 'on', 'auto');
    # on: a rising signal levels off at its baseline, there is always one;
    # auto: a rising block gets one of its own
    my %settings = :$bins, baseline => $baseline || $recovery eq 'on', :$recovery, :$weights, :$penalty, window => Nil;
    my %reply = schemaVersion => 1, operation => 'list';
    %reply<timeUnit> = $time-unit if $time-unit.chars;
    my @grid;
    unless $list-blocks {
        die "give positive, increasing --min-time and --max-time"
            unless $min-time.defined && $max-time.defined && finite($min-time.Num) &&
                   finite($max-time.Num) && 0 < $min-time < $max-time &&
                   log10($max-time) > log10($min-time);
        die "give finite nonnegative --lambda and choose 8–256 bins"
            unless $lambda.defined && finite($lambda.Num) && $lambda >= 0 && 8 <= $bins <= 256;
        die "--penalty must be curvature, slope or upen" unless $penalty eq any("curvature", "slope", "upen");
        if $penalty eq 'upen' {
            my %upen = beta0 => 1e-4, betaP => 0.05e0, betaC => 0.02e0;
            %upen{.key} = .value.Num for %upen-betas.pairs;
            die "the uniform penalty needs a finite positive --upen-beta0 and finite nonnegative --upen-betap and --upen-betac"
                unless %upen<beta0> > 0 && %upen<betaP> >= 0 && %upen<betaC> >= 0 && %upen.values.map({ finite($_) }).all;
            %settings<upen> = %upen;
        }
        elsif %upen-betas {
            die "--upen-beta0, --upen-betap and --upen-betac need --penalty=upen";
        }
        die "--weights must be auto or none" unless $weights eq any('auto', 'none');
        if $window.chars {
            my @bounds = $window.split(',').map({ read-number($_) });
            die "--window needs finite, ordered, nonnegative bounds"
                unless @bounds.elems == 2 && @bounds[0].defined && @bounds[1].defined &&
                       0 <= @bounds[0] <= @bounds[1];
            %settings<window> = @bounds.Array;
        }
        %settings<minTime> = $min-time.Num;
        %settings<maxTime> = $max-time.Num;
        %settings<lambda> = $lambda.Num;
        my num $first = log($min-time);
        my num $last = log($max-time);
        @grid = (^$bins).map({ exp($first + $_ * ($last - $first) / ($bins - 1)) });
        @grid[0] = $min-time.Num;
        @grid[*-1] = $max-time.Num;
        %reply<operation> = 'solve';
        %reply<grid> = @grid.Array;
        %reply<settings> = %settings;
        %reply<engine> = { name => 'OFE-Raku', :$version };
    }
    my $contents = $path.IO.slurp;
    my %engine;
    if $path.IO.extension.lc eq 'json' {
        %engine = from-json($contents);
        my $dados = %engine<Dados>;
        die "JSON contains no measured Dados" unless $dados ~~ Str:D && $dados.trim.chars;
        $contents = $dados;
    }
    elsif (%plot<symbol-size> // '').chars {
        %engine<SymbSize> = %plot<symbol-size>;
    }
    if (%plot<symbol-size> // '').chars {
        my $v = (try +%plot<symbol-size>);
        die "--symbol-size must be a positive number" unless $v ~~ Real && $v > 0 && $v < Inf;
    }
    my $source = $path.IO.extension.lc eq "json" ?? "$path (Dados)" !! $path.Str;
    my Str $dataset-name = %engine<T>.defined ?? %engine<T>.Str !! Str;
    $contents = repair-data-metadata($source, $contents, t => $dataset-name);
    # Match the OFE block marker used by OneFit::Engine::Import.
    my @sources = $contents.split(/ '#' \s* DATA \s* /);
    if @sources.elems > 1 {
        @sources.shift;
        @sources = @sources.map({ '# DATA ' ~ $_ });
    }
    my %ids;
    if $blocks.chars {
        for $blocks.split(',') -> $part {
            my $s = $part.trim;
            die "invalid block ID '$part'" unless $s ~~ /^ \d+ $/ && 1 <= $s.Int <= @sources.elems;
            %ids{$s.Int} = True;
        }
    }
    my @results;
    my @chunks;
    my %cache;
    for @sources.kv -> $i, $rows {
        next if %ids && !%ids{$i + 1};
        @results.push(read-block($i + 1, $rows, :%settings, :list($list-blocks), :@grid, :%cache));
        @results.tail<unit> = time-unit($time-unit, $rows, %engine, @results.elems - 1);
        @chunks.push($rows);
    }
    %reply<blocks> = @results.Array;
    if %plot<dir> && !$list-blocks {
        %plot<num> = (%engine<Num> // '').Str ~~ /^ \d+ $/ && %engine<Num>.Int > 1 ?? %engine<Num>.Int !! 100
            unless %plot<num>;
        my @drawn = (^@results).grep({ @results[$_]<status> eq 'ok' })
                               .map({ %( block => @results[$_], chunk => @chunks[$_], position => $_ ) });
        input-among-plot-files($path, %plot<dir>, @drawn);
        %reply<plotWarnings> = write-plots(%engine, @grid, @results.elems, @drawn, %plot).Array;
    }
    say to-json(%reply);
}

# The inverse Laplace plots, drawn as a fit draws its blocks: the block's
# graph settings and the plot options make fit{ID}.agr-par, plot-go draws
# fit-curves-{ID}.agr/.eps/.pdf (the measured points and the reconstructed
# decay), fit-residues-{ID}.res keeps the residues in the fits' format,
# and profile-{ID}.agr/.pdf draws the relaxation-time profile in the same
# style. Files are named by block ID. A failure is a warning: the solution
# is already in the JSON. OFE-Go's inverse_laplace_plot.go is the twin.
# The files drawing block $id writes into the plot folder (the contract's
# names).
sub plot-files(Int $id) {
    |(("fit-curves-$id", "profile-$id").map({ $_, "$_.agr", "$_.eps", "$_.pdf" }).flat),
    "fit$id.agr-par", "profile$id.agr-par", "fit-residues-$id.res"
}

# Refuse to draw when a plot file would replace the input itself (an input
# named fit-curves-1 in --plot-dir, say): nothing has been written yet, and
# the input is never overwritten. OFE-Go's inputAmongPlotFiles is the twin.
sub input-among-plot-files($input, $dir, @blocks) {
    input-among-files(($input,), $dir, (|stack-files(), |@blocks.map({ |plot-files(.<block><id>.Int) })));
}

# Refuse when one of the named files in $dir is one of the inputs (the same
# file, whatever its name or link). OFE-Go's inputAmongFiles.
sub input-among-files(@inputs, $dir, @names) {
    for @inputs -> $input {
        my $in = $input.IO;
        next unless $in.e;
        for @names -> $name {
            my $out = $dir.IO.add($name);
            die "the input $input would be overwritten by the plot file $name: choose another --plot-dir or rename the input"
                if $out.e && $out.inode == $in.inode && $out.dev == $in.dev;
        }
    }
}

# draw-files draws a plot's files (@names, in $dir) again: &draw writes
# them into a new hidden folder in $dir, and only when it succeeds are they
# renamed into place, each replacing the earlier file of its name; a name it
# did not write this time is removed (an earlier drawing's). A failed,
# stopped or killed drawing (Codex audits 2026-12-15: plot-go failing after
# the version check, or SIGTERM while drawing) leaves the earlier files
# untouched - at most the hidden folder stays, when the process was killed.
# A name that is a symbolic or hard link to another file is replaced itself
# (the rename replaces the link), so drawing never changes the file it
# pointed to. Every name is checked first: if one is a directory or
# anything else that is not a file or a link, nothing is drawn. OFE-Go's
# drawFiles is the twin.
our sub draw-files(IO::Path $dir, @names, &draw) {
    for @names -> $name {
        my $f = $dir.add($name);
        next if $f.l || !$f.e;
        die "cannot replace $name: it is a directory" if $f.d;
        die "cannot replace $name: it is not a file" unless $f.f;
    }
    my $tmp;
    repeat { $tmp = $dir.add(".drawing-$*PID-{ (^1_000_000_000).pick }") } while $tmp.e;
    $tmp.mkdir;
    LEAVE { if $tmp.defined && $tmp.d { .unlink for $tmp.dir; $tmp.rmdir } }
    draw($tmp);
    for @names -> $name {
        my ($from, $to) = $tmp.add($name), $dir.add($name);
        if $from.l || $from.e {
            $from.rename($to) or die "cannot replace $name";
        }
        elsif $to.l || $to.e {
            $to.unlink or die "cannot replace $name";
        }
    }
}

sub write-plots(%engine, @grid, Int:D $selected, @blocks, %opt --> List) {
    my @warnings;
    my $dir = %opt<dir>.IO;
    $dir.mkdir;
    my $probe = run 'plot-go', '-version', :out, :err;
    $probe.out.slurp(:close); $probe.err.slurp(:close);
    return ('plots not written: plot-go not found',) unless $probe.exitcode == 0;
    my %own;
    for <Xmin Xmax Ymin Ymax> -> $key {
        my @a = (%engine{$key} // '').Str.split(',');
        @a.push(|(@a.tail xx ($selected - @a.elems))) if @a.elems < $selected;
        %own{$key} = @a.join('\\,').split(/<[\\]>+ <[,]>/).Array;
    }
    for @blocks -> %pb {
        my %b := %pb<block>;
        my $id = %b<id>;
        my $chunk = %pb<chunk>;
        $chunk = "# DATA \n# TAG = { %b<tag>.chars ?? %b<tag> !! "block$id" }\n" ~ $chunk
            unless $chunk ~~ / '#' \s* DATA /;
        my $k = %pb<position>;
        try {
            my $gb = DataBlock.new.No($k).read($chunk, :quiet, :ssz(%engine<SymbSize>)).path(~$dir);
            $gb.Graph.path(~$dir);
            my %limits = <Xmin Xmax Ymin Ymax>.map: -> $key {
                my $v = %own{$key}[$k];
                $key => ($v.defined && $v.Str.chars && $v.Numeric ~~ Real ?? $v !! Nil)
            };
            $gb.scale-axes(|%limits, :logx(%opt<logx>), :logy(%opt<logy>),
                           :autox(%opt<autox>), :autoy(%opt<autoy>),
                           :x(%b<times>.List), :y(%b<observed>.List));
            if !(%engine<Xmin> // '').Str.chars && !(%engine<Xmax> // '').Str.chars && !%opt<autox> && $gb.Graph.Xaxis.auto {
                my ($lo, $hi) = axis-data-range(%b<times>.List, $gb.Graph.Xaxis);
                $gb.Graph.Xaxis.scale(min => $lo, max => $hi, nt => 5, :auto);
            }
            if !(%engine<Ymin> // '').Str.chars && !(%engine<Ymax> // '').Str.chars && !%opt<autoy> && $gb.Graph.Yaxis.auto {
                my ($lo, $hi) = axis-data-range(%b<observed>.List, $gb.Graph.Yaxis);
                $gb.Graph.Yaxis.scale(min => $lo, max => $hi, nt => 5, :auto);
            }
            $gb.Graph.Curves[0]<errorbars> = 'on' if %opt<errorbars> || %opt<reduced-chi2>;
            $gb.No($id - 1);
            # a failed or stopped drawing keeps the earlier plots
            draw-files($dir, plot-files($id), -> $tmp {
                # the block's files are written where it is drawn
                $gb.path(~$tmp);
                $gb.Graph.path(~$tmp);
                write-decay($gb, %b, @grid, %opt, $tmp);
                write-profile($gb, %b, @grid, $tmp);
            });
            CATCH { default { @warnings.push: "block $id: plot not written: { .message }" } }
        }
    }
    # The stack of all the solved profiles, when there are two or more.
    my @sources = @blocks.map({ .<block> });
    my ($entries, $notes) = stack-entries(@sources, %opt<stack-by> // 1);
    @warnings.push("stack: $_") for @$notes;
    try {
        write-stack($dir, @grid, @$entries, ?%opt<perspective>);
        CATCH { default { @warnings.push: "stack: plot not written: { .message }" } }
    }
    @warnings.List
}

# The error bars a fit would draw: each point's own uncertainty (1 without
# one, the weight the inversion gave it), times sqrt(chi2/ndf) with
# --reduced-chi2. The inversion has no parameter count: ndf = points - 1.
sub plot-errors(%b, Bool $reduced) {
    my @sigma = %b<sigma> ?? %b<sigma>.List !! (1e0 xx %b<times>.elems);
    my $chi2 = [+] (^@sigma).map({ (%b<residuals>[$_] / @sigma[$_]) ** 2 });
    return @sigma unless $reduced && @sigma.elems > 1;
    my $scale = sqrt($chi2 / (@sigma.elems - 1));
    @sigma.map(* * $scale).List
}

# The reconstructed decay at time t; a recovery is its baseline less the decays.
sub model(%b, @grid, $t) {
    my $decays = [+] (^@grid).map({ %b<amplitude>[$_] * exp(-$t / @grid[$_]) });
    %b<recovery> ?? %b<baseline> - $decays !! %b<baseline> + $decays
}

# The decay curve spans the X axis as a fit's own curve does: num points,
# logarithmically spaced on a logarithmic axis.
sub curve-times($axis, @data, Int $num is copy) {
    my ($lo, $hi) = @data.min, @data.max;
    $lo = $axis.h<min>.Num if $axis.h<min>.defined && (try $axis.h<min>.Num).defined;
    $hi = $axis.h<max>.Num if $axis.h<max>.defined && (try $axis.h<max>.Num).defined;
    my $log = $axis.h<type>.lc.starts-with('log');
    if $log && $lo <= 0 {
        my @pos = @data.grep(* > 0);
        $lo = @pos ?? @pos.min !! 1;
    }
    $num = 100 if $num < 2;
    (^$num).map(-> $i {
        my $f = $i / ($num - 1);
        $log && $lo > 0 && $hi > $lo ?? exp(log($lo) + $f * (log($hi) - log($lo))) !! $lo + $f * ($hi - $lo)
    }).List
}

sub plot-go(IO::Path $dir, Str $data, Str $base, Str $par) {
    plot-go-args($dir, $base, ('-settype', 'xydy', $data, '-nxy', $base, '-param', $par));
}

# plot-go drawing $base.agr/.eps/.pdf in $dir from its input arguments (the
# data files and -param). OFE-Go's runPlotGoArgs.
sub plot-go-args(IO::Path $dir, Str $base, @input) {
    # an earlier run's: only what this one draws counts
    $dir.add("$base.$_").unlink for <agr eps pdf>;
    for <EPS PDF> -> $device {
        my @args = |@input, '-hdevice', $device, '-hardcopy', '-printfile', $base ~ '.' ~ $device.lc;
        @args.append('-saveall', "$base.agr") if $device eq 'EPS';
        my $p = run 'plot-go', |@args, :cwd($dir), :out, :err;
        my $out = $p.out.slurp(:close) ~ $p.err.slurp(:close);
        die "plot-go: exit { $p.exitcode }: { $out.trim }" unless $p.exitcode == 0;
    }
    # plot-go can exit zero without drawing: a missing file is a warning,
    # never a silent gap (as OFE-Go's runPlotGo).
    for <agr pdf> -> $ext {
        die "plot-go wrote no $base.$ext" unless $dir.add("$base.$ext").e;
    }
}

# The plotted points go to a new file of a name no other file has (created
# exclusively), so the plot folder's own files - the input among them,
# when it is there - are never overwritten or removed with it. OFE-Go's
# writePlotPoints is the twin.
sub plot-points(IO::Path $dir, Str $text --> Str) {
    loop {
        my $name = ".inverse-laplace-points-{ $*PID }-{ (^1_000_000_000).pick }.dat";
        my $fh = try $dir.add($name).open(:x);
        unless $fh {
            next if $dir.add($name).e;   # taken: another name
            die "cannot write the plotted points in $dir: { $! // 'not writable' }";
        }
        $fh.print($text);
        $fh.close;
        return $name;
    }
}

sub write-decay($gb, %b, @grid, %opt, IO::Path $dir) {
    my $id = %b<id>;
    my $base = "fit-curves-$id";
    $gb.Graph.gph = $base;
    $dir.add($base).spurt: "#Curvas teoricas para data$id.dat (inverse Laplace)\n" ~
        curve-times($gb.Graph.Xaxis, %b<times>.List, %opt<num>.Int)
            .map({ my $y = model(%b, @grid, $_); $y.isNaN || $y.abs == Inf ?? Empty !! sprintf("%.10g %e\n", $_, $y) }).join;
    $gb.write-agr(:path(~$dir));
    my @errs = plot-errors(%b, ?%opt<reduced-chi2>);
    $dir.add("fit-residues-$id.res").spurt: "# Data and Theoretical values: exp_x exp_y theo_y diff\n" ~
        (^%b<times>.elems).map({ sprintf("%e %e %e %e\n", %b<times>[$_], %b<observed>[$_], %b<reconstructed>[$_], %b<residuals>[$_]) }).join;
    my $data = plot-points($dir, (^%b<times>.elems).map({ sprintf("%.10g %.10g %.10g\n", %b<times>[$_], %b<observed>[$_], @errs[$_]) }).join);
    LEAVE { $dir.add($data).unlink if $data.defined }
    plot-go($dir, $data, $base, "fit$id.agr-par");
}

sub copy-axis($from, Str $tag) {
    my $axis = Axis.new.read("# $tag Normal 0 1 1 1 decimal 0 x");
    $axis.h{$_} = $from.h{$_} for $from.h.keys;
    $axis
}

sub write-profile($gb, %b, @grid, IO::Path $dir) {
    my $id = %b<id>;
    my $label = 'relaxation time';
    $label ~= " ({ %b<unit>.subst('µ', '\xm\f{}', :g) })" if %b<unit>.chars;
    my $x = copy-axis($gb.Graph.Xaxis, 'XAXIS');
    $x.h<type label format precision> = 'Logarithmic', $label, 'power', '0';
    $x.auto(True);
    $x.scale(min => @grid[0], max => @grid[*-1], nt => 5, :auto);
    my $y = copy-axis($gb.Graph.Yaxis, 'YAXIS');
    $y.h<type label> = 'Normal', 'amplitude per decade';
    $y.auto(True);
    my ($lo, $hi) = %b<densityPerDecade>.min, %b<densityPerDecade>.max;
    $y.scale(min => min(0, $lo), max => $hi, nt => 5, :auto);
    $y.h<min> = 0 if $lo >= 0; # a profile is nonnegative: no empty band below zero
    my $base = "profile-$id";
    my $graph = $gb.Graph;
    my ($gx, $gy, $gph, @curves) = $graph.Xaxis, $graph.Yaxis, $graph.gph, |$graph.Curves;
    $graph.Xaxis = $x;
    $graph.Yaxis = $y;
    $graph.gph = $base;
    # splice, not assignment: Rakupp 5.12 stores a List, not the Array,
    # when an array attribute is assigned through a method (Block's Graph)
    $graph.Curves.splice(0, *, $(%( |$graph.Curves[0], errorbars => 'off' )));
    $dir.add($base).spurt: "#relaxation-time profile\n" ~
        (^@grid).map({ sprintf("%.10g %e\n", @grid[$_], %b<densityPerDecade>[$_]) }).join;
    my $data = plot-points($dir, (^@grid).map({ sprintf("%.10g %.10g 0\n", @grid[$_], %b<densityPerDecade>[$_]) }).join);
    LEAVE {
        $dir.add($data).unlink if $data.defined;
        $graph.Xaxis = $gx; $graph.Yaxis = $gy; $graph.gph = $gph; $graph.Curves.splice(0, *, @curves);
    }
    my $decay-par = $dir.add("fit$id.agr-par").slurp;
    $gb.write-agr(:path(~$dir));
    my $par = "profile$id.agr-par";
    # write-agr names it after the block, as the decay's: keep the decay's.
    $dir.add("fit$id.agr-par").rename($dir.add($par));
    $dir.add("fit$id.agr-par").spurt: $decay-par;
    # The profile's points are many and close: draw only its line.
    $dir.add($par).spurt: $dir.add($par).slurp.subst(/^^ (\s* '@'? \s* 's0 symbol ') \d+ $$/, { "{$0}0" }, :g);
    plot-go($dir, $data, $base, $par);
}

# The unit of a block's recorded times: --time-unit when given, else the one
# its X axis is labelled with, as the user set it when preparing the data -
# the block's own # XAXIS label, else the engine's Xname (its entry for the
# block's position among the selected blocks) - written in parentheses at
# the label's end, as in "\xt\f{} (s)". A label in arbitrary units ("x axis
# (a.u)", the default) or without parentheses gives no unit. The unit only
# labels results: times are used as they are. OFE-Go's inversionUnit.
sub time-unit(Str $explicit, Str $chunk, %engine, Int $position --> Str) {
    return 'µs' if $explicit eq 'us';
    return $explicit if $explicit.chars;
    # The last # XAXIS line is the one the block's plot uses.
    my $label;
    for $chunk.lines -> $line {
        my @words = $line.words;
        if @words.elems > 1 && @words[0] eq '#' && @words[1] eq 'XAXIS' {
            $label = @words.elems > 9 ?? @words[9..*].join(' ') !! '';
        }
    }
    return label-unit($label) if $label.defined;
    my @names = (%engine<Xname> // '').Str.split(/ '\\'+ ',' /);
    label-unit(@names[min($position, @names.end)])
}

sub label-unit(Str $label --> Str) {
    return '' unless $label ~~ / '(' (<-[()]>*) ')' \s* $ /;
    my $unit = $0.Str.trim;
    $unit ~~ m:i/^ [ 'a' '.'? \s* 'u' '.'? | 'arb' '.'? \s* 'unit' 's'? | 'u' '.'? \s* 'a' '.'? ] $/ ?? '' !! $unit
}

# The stack draws every solved block's relaxation-time profile in one plot,
# each normalised to area 1 (over log10 of the relaxation time) and raised
# above the one before it, filled white so a profile hides the ones behind
# it. Profiles are ordered by a value of their "# DATA" line (--stack-by=K,
# the K-th value after "="; 0 = block order). With --stack-perspective each
# profile is also moved right along the time axis, a waterfall seen at an
# angle: then only the front profile sits on the axis's own times. OFE-Go's
# inverse_laplace_stack.go is the twin.
constant STACK = 'profiles-stack';

sub stack-files() { STACK, "{STACK}.agr", "{STACK}.eps", "{STACK}.pdf", "{STACK}.agr-par" }

# The values of a block's "# DATA" line: its words after "=" (up to a
# second "=", as the block reader takes them).
# The name of a block's DATA values, the words before the "=" on its
# # DATA line ("dum" in "# DATA dum = 1e6 1"): a fit's results table heads
# them dum_1, dum_2. "" when the line names none (OFE-Go's dataName).
sub data-name(Str $chunk) {
    for $chunk.lines -> $line {
        my @w = $line.words;
        if @w.elems > 1 && @w[0] eq '#' && @w[1] eq 'DATA' {
            return '' unless $line.contains('=');
            return $line.split('=', 2)[0].words.skip(2).join(' ');
        }
    }
    ''
}

sub data-values(Str $chunk) {
    for $chunk.lines -> $line {
        my @w = $line.words;
        if @w.elems > 1 && @w[0] eq '#' && @w[1] eq 'DATA' {
            my @parts = $line.split('=');
            return () if @parts.elems < 2;
            return @parts[1].words.List;
        }
    }
    ()
}

# A profile's area over log10 of the relaxation time (the sum of its
# amplitudes); 0 when it has none to divide by.
sub stack-area(%b) {
    my $area = [+] (%b<amplitude> // ()).map(*.Num);
    $area > 0 && $area != Inf && (%b<densityPerDecade> // ()).elems ?? $area !! 0
}

# The blocks in stack order, each profile divided by its area. A block
# without a positive area is left out with a warning; when a block has no
# number as its stack-by-th DATA value the whole stack falls back to block
# order and says so. No stack below two profiles.
sub stack-entries(@sources, Int $stack-by) {
    my @warnings;
    my @kept;
    for @sources -> %s {
        if stack-area(%s) > 0 { @kept.push(%s) }
        else { @warnings.push("block %s<id>: no positive area, left out of the stack") }
    }
    return ((), ()) if @kept.elems < 2;
    my ($unit, $scales, $note) = stack-scales(@kept);
    return ((), (|@warnings, $note).List) unless $scales.defined;
    @warnings.push($note) if $note.chars;
    # Plain columns have no DATA line: block order, nothing to warn about.
    my $by-value = $stack-by > 0 && so @kept.first({ (.<data> // ()).elems });
    my @values;
    if $by-value {
        for @kept -> %s {
            my @d = (%s<data> // ()).List;
            my $v = $stack-by <= @d.elems ?? read-number(~@d[$stack-by - 1]) !! Nil;
            unless $v.defined {
                @warnings.push("stack in block order: block %s<id> has no number as DATA value $stack-by");
                $by-value = False;
                last;
            }
            @values.push($v);
        }
    }
    my @entries = (^@kept).map(-> $i {
        my %s := @kept[$i];
        my $area = stack-area(%s);
        my $label = %s<tag> // '';
        $label = "block%s<id>" unless $label.chars;
        $label = ~%s<data>[$stack-by - 1] if $by-value;
        %( :$label, value => ($by-value ?? @values[$i] !! 0e0), :$unit, scale => $scales[$i],
           density => %s<densityPerDecade>.map({ .Num / $area }).List )
    });
    @entries = @entries.sort({ .<value> }) if $by-value;   # sort is stable
    (@entries.List, @warnings.List)
}

# The time units a stack converts between (a block's unit is its X-axis
# label's): blocks in s and in ms share one axis only converted (Codex
# audit 2026-12-15: they were drawn in one unit's numbers, 1000x off).
my %STACK-UNIT-SECONDS = 's' => 1e0, 'sec' => 1e0, 'ms' => 1e-3, 'µs' => 1e-6, 'μs' => 1e-6, 'us' => 1e-6,
                         'ns' => 1e-9, 'min' => 60e0, 'h' => 3600e0;

# stack-scales: the stack's unit (the first block's that has one), each
# block's factor into it (a block without a unit is taken as in it) and a
# note; no factors when two given units differ and one is not known. OFE-Go's
# stackScales.
# stack-unit-text: a unit as read - \xm (the Symbol font's µ) is µ, other
# Grace markup dropped (Codex audit 2026-12-15: \xm\f{}s was not taken as
# µs). OFE-Go's stackUnitText.
our sub stack-unit-text(Str $unit --> Str) {
    $unit.subst("\\xm", 'µ', :g).subst(/ \x5C 'f{' <-[}]>* '}' | \x5C 'f' <[0..9A..Za..z]> | \x5C <[0..9NsSx+-]> /, '', :g).trim
}

our sub stack-scales(@kept) {
    my $giver = @kept.first({ (.<unit> // '').chars }) // @kept[0];
    my $unit = $giver<unit> // '';
    my (@scales, @other);
    for @kept -> %s {
        my $u = %s<unit> // '';
        my ($ut, $unitt) = stack-unit-text($u), stack-unit-text($unit);
        if !$u.chars || $ut eq $unitt { @scales.push(1e0); next }
        my ($from, $to) = %STACK-UNIT-SECONDS{$ut}, %STACK-UNIT-SECONDS{$unitt};
        return ($unit, Nil, "not drawn: block $giver<id>'s times are in \"$unitt\", block %s<id>'s in \"$ut\"")
            unless $from.defined && $to.defined;
        @scales.push($from / $to);
        @other.push($ut) unless $ut eq any(@other);
    }
    ($unit, @scales.List, @other ?? "times in { @other.join(', ') } converted to { stack-unit-text($unit) }" !! '')
}

# The profiles labelled: at most ten, spread evenly from the front (0) to
# the back (n-1), both always, so no two labels are closer than a ninth of
# the stack. Whole numbers, rounded half up, as OFE-Go's stackLabelled.
# stack-text: a profile's label as the plot writes it (user, 2026-12-15:
# Grace power format): a number written with an exponent, or from 10^4 on,
# or under 10^-3, as 8.2x10^6 (10^6 for a mantissa of 1); anything else as
# it is. OFE-Go's stackText writes the same.
our sub stack-text(Str() $label --> Str) {
    my $s = $label.trim;
    my $plain = $label.subst('"', "'", :g);
    return $plain unless $s ~~ /^ <[+-]>? [ \d+ [ '.' \d* ]? | '.' \d+ ] [ <[eE]> <[+-]>? \d+ ]? $/;
    my $v = $s.Num;
    return $plain if $v == 0 || $v.abs == Inf;
    my $a = $v.abs;
    return $plain if !$s.contains(/<[eE]>/) && $a >= 1e-3 && $a < 1e4;
    my $e = floor(log10($a)).Int;
    my $m = sprintf('%.6g', $v / 10e0 ** $e);
    if $m eq '10' | '-10' {
        $e++;
        $m = sprintf('%.6g', $v / 10e0 ** $e);
    }
    my $pow = "10\\S{$e}\\N";
    return $pow if $m eq '1';
    return "-$pow" if $m eq '-1';
    $m ~ '\\x\\#{b4}\\f{}' ~ $pow
}

our sub stack-labelled(Int $n) {
    my $m = min($n, 10);
    (^$m).map({ (2 * $_ * ($n - 1) + ($m - 1)) div (2 * ($m - 1)) }).List
}

# profiles-stack(.agr/.eps/.pdf) in $dir from the profiles on @grid, through
# the parameter file a profile gets, changed for a stack: no frame, no Y
# scale, ticks out on the bottom axis only, one white-filled line set per
# profile, back to front.
sub write-stack(IO::Path $dir, @grid, @entries, Bool $perspective) {
    my $n = @entries.elems;
    return if $n < 2;
    my $unit = @entries[0]<unit> // '';
    # the times each profile spans, in the stack's unit
    my $lo = @entries.map({ @grid[0] * .<scale> }).min;
    my $hi = @entries.map({ @grid[*-1] * .<scale> }).max;
    # a failed or stopped drawing keeps the earlier stack
    draw-files($dir, stack-files(), -> $tmp { draw-stack($tmp, @grid, @entries, $perspective, $unit, $lo, $hi) });
}

# write-stack's drawing, into $dir.
sub draw-stack(IO::Path $dir, @grid, @entries, Bool $perspective, $unit, $lo, $hi) {
    my $n = @entries.elems;
    my $peak = @entries.map({ .<density>.max }).max;
    die "the profiles are all zero" unless $peak > 0;
    my $dy = $peak * min(1e0, 2.5e0 / ($n - 1));
    # the first profile sits above the X axis, not on it (user, 2026-12-16):
    # every profile is lifted by 8% of the stack's height
    my $base = 0.08e0 * ($peak + $dy * ($n - 1));
    my $dx = $perspective ?? 0.25e0 * log10($hi / $lo) / ($n - 1) !! 0e0;
    my &shift = -> $i { 10e0 ** ($dx * $i) };
    my $gb = DataBlock.new.No(0).read("# DATA \n# TAG = stack\n1 1\n2 2\n3 3\n", :quiet);
    my $label = 'relaxation time';
    $label ~= " ({ $unit.subst('µ', '\xm\f{}', :g) })" if $unit.chars;
    my $x = copy-axis($gb.Graph.Xaxis, 'XAXIS');
    $x.h<type label format precision> = 'Logarithmic', $label, 'power', '0';
    $x.auto(True);
    # room on the right for the labels
    $x.scale(min => $lo, max => $hi * shift($n - 1) * 8, nt => 5, :auto);
    my $y = copy-axis($gb.Graph.Yaxis, 'YAXIS');
    # short (user, 2026-12-15): each profile's area is 1, as the README says
    $y.h<type label> = 'Normal', 'amplitude (a.u.)';
    $y.auto(True);
    $y.scale(min => 0, max => ($base + $peak + $dy * ($n - 1)) * 1.02e0, nt => 5, :auto);
    $y.h<min> = 0;
    $gb.Graph.Xaxis = $x;
    $gb.Graph.Yaxis = $y;
    # splice, not assignment: Rakupp 5.12 stores a List, not the Array,
    # when an array attribute is assigned through a method (Block's Graph)
    $gb.Graph.Curves.splice(0, *, $(%( |$gb.Graph.Curves[0], errorbars => 'off' )));
    # write-agr writes fit1.agr-par: into a folder of its own, never over a
    # block's
    my $tmp = $dir.add(".inverse-laplace-stack-{ $*PID }-{ (^1_000_000_000).pick }");
    $tmp.mkdir;
    my $par;
    {
        LEAVE { .unlink for $tmp.dir; $tmp.rmdir }
        $gb.Graph.path(~$tmp);
        $gb.Graph.gph = STACK;
        $tmp.add(STACK).spurt('');
        $gb.write-agr(:path(~$tmp));
        $par = $tmp.add('fit1.agr-par').slurp;
    }
    my @set = $par.lines.grep(/^ \s* 's0 '/);
    die "the plot parameters have no set to copy" unless @set;
    my $sets = (^$n).map(-> $k {
        @set.map(-> $line is copy {
            $line = $line.subst('s0 ', "s$k ");
            my @w = $line.words;
            my $key = @w[1] eq 'legend' ?? 'legend' !! @w[1 .. min(@w.end, 2)].join(' ');
            given $key {
                when 'type xydy' | 'type xy' { $line = "    s$k type xy" }
                when /^ 'symbol ' \d+ $/     { $line = "    s$k symbol 0" }
                when 'line type'             { $line = "    s$k line type 1" }
                when 'line linewidth'        { $line = "    s$k line linewidth 1.0" }
                when 'line color'            { $line = "    s$k line color 1" }
                when 'fill type'             { $line = "    s$k fill type 1" }
                when 'fill color'            { $line = "    s$k fill color 0" }
                when 'fill pattern'          { $line = "    s$k fill pattern 1" }
                # legend off: the PDF shows none; the interactive plot
                # names the profile by it
                when 'legend'                { $line = "    s$k legend \"{ @entries[$n - 1 - $k]<label>.subst('"', "'", :g) }\"" }
            }
            $line
        }).join("\n")
    }).join("\n");
    my %swap = 'xaxis bar off' => '    xaxis  bar on',
               'xaxis tick in' => '    xaxis  tick out', 'xaxis tick both' => '    xaxis  tick out',
               'xaxis tick place both' => '    xaxis  tick place normal', 'xaxis tick place opposite' => '    xaxis  tick place normal',
               'xaxis ticklabel place both' => '    xaxis  ticklabel place normal', 'xaxis ticklabel place opposite' => '    xaxis  ticklabel place normal',
               'yaxis tick on' => '    yaxis  tick off', 'yaxis ticklabel on' => '    yaxis  ticklabel off',
               'legend on' => '    legend off', 'frame linestyle 1' => '    frame linestyle 0';
    my @lines;
    for $par.split("\n") -> $line is copy {
        next if $line ~~ /^ \s* 's' \d+ ' '/;
        # smaller axis texts than a fit plot's (user, 2026-12-15)
        $line = $line.subst(/ <?after ' '> \S+ $/, '1.200000')
            if $line ~~ /^ \s* [ 'xaxis' \s+ 'label' | 'xaxis' \s+ 'ticklabel' | 'yaxis' \s+ 'label' ] \s+ 'char size ' \S+ $/;
        $line = %swap{$line.words.join(' ')} // $line;
        @lines.push($line);
        @lines.push($sets) if $line.trim eq 'frame background pattern 0' | 'frame background pattern 1';
    }
    my $text = @lines.join("\n").subst(/^^ (\s* 'string def ') '"[' <-["\n]>* ']"' $$/, { "{$0}\"\"" }, :g);
    die "the plot parameters have no frame to put the sets after" unless $text.contains('    s0 type xy');
    my $labels = stack-labelled($n).map(-> $i {
        sprintf("with string\n    string on\n    string loctype world\n    string g0\n    string %.6g, %.6g\n" ~
                "    string color 1\n    string rot 0\n    string font 4\n    string just 0\n    string char size 0.600000\n    string def \"%s\"\n",
                @grid[*-1] * @entries[$i]<scale> * shift($i) * 1.3e0, $base + $dy * $i, stack-text(@entries[$i]<label>))
    }).join;
    $text = $text.subst(/\n+ $/, '') ~ "\n" ~ $labels;
    my $data = (reverse ^$n).map(-> $i {
        my ($off, $s) = $base + $dy * $i, shift($i) * @entries[$i]<scale>;
        sprintf("%.10g %.10g\n", @grid[0] * $s, $off) ~
        (^@grid).map({ sprintf("%.10g %.10g\n", @grid[$_] * $s, @entries[$i]<density>[$_] + $off) }).join ~
        sprintf("%.10g %.10g\n&\n", @grid[*-1] * $s, $off)
    }).join;
    $dir.add("{STACK}.agr-par").spurt($text);
    $dir.add(STACK).spurt($data);
    plot-go-args($dir, STACK, ('-settype', 'xy', STACK, '-param', "{STACK}.agr-par"));
}

# One stack from saved solve results (the JSON a solve writes, one per input
# file), in the order given: what a batch of files shares. Their grids must
# be the same. OFE-Go's stackResults.
sub inverse-laplace-stack(@paths, Str:D :$plot-dir!, Int:D :$stack-by!, Bool:D :$perspective!) is export {
    die "--stack-results draws into --plot-dir from one or more saved solve results"
        unless $plot-dir.chars && @paths;
    die "--stack-by must be 0 (block order) or a DATA value's position, 1 or more" if $stack-by < 0;
    my (@grid, @sources);
    for @paths -> $path {
        my %r = from-json($path.IO.slurp);
        die "$path: not a solve result (no grid)" unless (%r<grid> // ()).elems >= 2;
        my @g = %r<grid>.map(*.Num);
        if !@grid { @grid = @g }
        elsif @g.elems != @grid.elems || (^@g).first({ abs(@g[$_] - @grid[$_]) > 1e-9 * abs(@grid[$_]) }).defined {
            die "$path: its relaxation-time grid differs from @paths[0]'s";
        }
        for (%r<blocks> // ()).grep({ .<status> eq 'ok' }) -> %b {
            @sources.push(%b);
        }
    }
    my ($entries, $notes) = stack-entries(@sources, $stack-by);
    # units that cannot share an axis: that is why, not the count
    with $notes.first(*.starts-with('not drawn: ')) { die "no stack: { .substr(11) }" }
    die "a stack needs at least two solved profiles" if $entries.elems < 2;
    my $dir = $plot-dir.IO;
    $dir.mkdir;
    input-among-files(@paths, $dir, stack-files());
    my $probe = run 'plot-go', '-version', :out, :err;
    $probe.out.slurp(:close); $probe.err.slurp(:close);
    die "plots not written: plot-go not found" unless $probe.exitcode == 0;
    write-stack($dir, @grid, @$entries, $perspective);
    say to-json(%( schemaVersion => 1, operation => 'stack', plotWarnings => $notes.Array ));
}
