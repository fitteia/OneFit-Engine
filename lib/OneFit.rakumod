unit module OneFit;

use OneFit::Engine::Parameters;
use OneFit::Engine::Axes;
use OneFit::Engine::Titles;
use OneFit::Engine::Blocks;
use OneFit::Engine::Functions;
use OneFit::Engine::CodeC;
use OneFit::Engine::Stpfiles;
use OneFit::Engine::MinuitStatus;
use OneFit::SAV;

# tchi2 is the EXACT sum of the blocks' chi2 values, each read as the exact
# decimal its fit.out text says - scientific notation ("4.8431e-05")
# included - and printed in full plain decimal. It used to be a float sum
# passed through .Rat, whose 1e-6 simplification lost accuracy
# (5.23831e-06 printed as 0.0000052, 4.39105e-12 as 0, 0.0434950601 as
# 0.043495). The same total as the Go port (onefite-native).
our sub exact-decimal($v --> FatRat) {
    # a block with no chi2 recorded (fit.out's "0" is falsy, so it is never
    # stored) counts 0, as the old .sum did
    return FatRat.new(0, 1) without $v;
    # a Rat (fit.out's "0.0345875" read as a number) is exact already; its
    # text is not - Rat.Str gave "0.034588" (2767/80000: as many decimals
    # as the denominator has digits)
    return $v.FatRat if $v ~~ Rational;
    my $s = (~$v).trim;
    if $s ~~ /^ (<[-+]>?) (\d*) ['.' (\d*)]? [<[eE]> (<[-+]>? \d+)]? $/ && ($1.chars || ($2 // '').chars) {
        my $frac = ~($2 // '');
        my $r = FatRat.new((~$1 ~ $frac || '0').Int, 10 ** $frac.chars);
        $r *= FatRat.new(10, 1) ** $3.Int if $3.defined;
        return $0 eq '-' ?? -$r !! $r;
    }
    (try $v.Numeric.FatRat) // FatRat.new(0, 1)
}
our sub exact-decimal-str(FatRat $r --> Str) {
    my ($n, $d) = $r.nude;
    my ($t, $k) = $d, 0;
    my ($twos, $fives) = 0, 0;
    while $t %% 2 { $t div= 2; $twos++ }
    while $t %% 5 { $t div= 5; $fives++ }
    return $r.Str unless $t == 1;            # not a terminating decimal
    $k = max($twos, $fives);
    my $digits = ($n.abs * 10 ** $k div $d).Str;
    if $k {
        $digits = '0' x ($k + 1 - $digits.chars) ~ $digits if $digits.chars <= $k;
        $digits = $digits.substr(0, *-$k) ~ '.' ~ $digits.substr(*-$k);
        $digits .= subst(/ '0'+ $ /, '').subst(/ '.' $ /, '');
    }
    ($n < 0 ?? '-' !! '') ~ $digits
}

# All.pdf: the PDFs named, in order, joined into $out in $cwd, as `pdftk
# PDFS cat output OUT` did - by plot-go -merge (plot-go v1.2.0 and later,
# Go's standard library, no PDF tool), found on PATH as the C core finds
# it to draw the plots. pdftk is only the fallback, for a plot-go older
# than v1.2.0 (no -merge) or none, so an existing install keeps working.
# Dies, naming both reasons, when neither can.
our sub merge-pdfs(*@pdfs, :$cwd!, Str :$out = 'All.pdf') {
    my $plot-go = run 'plot-go', '-merge', '-o', $out, |@pdfs, :$cwd, :out, :err;
    $plot-go.out.slurp(:close);
    my $why = $plot-go.err.slurp(:close).trim;
    return True if $plot-go.exitcode == 0;
    $why = 'plot-go not found' if $plot-go.exitcode == -1;
    my $pdftk = run 'pdftk', |@pdfs, 'cat', 'output', $out, :$cwd, :out, :err;
    $pdftk.out.slurp(:close);
    my $tk-why = $pdftk.err.slurp(:close).trim;
    return True if $pdftk.exitcode == 0;
    $tk-why = 'pdftk not found' if $pdftk.exitcode == -1;
    die "could not merge the PDFs into $out: $why; $tk-why";
}

# The man page is rendered from bin/onefite's POD block, its #| / #= notes
# and its MAIN signatures; man-source-digest is a digest of those lines (and
# of nothing else in the file), stamped in the committed onefite.1 by
# onefite man --man. t/21-man-page checks the stamp against bin/onefite, so
# the committed page cannot fall behind unnoticed. A digest of the source,
# not a comparison of pages: the page itself differs between Rakudo
# versions.
our sub man-source-digest(Str $src --> Str) {
    my @keep;
    my ($pod, $sig) = False, False;
    for $src.lines -> $l {
        $pod = True if $l.starts-with('=begin pod');
        if $pod {
            @keep.push: $l;
            $pod = False if $l.starts-with('=end pod');
            next;
        }
        $sig = True if $l ~~ /^ \s* multi \s+ MAIN >>/;
        if $sig {
            @keep.push: $l;
            # the body's "{" ends the signature (a "where { }" is no body)
            $sig = False if $l.subst(/ '#' .* /, '') ~~ / ')' \s* '{' | ^ \s* '{' /;
            next;
        }
        @keep.push: $l if $l.contains('#|') || $l.contains('#=');
    }
    # 64-bit FNV-1a: the same on every Rakudo, no module needed
    my $h = 0xcbf29ce484222325;
    $h = (($h +^ $_) * 0x100000001b3) % 2**64 for @keep.join("\n").encode;
    $h.fmt('%016x')
}

class Engine is export {
    has %!engine;
    has @!blocks;
    has @!par-tables;
    has @!Functions;
    has @!selected-data-override;
    has Bool $!selected-data-override-set = False;
    # the parameters a --#name=value override set on this run (bin/onefite):
    # a resumed individual fit gives them to every block, never a block's
    # own saved value (!use-saved-block-values)
    has @!overridden-parameters;
    has $!path = '.';
    has $!fit-methods = "simp scan min minos";
    
    use JSON::Fast;

    method resources () { %?RESOURCES }
    
    method path ($folder) { $!path = $folder; self }
    
    method read ($file, Bool :$h) {
		die "OFE input file reading error: $file doesn't exist" unless "$file".IO.e;
		if $file.contains('json') {
	    	%!engine = from-json($file.IO.slurp) ;
		}
		else {
			%!engine = read-sav($file);
		}
		%!engine<FitType> = "Global" unless %!engine<FitType>;
		($h.Bool) ?? %!engine !! self;
    }

    method save ($file) {
		my %e=%!engine;
		%e<par-tables> = @!par-tables>>.table;
		if $file.contains('json') {
	    	spurt( $file, to-json(%e, :sorted-keys) );
		}
		else {
			write-sav($file.subst("json", "sav"), %e);
		}
		self
    }

    multi method h () { %!engine }
    multi method h (%e) { %!engine=%e; self }
    multi method hash () { %!engine }
    multi method hash (%e) { %!engine=%e; self }
    multi method get () { %!engine }
    multi method set (%e) { %!engine=%e; self }
    multi method Num ($npts) { %!engine<Num>=$npts }

    # SelectedDataSet is metadata in saved files. Apply it only when the
    # caller explicitly requests a runtime subset with the CLI option.
    method selected-data-tags () {
	my $raw = $!selected-data-override-set
	    ?? @!selected-data-override !! %!engine<Tags>;
	return () unless $raw.defined;
	$raw ~~ Positional ?? $raw.List !! $raw.Str.split(/\s*','\s*/)
    }

    method overridden-parameters (*@names) {
	@!overridden-parameters = @names.map({ .Str.subst(/\s+/, '', :g) });
	self
    }

    method selected-data-set (*@tags) {
	@!selected-data-override = @tags.flatmap({ .Str.split(/\s*','\s*/) });
	$!selected-data-override-set = True;
	self
	}

	# Accept one-based ordinal selectors (#N or $N), including inclusive
	# ranges such as #1-#4. The dollar alias is useful in shell-oriented
	# workflows; exact TAG matching is still checked before this parser.
	 sub selected-ordinal-range(Str:D $selector) {
		my $text = $selector.trim;
		return Nil unless $text ~~ /^ <[\#\$]> \d+ ( '-' <[\#\$]>? \d+ )? $/;
		my @parts = $text.substr(1).split('-');
		my $first = @parts[0].Int;
		my $last = @parts.elems == 2 ?? @parts[1].subst(/^<[\#\$]>/, '').Int !! $first;
		return Nil unless $first > 0 && $last > 0;
		($first, $last) = ($last, $first) if $first > $last;
		($first, $last)
	 }
	
	# A resumed fit's --fit-if (keyword "fit") or --plot-if ("plot"),
	# [BLOCKS:]CONDITION[,STEP] (user's decisions, 2026-12-04): BLOCKS,
	# before the first ':', picks blocks with --selected-dataset's syntax
	# (TAGs, #N, #N-#M), every block without it; a block with its own
	# "# KEYWORD if" line keeps it, with a warning, unless BLOCKS names it
	# (naming replaces); an empty CONDITION removes the named blocks' line.
	# The line goes right after the block's "# DATA" line. Changes Dados and
	# returns the warnings. Twin of onefite-native's setDadosCondition.
	method set-condition (Str:D $keyword, Str:D $value --> List) {
		my ($selector, $condition) = $value.contains(':')
			?? $value.split(':', 2).map(*.trim).List !! ('', $value.trim);
		my @lines = (%!engine<Dados> // '').split("\n");
		my @starts = @lines.grep({ $_ ~~ /^ \s* '#' \s* DATA <|w> / }, :k);
		return () unless @starts;
		my $directive = rx/^ \s* '#' \s* $keyword \s+ if [ \s | $ ] /;
		my @out = @lines[^@starts[0]];
		my @warnings;
		my $matched = 0;
		for @starts.kv -> $k, $start {
			my @block = @lines[$start ..^ (@starts[$k + 1] // @lines.elems)];
			my $tag-line = @block[1..*].first({ .contains('TAG') && .contains('=') });
			my $tag = $tag-line.defined ?? $tag-line.split('=', 2)[1].trim !! '';
			if $selector.chars && !selected-match($selector, $tag, $k + 1) {
				@out.append: @block;
				next;
			}
			$matched++;
			my $own = @block.grep($directive).tail;
			if $own.defined && !$selector.chars {
				my $name = $tag.chars ?? $tag !! "#{ $k + 1 }";
				@warnings.push: "     onefite warning: block $name keeps its own \"{ $own.trim }\" (name it to replace it: --{ $keyword }-if='{ $name }:CONDITION')";
				@out.append: @block;
				next;
			}
			@out.push: @block[0];
			@out.push: "# $keyword if $condition" if $condition.chars;
			@out.append: @block[1..*].grep({ $_ !~~ $directive });
		}
		@warnings.push: "     onefite warning: --{ $keyword }-if: no block matches \"$selector\"" if $selector.chars && !$matched;
		%!engine<Dados> = @out.join("\n");
		@warnings.List
	}

	# --selected-dataset's matching: a comma-separated list of TAGs and
	# one-based #N / #N-#M selectors
	sub selected-match(Str:D $selector, Str:D $tag, Int:D $ordinal --> Bool) {
		for $selector.split(',').map(*.trim).grep(*.chars) -> $s {
			return True if $s eq $tag;
			with selected-ordinal-range($s) -> ($first, $last) {
				return True if $first <= $ordinal <= $last;
			}
		}
		False
	}

	method add-to-hash (*%h) { %!engine{ %h.keys } = %h.values } 

    multi method fit-methods () { $!fit-methods }
    multi method fit-methods (Str $fit-methods) { $!fit-methods = $fit-methods; %!engine<FitMethods> = $fit-methods } 
    
    method initialize () {
	self.blocks(:r);
	self.functions(:r);
	self.code(:w);
	self.code(:c);
	self.parameters(:r);
#	self!write-ndata-h();
	self
    }
    
    multi method data () { %!engine<Dados> }
    multi method data ($dados) { %!engine<Dados>=$dados; self }
    
    method blocks (Str :f(:from($data)),
		   Bool :q(:$quiet),
		   Bool :a(:arr($array)),
		   Bool :r(:read($r)),
		   Bool  :e(:export($export)),
		   Bool :$fit, Bool :$plot,
		   Bool :$All,
		   Bool :v(:verbose($verbose)),
		   Bool :$logx = False,
		   Bool :$logy = False,
		   Bool :$autox = False,
		   Bool :$autoy = False,
		  ) {
		if $r.Bool {
	    	my @arr = ($data.Bool) ??  $data.split( /'#' <ws> DATA <ws>/) !! %!engine<Dados>.split( /'#' <ws> DATA <ws>/);
	    	@!blocks = gather {
			my $i=0;
			for @arr[1 ..^ @arr.elems].pairs.hyper -> $block {
			    my $ordinal = $block.key + 1; # public selector is 1-based (#N)
			    my $chunk = $block.value;
			    $chunk ~~ /TAG <ws> \= <ws> $<tag>=(<-[\n]>+)\n/;
			    my $tag = $<tag>.Str;
		    	if $All {
					try {
						take Block.new.read( '# DATA ' ~ $chunk,:quiet($quiet), :ssz(%!engine<SymbSize>) ).No($i++).path($!path);
						CATCH {
							default {
								die "Error reading block" ~.Str;
							}
						}	
					}
		    	}
		    	else {
					my @selected = self.selected-data-tags;
					if %!engine<SelectAll> || any @selected.map({
						my $selector = .Str;
						my $range = selected-ordinal-range($selector);
						$selector eq $tag || ($range.defined && $ordinal >= $range[0] && $ordinal <= $range[1])
					}) {
						if $fit.defined {
							take Block.new.No($i++).read('# DATA ' ~ $chunk, :fit, :quiet($quiet), :ssz(%!engine<SymbSize>) ).path($!path);
						}
						if $plot.defined {
							take Block.new.No($i++).read('# DATA ' ~ $chunk, :plot, :quiet($quiet), :ssz(%!engine<SymbSize>) ).path($!path);
						}
						if none($fit,$plot) {
							take Block.new.No($i++).read('# DATA ' ~ $chunk, :quiet($quiet), :ssz(%!engine<SymbSize>) ).path($!path);
			    			}
					}
					else {
			    			if $verbose.Bool {
								$*ERR.say($<tag>.Str, " not selected in list ", self.selected-data-tags.join(" "))
			    			}
					}
		    	}
			}
	    }
	    for <Xmin Xmax Ymin Ymax> {
		%!engine{$_} = { my @a= $^a.split(',');
			   @a.push( {@a.tail xx @!blocks.elems-@a.elems}().Slip ).join('\,')
			 }(%!engine{$_})
	    }
	    for @!blocks {
			.Graph.path: $!path;
			.Graph.Xaxis.type("Logarithmic") if $logx;
			.Graph.Yaxis.type("Logarithmic") if $logy;
			.Graph.Xaxis.scale( min => %!engine<Xmin>.split(/<[\\]>+ <[,]>/)[.No], max => %!engine<Xmax>.split(/<[\\]>+ <[,]>/)[.No], nt => 5 ) if all(%!engine<Xmin Xmax>)>>.defined and .Graph.Xaxis.auto;
			.Graph.Yaxis.scale( :min(%!engine<Ymin>.split(/<[\\]>+ <[,]>/)[.No]), :max(%!engine<Ymax>.split(/<[\\]>+ <[,]>/)[.No]), :nt(5) ) if all(%!engine<Ymin Ymax>)>>.defined and .Graph.Yaxis.auto;
			.Graph.Xaxis.scale( min => .X.min, max => .X.max, nt => 5 , auto => True) if $autox;
			.Graph.Yaxis.scale( :min(.Y.min), :max(.Y.max), :nt(5), auto => True) if $autoy;
		
			if all(!$autox,$logx,.Graph.Xaxis.h<min> <= 0.Num) {	
				.Graph.Xaxis.scale( min => .X.min, max => .X.max, nt => 5 , auto => True); 
	 			note  "===> Attention: you have --logx with Xaxis<min> {.Graph.Xaxis.h<min>}. Setting Xaxis<min>= { .X.min }";
			}
			if all(!$autoy,$logy,.Graph.Yaxis.h<min> <= 0.Num) {	
				.Graph.Yaxis.scale( :min(.Y.min), :max(.Y.max), :nt(5), auto => True);
	 			note  "===> Attention: you have --logx with Yaxis<min> {.Graph.Yaxis.h<min>}. Setting Yaxis<min>= { .Y.min }";
			}	

	    }
	} 
	if $export.Bool { @!blocks.race.map( { .export(path => $!path, :fit($fit),:plot($plot)) }) }
	if $array.Bool  { return @!blocks }
	else { return self }
	
    }
    method a () { @!blocks }
    method arr () { @!blocks }
    
    method functions (Bool :read(:$r), Str :e(:$equation), Bool :and-rtna(:$rtna)){
	%!engine<Function>=$equation if $equation;
	if $r.Bool {
	    my $formula = %!engine<Function>;
	    my $Y = %!engine<Y>;
	    $formula ~~ s/$Y\s*'='\s*//;
	    my @fstrings=$formula.split('\n').head.split(';').head.split('\+');
	    my @colors=<0-white 1-black 2-red 3-green 4-blue 5-yellow 6-brown 7-grey 8-violet 9-cyan>;
	    my @traces=['0-none','1-solid','2-dot','3-dashed','4-long dashes','5-dot dashed','6-dot long dashes','7-dot dot dashed','8-dot dashed dashed'];
	    for (0 ..^ @fstrings.elems) -> $i {
		%!engine{'Cor' ~ $i}   = @colors[( $i mod 8 ) + 2];
		%!engine{'Traco' ~ $i} = @traces[( ($i+1) mod 7 ) + 2];
		my $fillarr = {
		    my @a= $^a.split('\,');
		    @a.push( {@a.tail xx @!blocks.elems-@a.elems}().Slip ).join('\,')
		};
		{<Func Funcx Funcy> <<~>> $i}().map: {
		    if %!engine{$_}.defined { %!engine{$_} = $fillarr(%!engine{$_}) }
		    else { %!engine{$_} = $fillarr( ($_ ~~ /Func\d+/) ?? "" !! "auto") }
		};
#		{<Cor Traco> <<~>> $i}().map: { %!engine{$_} = $fillarr(%!engine{$_}) };

		my $function = @fstrings[$i];
		@!Functions[$i] = Function.new.No(1+$i);
		@!Functions[$i].decode($function,%!engine);
		for @!blocks {
		    .Graph.gph = "fit-curves-{.No+1}";
		    .Graph.Curves.push: %(label      => @!Functions[$i].label.Str.split('\,')[.No],
					  posx       => @!Functions[$i].posx.Str.split('\,')[.No],
					  posy       => @!Functions[$i].posy.Str.split('\,')[.No],
					  color      => @!Functions[$i].color.Str.subst(/\D/,'',:g),
					  linetype   => @!Functions[$i].line.Str.subst(/\D/,'',:g),
					  symbolsize => 1,
 					  errorbars  => "off",
					  No         => $i+1;
					 );
		}
	    }
	    if $rtna { return @!Functions }
	    else { return self }
	}
	else { return @!Functions }
    }

    method code (Bool :w(:write($w)), Bool :c(:compile($c)), Bool :$quiet) {
	my $code = Code.new.path($!path);
	$code.cwrite(%!engine,@!blocks,@!Functions) if $w;
	$code.compile(:quiet($quiet)) if $c;
	%!engine<compile-log> = "$!path/compile.log".IO.slurp;
	self
    }
    
    
    method par-selected () {
	my @a;
	if %!engine<FitType> ~~ /Individual/ {
	    @a = gather {for (0 ..^@!blocks.elems) { take @!par-tables[$_] if @!blocks[$_].Tag.contains(%!engine<SelectedDataSet>) }}
	}
	else {
	    @a = @!par-tables;
	}
	@a.head;
     }
     
     # A resumed individual fit's blocks each start from their own fitted
     # values, the saved par-tables (one table per block, in block order) -
     # the PvalN hold only one block's. Not a parameter a --#name=value
     # override set on this run (overridden-parameters): that value goes to
     # every block, whatever it equals. Nor one whose PvalN is no block's
     # fitted value (to 1e-4, the precision PvalN were written with): it was
     # edited in the file by hand since the fit (the GUI's parameter table
     # writes an edit into every block's par-tables entry too). Nothing
     # without such tables (an older file, a global fit's single table, a
     # selection that changed the blocks). Same as onefite-native fit.go's
     # useSavedBlockValues.
     method !use-saved-block-values($parameters, Int $i) {
	 my $tables = %!engine<par-tables>;
	 return unless $tables ~~ Positional && @!blocks.elems >= 2 && $tables.elems == @!blocks.elems;
	 my @saved;
	 for @$tables -> $t {
	     return unless $t ~~ Positional;
	     my %h;
	     for @$t -> $r {
		 return unless $r ~~ Associative;
		 my $v = try +$r<value>;
		 %h{$r<name>.subst(/\s+/,'',:g)} = $v.Num if $r<name> && $v.defined && $v ~~ Numeric;
	     }
	     @saved.push: %h;
	 }
	 my &close = -> $a, $b { $a == $b || abs($a - $b) <= 1e-4 * max(abs($a), abs($b)) };
	 for $parameters.a -> %p {
	     my $name = %p<name>.subst(/\s+/,'',:g);
	     next if $name (elem) @!overridden-parameters;
	     next unless @saved[$i-1]{$name}:exists;
	     my $cur = try +%p<value>;
	     next unless $cur.defined && $cur ~~ Numeric;
	     next unless @saved.first({ .{$name}:exists && close($cur, .{$name}) });
	     %p<value> = @saved[$i-1]{$name};
	 }
     }

     method parameters (Bool :r(:read($r)),
			Bool :$from-output,
			Bool :$from-log,
			Bool :$to-json,
			Bool :$fix-all
		       ){
				 #	say "Greatings from update parameters form engine" if $from-engine;
				 #	say "Greatings from update parameters form output" if $from-output;
	 			 #	say "Greatings from update parameters form log" if $from-log;

	 $!fit-methods = %!engine<FitMethods> if %!engine<FitMethods>.Bool;
	
	 if %!engine<FitType> ~~ /Individual/ {
	    for (1 .. @!blocks.elems).race -> $i {
			my $parameters;
			if @!blocks[$i-1].parameters.defined { $parameters = @!blocks[$i-1].parameters }
			else { $parameters = OneFit::Engine::Parameters::Parameters.new.path($!path) }

			$parameters.from-engine(self) if none ($from-output.Bool,$from-log.Bool);
			self!use-saved-block-values($parameters, $i) if none ($from-output.Bool,$from-log.Bool);
			$parameters.from-output(file=>"fit$i.out") if $from-output.Bool;
			$parameters.from-log(file=>"fit$i.log") if $from-log.Bool;
			@!par-tables[$i-1]= $parameters;
			@!blocks[$i-1].parameters=$parameters;
			if $fix-all.Bool { $parameters.parfile.write($parameters.a, No => $i, :fix-all, :fit-methods($!fit-methods) ) }
			else {$parameters.parfile.write($parameters.a, No => $i, :fit-methods($!fit-methods) ) }
			# The scalar PvalN take one block's fitted values: with an explicit
			# selection (--selected-dataset, e.g. #2 or #1-#2, which no Tag
			# contains) the first selected block, as the Go port does; else the
			# block whose Tag contains SelectedDataSet.
			my $representative = $!selected-data-override-set
			    ?? $i == 1
			    !! @!blocks[$i-1].Tag.contains(%!engine<SelectedDataSet>);
			self!to-engine($parameters) if any($from-output.Bool,$from-log.Bool) and $representative;
			# defined, not truthy: "0" (a perfect fit) is False
			@!blocks[$i-1].chi2=$parameters.output{"chi2\[1\]"} if $parameters.output{"chi2\[1\]"}.defined;
	    }
	}
	else {
	    my $parameters;
	    if @!blocks.head.parameters.defined { $parameters = @!blocks.head.parameters }
	    else { $parameters = OneFit::Engine::Parameters::Parameters.new.path($!path) }

	    $parameters.from-engine(self) if none ($from-output.Bool,$from-log.Bool);
	    $parameters.from-output(path => $!path) if $from-output.Bool;
	    $parameters.from-log(path => $!path) if $from-log.Bool;

		@!par-tables[0]= $parameters;
		for @!blocks {
			my $params;
			if @!blocks[.No].parameters.defined { $params = @!blocks[.No].parameters }
			else { $params = OneFit::Engine::Parameters::Parameters.new.path($!path) }
	
		    $params.from-engine(self) if none ($from-output.Bool,$from-log.Bool);
	   		$params.from-output(path => $!path) if $from-output.Bool;
	   		$params.from-log(path => $!path) if $from-log.Bool;

			.parameters = $params;
			# defined, not truthy: "0" (a perfect fit) is False
			my $chi2 = $params.output{'chi2[' ~ .No+1 ~ ']'};
			.chi2 = $chi2 if $chi2.defined;
	    }
		
	    if $fix-all.Bool { $parameters.parfile.write( $parameters.a, path => $!path, :fix-all, :fit-methods($!fit-methods) ) }
	    else { $parameters.parfile.write( $parameters.a, path => $!path, :fit-methods($!fit-methods) ) }
	    self!to-engine($parameters) if any($from-output.Bool,$from-log.Bool);
	}
	%!engine<par-tables>=@!par-tables>>.table;
	if $to-json { to-json(@!par-tables>>.table, :sorted-keys) } 
	else { self }
     }

     method stp () {
	 dir($!path, :test(/\.stp/)).race.map({ $_.unlink if $_.IO.f });
	 Stpfile.new.update(self, path => $!path);
	 self
     }

     method agr () {
	dir($!path, :test(/\.agr\-par/)).race.map({ $_.unlink if $_.IO.f });
	#	@!blocks.race>>.map({ .write-agr });
	@!blocks.race>>.write-agr( path => $!path );
	self
     }

	 method hybrid (Bool :$reset = False, Bool :$set = False, Bool :$set-dum = False) {
		my $nblocks = @!blocks.elems;
		if $set-dum {
			# The engine needs two DATA values per block (with one, MIXED and
			# hybrid fits go wrong): a line with a single value - the
			# "# DATA dum = N" a plain data file gets, or one written so - gets
			# a second, 1. Only then: done on every fit and saved, an
			# unconditional " 1" grew the line by one value per refit.
    		%!engine<Dados> = %!engine<Dados>.subst(
        		/ '#' \s* 'DATA' \s* $<T> = [\w+] \s* '=' \s* $<dum> = [\N*] \n /,
        		-> $/ { $<dum>.Str.words.elems < 2 ?? "# DATA {$<T>} = {$<dum>} 1\n" !! ~$/ },
				:g
    		);
			# say %!engine<Dados>;
		}

		if $set && !$reset {
			%!engine<Function-tmp> = %!engine<Function>;
			# say  %!engine<Function>.subst(/\s*$/,'',:g);
			%!engine<Parameters-tmp> = %!engine<Parameters>;
			# say %!engine<Parameters>;
			my @pars = %!engine<Parameters>.split(/\s* ',' \s*/);
			my @new-pars=@pars;
			my $npars = @pars.elems;
			my @hybrid-keys = @pars.pairs.grep({ .value ~~ /_$/ })>>.key;

			# MINUIT's parameter limit: the install record (onefite-c-code's
			# engine.pl writes etc/engine.json and puts d506cm.inc back to its
			# committed value after building), else - an engine installed
			# before engine.pl - the minuit checkout's d506cm.inc. Unknown
			# (neither there): the check is skipped, with a note.
			my $MAX = 0;
			my $rec = "{ ::('OFE-PATH') }/etc/engine.json".IO;
			my $inc = "{ ::('OFE-PATH') }/../minuit/minuit/d506cm.inc".IO;
			if $rec.e and $rec.slurp ~~ / '"max_params"' \s* ':' \s* (\d+) / { $MAX = +$0 }
			elsif $inc.e and $inc.slurp ~~ / 'MNI=' (\d+) / { $MAX = +$0 }
			else { note "===> MINUIT's parameter limit is unknown (no etc/engine.json or minuit/d506cm.inc) - not checked" }

			if $MAX and $MAX < ($nblocks - 1) * @hybrid-keys.elems + $npars {
				say "\n===> The number of fitting parameters exceeds the maximum in your minuit settings: $MAX";
				say "===> Adjust the number of data files in your hybrid fit or reinstall OFE with  MAX=Num --minuit=Num";
				note "\n===> The number of fitting parameters exceeds the maximum in your minuit settings: $MAX";
				note "===> adjust the number of data files in your hybrid fit or reinstall OFE with  MAX=Num --minuit=Num";
				exit($MAX);
			}

			for 0 ..^ ($nblocks-1) -> $i {
				for 0 ..^ @hybrid-keys.elems -> $j {
				    my $k = @hybrid-keys[$j];	
					my $nhybrid = @hybrid-keys.elems;
					my $no = $npars+$i*$nhybrid+$j;
					@new-pars.push: "{$k+2}_{$i+1}";
					%!engine{"Pval$no"} = %!engine{"Pval$k"};
					%!engine{"Pmin$no"} = %!engine{"Pmin$k"};
					%!engine{"Pmax$no"} = %!engine{"Pmax$k"};
					%!engine{"F$no"} = %!engine{"F$k"};
				} 
			}
			# a hybrid name is replaced only as a whole name: D_ not inside AD_ (as
			# onefite-go's hybridSubstitute does - the same identifier characters)
			for 0 ..^ @hybrid-keys.elems -> $i {
			   my $par = @pars[@hybrid-keys[$i]];	
				my $T = %!engine<T>;
				%!engine<Function> = %!engine<Function>.subst(
					/ <!after <[A..Za..z0..9_]>> $par <!before <[A..Za..z0..9_]>> /, '((' ~ 
							$T ~ '_0 == 1)' ~ 
							' ? ' ~ 
							$par ~ 
							' : par[' ~ 
								$npars+1  ~ ' + ((int) ' ~ $T ~ '_0 - 2) * ' ~ 
								@hybrid-keys.elems ~ '+' ~ 
							    $i ~ 
							'])',
						:g
					);
			}
			%!engine<Parameters>= @new-pars.join(',');
			# say @new-pars.join(',');
			# say to-json(%!engine, :sorted-keys);
		}
		if $reset && !$set {
			%!engine<Function> = %!engine<Function-tmp>;
			%!engine<Parameters> = %!engine<Parameters-tmp>;
			my @pars = %!engine<Parameters>.split(/\s* ',' \s*/);
			my $npars = @pars.elems;
			my @hybrid-keys = @pars.pairs.grep({ .value ~~ /_$/ })>>.key;
			for (0 ..^ $nblocks-1) -> $i {
				for 0 ..^ @hybrid-keys.elems -> $j {
					my $no = $npars + $i * @hybrid-keys.elems + $j;
					%!engine{"Pval$no"}:delete;
					%!engine{"Pmin$no"}:delete;
					%!engine{"Pmax$no"}:delete;
					%!engine{"F$no"}:delete;
				} 
			}
			%!engine<Function-tmp>:delete;
			%!engine<Parameters-tmp>:delete;
		}
		self
	 }

     # onefit-user writes some files under fixed names in its working folder
     # - fit-residues-1.res (a one-block run's residues), gnu0.dat/.da_,
     # gfitn.ptr - so per-block runs started together by .race in $!path took
     # each other's: a block's saved residues depended on which run wrote last
     # (identical MIXED runs saved different fit-residues). Each block runs in
     # its own folder, $!path/.blockN, holding links to the fit folder's files
     # (so every relative name the run reads resolves); what the run writes
     # comes back to $!path afterwards, its fit-residues-1.res as
     # fit-residues-N.res.
     my @shared-outputs = <fit-residues-1.res gnu0.dat gnu0.da_ gfitn.ptr>;

     # How many per-block runs go at once: ONEFITE_WORKERS, else the CPUs -
     # the C engine's rule for its MIXED workers. The per-block loops are
     # "race for (...).race(:batch(1), :degree(...))": a plain
     # "for (...).race" iterates serially in 6.d, and .race hands a short
     # list out as one batch of 64, so the blocks ran one after another.
     sub block-degree(--> Int) {
	 # --no-parallel (ONEFITE_NO_PARALLEL) runs one block at a time, whatever
	 # the worker budget - read as the C engine's MIXED workers read it,
	 # atoi(value) != 0
	 return 1 if (%*ENV<ONEFITE_NO_PARALLEL> // '') ~~ /^ \s* (<[+-]>? \d+)/ and +$0 != 0;
	 my $w = (try +(%*ENV<ONEFITE_WORKERS> // 0)) // 0;
	 $w ~~ Numeric && $w >= 1 ?? $w.Int !! ($*KERNEL.cpu-cores max 1)
     }
     # ./onefit-user ARGS <IN >LOG 2>&1, run in DIR without a shell: the fit
     # folder's name comes from the user's file name.  Fails (when sunk) as
     # the shell command did when onefit-user exits non-zero.
     sub run-onefit-user(Str $dir, Str $in, Str $log, *@args) {
	 my $input = open "$dir/$in";
	 my $output = open "$dir/$log", :w;
	 LEAVE { $input.close; $output.close }
	 run './onefit-user', |@args, :cwd($dir), :in($input), :out($output), :err($output)
     }
     method !run-block(Int $i, Str $in, Str $log, *@args) {
	 my $dir = "$!path/.block$i".IO;
	 run 'rm', '-rf', '--', ~$dir;
	 $dir.mkdir;
	 for dir($!path) -> $f {
	     next unless $f.f;
	     next if $f.basename (elem) @shared-outputs or $f.basename.starts-with('fit-residues-');
	     $f.absolute.IO.symlink($dir.add($f.basename).Str);
	 }
	 run-onefit-user(~$dir, $in, $log, |@args);
	 for dir($dir) -> $f {
	     next if $f.l or !$f.f;
	     $f.rename("$!path/" ~ ($f.basename eq 'fit-residues-1.res' ?? "fit-residues-$i.res" !! $f.basename));
	 }
	 run 'rm', '-rf', ~$dir;
     }

     method fit(
		Bool :$hybrid is copy = False,
		Bool :$no-plot,
		Bool :$autox,
		Bool :$autoy,
		Bool :$logx,
		Bool :$logy,
		Bool :$reduced-chi2,
		Bool :$errorbars,
		Str  :$remove-outliers="",
		Bool :$R2 = False,
		Bool :$quiet=False
	       ) {
     # Explicit CLI Global/Individual overrides have already updated FitType.
     # Keep Hybrid in the saved description, and enable expansion on reopen.
     $hybrid = True if (%!engine<FitType> // '') eq 'Hybrid';
     %!engine<FitType> = 'Hybrid' if $hybrid;
	 self.hybrid( :set-dum );

	 dir($!path, :test(/par|\.c|out|agr|agr\-par|log|res|fit/)).race.map({ $_.unlink if $_.IO.f });

	 $*ERR.say("===> read blocks") unless $quiet;
	 self.blocks(:read,
		     :fit,:export,
		     :autox($autox.Bool),
		     :autoy($autoy.Bool),
		     :logx($logx),
		     :logy($logy),
		     :quiet($quiet)
		    );
	 
	 self.hybrid(:set) if $hybrid;
	 
	 $*ERR.say("===> read pars") unless $quiet;
	 self.parameters(:read);
	 
	 $*ERR.say("===> read functions") unless $quiet;
	 self.functions(:read);
	 
	 $*ERR.say("===> write stp") unless $quiet;
	 self.stp;
	 
	 $*ERR.say("===> write code") unless $quiet;
	 self.code(:write,:compile, :quiet($quiet));
	 
	 note "===> fit" unless $quiet;
	 
	 my Bool $MIXED=False;
	 my %last = @!par-tables[0].a.tail;
	 $MIXED = %last<name>.contains("MIXED",:i) && %last<value>.Num > 0;
 
	 my @outliers = $remove-outliers.so && $remove-outliers.chars ?? $remove-outliers.subst(/\s+/,'',:g).split(',') !! (); 
	 my $f = { 
		 my @b = $^a.split(/ '..' | '-' | ':' /); 
		 @b.elems > 1 
		 	?? [+@b.head, +@b.tail - +@b.head +1]  
			!! [+@b[0], 1] 
		};

	 if @outliers.so {
	 	if any(@outliers[0].contains(/ '..' | '-' | ':'/), @outliers.elems > 1) { 
			 @outliers = @outliers.map({ $f($_) }) 
	 	}
	 	else {
			@outliers.head = -@outliers.head.abs;
			# --ro=0 removes nothing: the same fit as without --ro
			@outliers = () if +@outliers.head == 0;
		}
	 }
	 my @pdfs = 'fit-curves-' <<~<< (1 ... @!blocks.elems) >>~>> '.pdf';

     my $npts-removed=0;

	 if $remove-outliers.so && any($MIXED, %!engine<FitType> ~~ /Global|Hybrid/) {
		@outliers=();
		note "===> remove outliers is not yet implemented for mixed and global fits";
	 }
	 # the points to remove are chosen looking at the plots (the second
	 # plot pass below is not gated by --no-plot either)
	 die "--remove-outliers requires visual inspection, thus --plot: it can't be used with --no-plot\n" if @outliers.so && $no-plot;
	 
	 if ($errorbars || @outliers.so || $reduced-chi2) { @!blocks>>.set-errorbars(:on) }

	 if %!engine<FitType> ~~ /Individual/ {
 	 race for (1 .. @!blocks.elems).race(:batch(1), :degree(block-degree())) {
			self!run-block($_, "fit$_.par", "fit$_.log", "-@fitenv$_.stp", "-f", "-pg", "data$_.dat");
		}
		#for (1 .. @!blocks.elems).race {
		#	shell "cd $!path; mv fit-residues-$_.res-tmp fit-residues-$_.res" ;
		#}
		
	    @!blocks.race.map( { .export(:plot) });
	    self.parameters(:read, :from-output, :from-log);
	
	    do {
			self.agr;
		 	for (1 .. @!blocks.elems).race {
				#				$set-data-err($_-1,"$!path/data{$_}.dat") if (@outliers.so || $reduced-chi2);
				#say "a  :\n","$!path/data{$_}.dat".IO.slurp;
				if $MIXED {
					my $chi2 =	(@!blocks>>.chi2).sum;
					my $npts = @!blocks.map(*.fit-npts).sum;
					my $ngfp = @!blocks[0].parameters.free;
					my $ndf = $npts - $ngfp;
					my $nifp = (gather for @!par-tables[0].a { take 1 if $_<name>.contains(/'_'$/) }).sum;
					$ndf = $npts - $nifp*@!blocks.elems - $ngfp;  
					@!blocks[$_-1].set-data-err(chi2 => $chi2, ndf => $ndf) if (@outliers.so || $reduced-chi2);
				}
				else {	
					@!blocks[$_-1].set-data-err() if (@outliers.so || $reduced-chi2);
				}
				#say "b :\n","$!path/data{$_}.dat".IO.slurp;
				self!run-block($_, "fit$_.par", "plot$_.log", "-@fitenv$_.stp", "-nf", "-pg", "-ofit$_.out", "--grbatch=PDF", "data$_.dat");
		 	}
			merge-pdfs(|@pdfs, :cwd($!path));
	    } unless $no-plot.Bool;

		
	   	if @outliers.so {
	 		my $TXT = self!results( :R2($R2), :hybrid($hybrid) );
			$TXT = self!reset-parameters-std( $TXT, :R2($R2), :$hybrid );
			%!engine<fit-results-all> = $TXT; 
		 	my $msg = "fit of all points with \x[03C7]\x[00B2] ~ Num. degrees freedom";
			my $foot = self.chi2-npts-ndf(mixed => $MIXED, :$hybrid, removed-outliers => $npts-removed );
			my $size = max-line-length($TXT);
	 		say qq:to/EOT/;
{'-' x ($size-$msg.chars/2.0).floor} $msg {'-' x ($size-$msg.chars/2.0).ceiling}
{$TXT.subst(/\n$/,'')}
{ '-' x ($size-$foot.chars/2.0).floor } $foot { '-' x ($size-$foot.chars/2.0).ceiling }
EOT

			for @pdfs -> $name {
				"$!path/$name".IO.rename("$!path/{$name}-tmp");
			}
	
			race for (1 .. @!blocks.elems).race(:batch(1), :degree(block-degree())) -> $i {
				@!blocks[$i-1].prune( remove => @outliers );
				self!run-block($i, "fit$i.par", "fit{$i}.log", "-@fitenv$i.stp", "-f", "-pg", "-ofit{$i}.out", "data{$i}ro.dat");
		 	}
			#for (1 .. @!blocks.elems).race {
			#	shell "cd $!path; mv fit-residues-{$_}.res-tmp fit-residues-{$_}.res" ;
			#}
			# every block has its own count (Block.npts-removed); this is the total
			$npts-removed = @!blocks.map(*.npts-removed).sum;
	     	
			@!blocks.race.map( { .export(:plot) });
	     	
			self.parameters(:read, :from-output, :from-log);
	
			do {
		 		self.agr;
				race for (1 .. @!blocks.elems).race(:batch(1), :degree(block-degree())) -> $i {
					@!blocks[$i-1].set-data-err( file => "$!path/data{$i}ro.dat", :removed-outliers );
					self!run-block($i, "fit$i.par", "plot{$i}.log", "-@fitenv$i.stp", "-nf", "-pg", "-ofit{$i}.out", "--grbatch=PDF", "data{$i}ro.dat");
		 		}
				my @pdfsro = @pdfs>>.subst(/\.pdf/,"")  >>~>> 'ro.pdf';
    			for (0 ..^ @pdfsro.elems) -> $i {
					"$!path/@pdfs[$i]".IO.rename("$!path/@pdfsro[$i]");
					"$!path/{@pdfs[$i]}-tmp".IO.rename("$!path/@pdfs[$i]");
				}
				my @pdfs-all = flat @pdfs Z @pdfsro;
				try merge-pdfs(|@pdfs-all, :cwd($!path));
				if $! { say "something went wrong" }
	     	} unless $no-plot.Bool;
		}
	 }
	 else {
	    my @datafiles = (1 ..@!blocks.elems).map({'data' ~ $_ ~ '.dat'});
		run-onefit-user(~$!path, 'fit.par', 'fit.log', '-@fitenv.stp', '-f', '-pg', |@datafiles);
	   	@!blocks.race.map( { .export(:plot) });
	    self.parameters(:read, :from-output, :from-log);
	     
		do {
		 	if $reduced-chi2 {
				my $chi2 =	(@!blocks>>.chi2).sum;
				my $npts = @!blocks.map(*.fit-npts).sum;
				my $ngfp = @!blocks[0].parameters.free;
				my $ndf = $npts - $ngfp;
				@!blocks>>.set-data-err( chi2 => $chi2, ndf => $ndf );
			}
			self.agr;
			run-onefit-user(~$!path, 'fit.par', 'plot.log', '-@fitenv.stp', '-nf', '-pg', '-ofit.out', '--grbatch=PDF', |@datafiles);
			try merge-pdfs(|@pdfs, :cwd($!path));
			if $! { say "something went wrong" }
	     }  unless $no-plot;
	 }
	 my $TXT = self!results( :R2($R2), :hybrid($hybrid) );

	 if $npts-removed > 0 { 
		my @a = $TXT.lines;
		$TXT = @a.head 
			~ "\n" 
			~ @a.tail(*-1).kv.map(-> $i, $line { 
					my @b = $line.split(', ');
					@b[1] -= @!blocks[$i].npts-removed;
					@b.join(', ')
				}).join("\n")
			~ "\n";
		$TXT = self!reset-parameters-std( $TXT, :R2($R2), :$hybrid );

		my $foot = self.chi2-npts-ndf(mixed => $MIXED, :$hybrid, removed-outliers => $npts-removed );
		my @per-block = @!blocks.map(*.npts-removed).unique;
		my $msg = "fit with \x[03C7]\x[00B2] ~ Num. degrees freedom and {@per-block == 1 ?? @per-block[0] !! @!blocks.map(*.npts-removed).join(',')} points/block removed";
		my $size = max-line-length($TXT);
 		say qq:to/EOT/;

{'-' x ($size-$msg.chars/2.0).floor} $msg {'-' x ($size-$msg.chars/2.0).ceiling}
{$TXT.subst(/\n$/,'')}
{'-' x ($size-$foot.chars/2.0).floor} $foot {'-' x ($size-$foot.chars/2.0).ceiling}
EOT
	 }
	 else { 
		if $reduced-chi2 {
			$TXT = self!reset-parameters-std( $TXT, :R2($R2), :$hybrid );
			my $foot = self.chi2-npts-ndf(mixed => $MIXED, :$hybrid, removed-outliers => $npts-removed );
		 	my $msg = "fit with \x[03C7]\x[00B2] ~ Num. degrees freedom";
			my $size = max-line-length($TXT);
 			say qq:to/EOT/;

{'-' x ($size-$msg.chars/2.0).floor} $msg {'-' x ($size-$msg.chars/2.0).ceiling}
{$TXT.subst(/\n$/,'')}
{'-' x ($size-$foot.chars/2.0).floor} $foot {'-' x ($size-$foot.chars/2.0).ceiling}
EOT

# {'-' x (41-$msg.chars/2.0).floor}{'-' x $msg.chars}{'-' x (41-$msg.chars/2.0).ceiling}
		}
		else {
			my $foot = self.chi2-npts-ndf(mixed => $MIXED, :$hybrid, removed-outliers => $npts-removed );
		 	my $msg = "fit results";
			my $size = max-line-length($TXT);
 			say qq:to/EOT/;

{'-' x ($size-$msg.chars/2.0).floor} $msg {'-' x ($size-$msg.chars/2.0).ceiling}
{$TXT.subst(/\n$/,'')}
{'-' x ($size-$foot.chars/2.0).floor} $foot {'-' x ($size-$foot.chars/2.0).ceiling}
EOT
		}		
	 }
	 %!engine<fit-results> = $TXT;
	 %!engine<SimulFitOutput> = self!results( fmt => " ", :R2($R2), :hybrid($hybrid) );
	 my @fit-curves;
	 for (1 .. @!blocks.elems) {
	     @fit-curves.push: "$!path/fit-curves-$_".IO.slurp
	 }
	 %!engine<fit-curves> = @fit-curves;
	 my @fit-residues;
	 for (1 .. @!blocks.elems) {
	     @fit-residues.push: "$!path/fit-residues-$_.res".IO.slurp
	 }
	 %!engine<fit-residues> = @fit-residues;
	 %!engine<fit-status> = collect-fit-status(%!engine, $!path, @!blocks, :mixed($MIXED), :hybrid($hybrid));
	 self.hybrid(:reset) if $hybrid;
	 self
     }

     method plot(Bool :$autox,
		 Bool :$autoy,
		 Bool :$logx,
		 Bool :$logy
		) {
	 dir($!path, :test(/par|\.c|out|agr|agr\-par|log|res|fit/)).race.map({ $_.unlink if $_.IO.f });
	 self.blocks(:read, :fit, :export, :autox($autox.Bool), :autoy($autoy.Bool), :logx($logx), :logy($logy));
	 self.parameters(:read, :fix-all);
	 self.functions(:read);
	 self.stp;
	 self.code(:write,:compile);
	 if %!engine<FitType> ~~ /Individual/ {
		race for (1 .. @!blocks.elems).race(:batch(1), :degree(block-degree())) {
		 	self!run-block($_, "fit$_.par", "fit$_.log", "-@fitenv$_.stp", "-f", "-pg", "data$_.dat");
		}
		# for (1 .. @!blocks.elems).race {
		# shell "cd $!path; mv fit-residues-$_.res-tmp fit-residues-$_.res" ;
		# }
	    
	   	@!blocks.race.map( { .export(:plot) });
	    self.parameters(:read, :from-output, :from-log);
	    self.agr;
		race for (1 .. @!blocks.elems).race(:batch(1), :degree(block-degree())) {
			self!run-block($_, "fit$_.par", "plot$_.log", "-@fitenv$_.stp", "-nf", "-pg", "-ofit$_.out", "--grbatch=PDF", "data$_.dat");
		}
	 }
	 else {
	    my @datafiles = (1 ..@!blocks.elems).map({'data' ~ $_ ~ '.dat'});
    	run-onefit-user(~$!path, 'fit.par', 'fit.log', '-@fitenv.stp', '-f', '-pg', |@datafiles);
	    @!blocks.race.map( { .export(:plot) });
	     	     self.parameters(:read, :from-output);
	    self.agr;
    	run-onefit-user(~$!path, 'fit.par', 'plot.log', '-@fitenv.stp', '-nf', '-pg', '-ofit.out', '--grbatch=PDF', |@datafiles);

	 }
	 self
     }

    method !to-engine($parameters) {
		for (0 ..^ $parameters.a) { %!engine{"Pval$_"} = $parameters.a[$_]<value>.Str   }
		self
    }

    method !results ( :$fmt = ', ',  :$R2 = False, :$hybrid = False) {
		self!adjust-parameters( :clean ) if $hybrid;
		# MIXED: the fit's last parameter is named MIXED with a value above 0 -
		# read from the fit's own parameters (as the Go engine does), not
		# from @!par-tables[0], which a MIXED pass below replaces with block
		# 1's values (MIXED 0 there): a second call - the SimulFitOutput
		# saved in the fit file - then took the fit for a plain global one
		# and wrote one parameter set for every block
		my @names = (%!engine<Parameters> // '').split(',')>>.trim.grep(*.chars);
		my Bool $MIXED = so @names && @names.tail.contains("MIXED", :i)
			&& ((try +(%!engine{"Pval{ @names.end }"} // 0)) // 0) > 0;
		$MIXED = False if $MIXED && $hybrid;
		#		say %last<name value>;
	 	my @fields = ("# TAG");
	 	@fields.push: "Npts";
		@fields.push: "R\x[B2]" if $R2;
	 	@fields.push: "chi2";
	 	my @a = ("%!engine<T>_" <<~<< ( (0 ..^ @!blocks[0].T.words.elems) >>+>> 1 ) );
	 	@fields.push: @a.Slip;
	 	for @!par-tables.head.a { @fields.push: ( .<name>, "\x0B1" ~ "err" ).Slip }
	 	my $TXT = @fields.join($fmt) ~ "\n";
		my @global-par-table;
	   	for @!par-tables[0].a { my %h = $_; @global-par-table.push: %h }

		#if $MIXED {
			# 	my @line-fields;
			#@line-fields.push: "global";
			#@line-fields.push: @!blocks.map({ .X.elems }).sum;
			#@line-fields.push: @!blocks[0].chi2;
			#@line-fields.push: @!blocks[0].T.words.join($fmt);
			#for @!par-tables[0].a {
				#	.<err>="-" unless .<err>.defined;
				#if so .<err> ~~ /fixed|constant/ { @line-fields.push: (.<value>, "{ .<err> }").Slip }
				#else { @line-fields.push: .<value err>.Slip  }
			#}
			#$TXT ~= @line-fields.join($fmt) ~ "\n";
		#}
	 	for @!blocks {
	     	my @line-fields;
	     	my $i = any(%!engine<FitType> ~~ /Individual/, $MIXED, $hybrid) ?? .No !! 0;
	     	@line-fields.push: .Tag;
	     	@line-fields.push: .fit-npts;
			@line-fields.push: .correlation-coefficient.fmt('%.4f') if $R2;
	     	# exactly as fit.out wrote it ("6.45987e-08", "0.0345875" - a Rat
	     	# printed itself with a digit too few: "0.034588"), as onefite-go;
	     	# a block without one, as before
	     	@line-fields.push: .chi2 ~~ Str ?? .chi2.Str !! .chi2.defined ?? exact-decimal-str(exact-decimal(.chi2)) !! .chi2;
	     	@line-fields.push: .T.words.join($fmt);
	     	if "$!path/fit{.No+1}.log".IO.e and $MIXED {
		 		.parameters.from-output(file => "fit{ .No+1 }.out");
		 		.parameters.from-log(file => "fit{ .No+1 }.log");
#		 @!par-tables[$i] = .parameters;
		 		@!par-tables[.No] = .parameters;
				for @!par-tables[.No].a.kv -> $i, $v {
					if $v.<name> !~~ / 'MIXED' | '_' $/ {
						$v.<err> = @global-par-table[$i]<err>;
					}
				}
		
				#		say .No;
				#say @!par-tables[.No].table;
	     	}
	     	
			for @!par-tables[$i].a {
		 		.<err>="-" unless .<err>.defined;
		 		if so .<err> ~~ /fixed|constant/ { @line-fields.push: (.<value>, "{ .<err> }").Slip }
		 		else { @line-fields.push: .<value err>.Slip  }
	     	}
	     	$TXT ~= @line-fields.join($fmt) ~ "\n";
			#say "inside cicle";
			#say $TXT;
	 	}
		#		say @!par-tables>>.table;
		%!engine<par-tables> = @!par-tables>>.table;
		# say %!engine<par-tables>;
	 	return $TXT;
    }

	method !reset-parameters-std ( $txt, :$R2 = False, :$hybrid = False ) {
		my $chi2 =	(@!blocks>>.chi2).sum;
		my $npts = @!blocks.map(*.fit-npts).sum;
		my $off-set = $R2 ?? 1 !! 0; # positions change because option R2 is set

		my @a = $txt.lines;
		my Bool $MIXED=False;
		my %last = @!par-tables[0].a.tail;
		$MIXED = %last<name>.contains("MIXED",:i) && %last<value>.Num > 0;

		# an individual fit's lines use their own block's ndf, below
		my $ndf = $npts - self!nfps(mixed => $MIXED, :$hybrid);

		my $TXT = @a.head 
				~ 	"\n" 
				~ 	@a.tail(*-1).kv.map( -> $i, $v { 
						my @b = $v.split(', ');
						if %!engine<FitType> ~~ /Individual/ {
							$ndf = @b[1] - @!blocks[$i].parameters.free; 
							$chi2= @b[2+$off-set];
						}
						# no degrees of freedom (Npts <= free), or a perfect fit (chi2
						# 0): the fit stands, but its residuals give no error scale
						if $ndf <= 0 || parse-number($chi2) == 0 {
							note "     onefite warning: block {@b[0]}: reduced \x[03C7]\x[00B2] rescaling is undefined ({$ndf <= 0 ?? "ndf = $ndf" !! "\x[03C7]\x[00B2] = 0"}), its parameter errors are not rescaled";
							$v
						}
						else {
							@b[2+$off-set] = (parse-number(@b[2+$off-set])/($chi2/$ndf)).Num.fmt("%.6g");
							for @a.head.split(', ').pairs.grep(/ \x[0B1] 'err'/).map({ .keys.Slip }) {
								@b[$_] = @b[$_].contains(/'constant' | 'fixed'/) ?? @b[$_] !! (parse-number(@b[$_]) * sqrt($chi2/$ndf)).fmt("%.6g");
							}
							@b.join(', ')
						}
					}).join("\n")
				~ 	"\n";
		$TXT;
	 }
	 
	 method chi2-npts-ndf (:$mixed = False, :$hybrid = False, :$removed-outliers=0) {
		my $chi2 = exact-decimal-str( [+] (FatRat.new(0, 1), |@!blocks.map({ exact-decimal(.chi2) })) );
		my $npts = @!blocks.map(*.fit-npts).sum - $removed-outliers;
		my $nfps = self!nfps(:$mixed, :$hybrid);
		return "tchi2 = $chi2, tnpts = $npts, nfps = $nfps"
	}

	# The parameters fitted, all blocks together (tchi2 and tnpts are totals
	# too): a global fit's free ones; an individual fit's free ones of every
	# block; a --hybrid fit's free shared ones plus every block's free name_
	# ones (its own copies); a MIXED fit's free ones plus its name_ ones in
	# every block - the C engine fits them per block, though their tables
	# mark them fixed.
	method !nfps (:$mixed = False, :$hybrid = False) {
		my $ngfp = @!blocks[0].parameters.free;
		if $hybrid {
			return +@!blocks[0].parameters.a.grep({ .<free> && !.<name>.ends-with('_') })
				+ @!blocks.map({ +.parameters.a.grep({ .<free> && .<name>.ends-with('_') }) }).sum;
		}
		if $mixed {
			return $ngfp + @!blocks.elems * @!par-tables[0].a.grep({ .<name>.ends-with('_') }).elems;
		}
		return [+] @!blocks.map({ .parameters.free }) if %!engine<FitType> ~~ /Individual/;
		$ngfp
	}

	method !adjust-parameters ( Bool :$clean = False ) {
    	my $n-main-pars = %!engine<Parameters>.split(/\s* ',' \s*/).elems;
    	my @pars = %!engine<Parameters-tmp>.split(/\s* ',' \s*/);
    	my $npars = @pars.elems;
    	my @hybrid-keys = @pars.pairs.grep({ .value ~~ /_$/ })>>.key;

       	if $clean { @!blocks.head.parameters.a( @!blocks.head.parameters.a.head($npars) ); }
    	for 1 ..^ @!blocks.elems -> $b {
        	my @arr = @!blocks[$b].parameters.a;
        	if @arr.elems >= $n-main-pars {
				for @hybrid-keys.kv -> $i, $key {
            		my $src = $npars + ($b - 1) * @hybrid-keys.elems + $i;

					#		say $key, " " , $src, " ", @arr[$key], " " , @arr[$src];
            		my $name = @arr[$key]<name>;

            		@arr[$key] = @arr[$src].clone;
            		@arr[$key]<name> = $name;
					# say @arr[$key];
        		}
				# say @arr;
        		@!blocks[$b].parameters.a( $clean ?? @arr.head($npars) !! @arr );
			}
    	}
		for 0 ..^@!blocks { @!par-tables[$_]=@!blocks[$_].parameters }
    	self
	}

	sub max-line-length ($TXT) {
		my $size = $TXT.lines>>.chars.max;
   		$size = 40 if $size < 40;
		$size =  $size %% 2 ?? $size/2  !! ($size+1)/2;  
	}
	
	sub parse-number($value) {
    	$value.Str.trim.subst(/ '.' $ /, '').Numeric
	}
}
