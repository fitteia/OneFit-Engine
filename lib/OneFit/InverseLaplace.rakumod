unit module OneFit::InverseLaplace;

use JSON::Fast;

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
        means => @means, gram => @gram, differences => @d, :$weight-sum)
}

sub solve-spectrum(@times, @signal, @sigma, @grid, Num:D $lambda, Bool:D $baseline, Str:D $penalty, %cache) {
    my $design = %cache<design>;
    unless $design.defined && $design.times eqv @times.Array && $design.sigma eqv @sigma.Array {
        $design = make-design(@times, @sigma, @grid, $lambda, $baseline, $penalty);
        return Nil unless $design.defined;
        %cache<design> = $design;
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
        :$amplitude, reconstructed => @reconstructed, residuals => @residuals,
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

sub read-block(Int:D $id, Str:D $text, :%settings, Bool:D :$list, :@grid, :%cache) {
    my $tag = '';
    for $text.lines -> $line {
        if $line ~~ /^ \s* '#' \s* TAG \s* '=' (.*) $/ {
            $tag = ~$0.trim;
            last;
        }
    }
    my %block = :$id, :$tag, status => 'ok', pointCount => 0;
    my num @times;
    my num @observed;
    my num @sigma;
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
        if @fields.elems == 3 && %settings<weights> eq 'auto' {
            my $error = read-number(@fields[2]);
            return block-error(%block, 'invalid-uncertainty', 'uncertainty must be finite and positive')
                unless $error.defined && $error > 0;
            @sigma.push($error);
        }
        @times.push($x);
        @observed.push($y);
    }
    if @times {
        %block<timeMin> = @times.min;
        %block<timeMax> = @times.max;
    }
    return block-error(%block, 'invalid-uncertainty', 'uncertainties must be supplied for every selected point')
        if @sigma && @sigma.elems != @times.elems;
    return block-error(%block, 'insufficient-data', 'need at least three distinct measured times')
        if @times.unique.elems < 3;
    return %block if $list;
    my $solved = solve-spectrum(@times, @observed, @sigma, @grid, %settings<lambda>.Num, %settings<baseline>, %settings<penalty>, %cache);
    return block-error(%block, 'solver-did-not-converge', 'nonnegative least squares did not converge')
        unless $solved.defined;
    %block{.key} = .value for $solved.pairs;
    %block<times> = @times.Array;
    %block<observed> = @observed.Array;
    %block<sigma> = @sigma.Array if @sigma;
    %block
}

sub inverse-laplace(Str:D $path, Str:D :$time-unit!, Bool:D :$list-blocks!,
                   Str:D :$blocks!, Str:D :$weights!, Str:D :$penalty!, Bool:D :$baseline!,
                   :$min-time, :$max-time, :$lambda, Int:D :$bins!,
                   Str:D :$window!, Str:D :$version!) is export {
    die "give one input file and --time-unit=s, ms or us"
        unless $path.chars && $time-unit eq any('s', 'ms', 'us');
    my %settings = :$bins, :$baseline, :$weights, :$penalty, window => Nil;
    my %reply = schemaVersion => 1, timeUnit => $time-unit, operation => 'list';
    my @grid;
    unless $list-blocks {
        die "give positive, increasing --min-time and --max-time"
            unless $min-time.defined && $max-time.defined && finite($min-time.Num) &&
                   finite($max-time.Num) && 0 < $min-time < $max-time &&
                   log10($max-time) > log10($min-time);
        die "give finite nonnegative --lambda and choose 8–256 bins"
            unless $lambda.defined && finite($lambda.Num) && $lambda >= 0 && 8 <= $bins <= 256;
        die "--penalty must be curvature or slope" unless $penalty eq any("curvature", "slope");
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
    if $path.IO.extension.lc eq 'json' {
        my $dados = from-json($contents)<Dados>;
        die "JSON contains no measured Dados" unless $dados ~~ Str:D && $dados.trim.chars;
        $contents = $dados;
    }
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
    my %cache;
    for @sources.kv -> $i, $rows {
        next if %ids && !%ids{$i + 1};
        @results.push(read-block($i + 1, $rows, :%settings, :list($list-blocks), :@grid, :%cache));
    }
    %reply<blocks> = @results.Array;
    say to-json(%reply);
}
