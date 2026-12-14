unit module OneFit::Engine::Axes;

# A computed axis value from floating-point data (Num) without the binary
# noise: the shortest decimal within tol, as OFE-Go's grammar prints them
# (format_near in rust/grammar/src/axes.rs, onefite-native b883e2a and
# ac09d8f). Exact fractions (Rat, the fits' data) and given bounds are
# kept as they are.
sub near($n, $tol) {
    return $n unless $n ~~ Num && $n.abs < Inf && $n != 0 && $tol > 0;
    for 0 ..^ 17 -> $digits {
        my $r = sprintf("%.{$digits}e", $n).Num;
        return $r if abs($r - $n) <= $tol;
    }
    $n
}

class Axis is export {
    has %!axis = %(
	auto      => True,
	precision => 0
    );
    
    method read ($str, Bool :h(:hash($h))) {
	my @arr = $str.split: /\s+/;
	my $i=1;
	for <tag type min max step ticks format precision> {
	    %!axis{$_}=@arr[$i++];
	}
	%!axis<label>=@arr[9 ..^ @arr.elems].join: " ";
	%!axis<grid>="off";
	%!axis<gridlinetype> =1;
	%!axis<gridlinewidth>=2;
	($h.Bool) ?? %!axis !! self;
    }
    multi method auto () { %!axis<auto> }
    multi method auto (Bool $a) { %!axis<auto>=$a; self }
    multi method precision () { %!axis<precision> }
    multi method precision ($val) { %!axis<precision>=$val; self }
    multi method type () { %!axis<type>}
    multi method type ($type) { %!axis<type> = $type; self }
    method get () { %!axis }
    method h () { %!axis }
    method hash () { %!axis }
    method grid (Str :$set) {
	if $set.defined {
	    %!axis<grid>=$set;
	    %!axis<gridlinetype> =2;
	    
	}
	self
    }
    method scale (:$min,:$max,:$nt, Bool :$auto) {
	# algorithm from chatGPT
	if (%!axis<type> eq "Normal") {
	    %!axis<step> = ($max-$min)/$nt; # unrouded step
	    my $mag  = 10**(floor(log10(%!axis<step>)));
	    %!axis<step> = (2,5,10).grep( { $_*$mag >= %!axis<step> } )[0] * $mag; # rounded step
	    %!axis<step> = near(%!axis<step>, %!axis<step> * 1e-9);
	    %!axis<min max>=($min, $max);
	    if $auto.Bool {
		%!axis<min>  = near(floor(($min-%!axis<step>/4)/%!axis<step>)*%!axis<step>, %!axis<step> * 1e-9);
		%!axis<max>  = near(ceiling(($max+%!axis<step>/4)/%!axis<step>)*%!axis<step>, %!axis<step> * 1e-9);
	    }
	    %!axis<precision>=abs(log10(%!axis<step>).floor) if log10(%!axis<step>).floor < 0;
	}
	else {
	    %!axis<step> = 10;
	    %!axis<ticks> = 9;
	    %!axis<min max>=($min, $max);
	    if $auto.Bool {
		%!axis<min>  = near(0.9*$min, abs(0.9*$min) * 1e-12);
		%!axis<max>  = near(1.1*$max, abs(1.1*$max) * 1e-12);
	    }
	    %!axis<precision> = 0;
	    %!axis<format>    = "power";
	}
	self
    }
    method auto-scale (:$min,:$max,:$nt) {
	# algorithm from chatGPT
	if %!axis<type> eq "Normal" {
	    %!axis<step> = ($max-$min)/$nt; # unrouded step 
	    my $mag  = 10**(floor(log10(%!axis<step>)));
	    %!axis<step> = (2,5,10).grep( { $_*$mag >= %!axis<step> } )[0] * $mag; # rounded step
	    %!axis<step> = near(%!axis<step>, %!axis<step> * 1e-9);
	    %!axis<min>  = near(floor(($min-%!axis<step>/4)/%!axis<step>)*%!axis<step>, %!axis<step> * 1e-9);
	    %!axis<max>  = near(ceiling(($max+%!axis<step>/4)/%!axis<step>)*%!axis<step>, %!axis<step> * 1e-9);
	    %!axis<precision>=abs(log10(%!axis<step>).floor) if log10(%!axis<step>).floor < 0;
	}
	else {
	    %!axis<step> = 10;
	    %!axis<ticks> = 9;
	    %!axis<min>  = near(0.9*$min, abs(0.9*$min) * 1e-12);
	    %!axis<max>  = near(1.1*$max, abs(1.1*$max) * 1e-12);
	    %!axis<precision> = 0;
	    %!axis<format>    = "power";

	}
	self
    }
}
 
