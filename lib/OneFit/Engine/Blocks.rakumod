unit module OneFit::Engine::Blocks;

use OneFit::Engine::Graphs;
use OneFit::Engine::Titles;
use OneFit::Engine::Axes;
use OneFit::Engine::Agrs;
use OneFit::Condition;


# a kept row of an outlier refit: X, Y and its own error (any further words
# as they are), so the refit weights it as the first fit did and only a
# common chi2 ~ ndf factor scales the errors; no error column: 1, the first
# fit's weight (both engines wrote 1 for every row before, turning e.g. 10%
# errors into one constant error)
sub keep-row-error(Str $row --> Str) {
	my @a = $row.words;
	@a.push('') while @a.elems < 2;
	@a.push(1) if @a.elems == 2;
	@a.join(' ')
}

# A logarithmic axis cannot show zero or negative values (an x = 0
# measurement, say): it is scaled to the positive values, so the rest of
# the data is still drawn. With no positive value, the plain range.
# OFE-Go's axisDataRange is the twin.
sub axis-data-range (@v, $axis) is export {
	my @pos = $axis.type.defined && $axis.type.lc.starts-with('log') ?? @v.grep(* > 0) !! ();
	@pos ?? (@pos.min, @pos.max) !! (@v.min, @v.max)
}

# Not "Block": Rakupp 5.12 lets an exported class shadow the core type of
# that name in other modules (Cro's `~~ Block` then fails).
class DataBlock is export {
    has $!No=0;
    has $!T;
    has $!Tag;
    has @!Data;
    has $!Graph;
    has @!Export-data;
    # the rows the fit uses (its --fit-if selection), counted at the :fit
    # export: the plot export after the fit replaces @!Export-data
    has $!fit-npts;
    # the fit rows prune removed (--remove-outliers), 0 before it runs
    has $!npts-removed = 0;
    has @!Export-data-removed-outliers;
    has $.parameters is rw;
    has @!X;
    has @!Y;
    has @!E;
    has $!pstep=1;
    has $!pcond=1; # must return .Bool = True by default
    has $!pcondition;
    has $!fstep=1;
    has $!fcond=1; # must return .Bool = True by default
    has $!fcondition;
    has $!path = '.';
    has $.chi2 is rw;
    
    method path ($folder) { $!path = $folder; self }

    # A block's "# KEYWORD if CONDITION[,STEP]" line as (condition, step),
    # or Nil (with a warning unless quiet) when it is malformed
    method !condition-line (Str $line, Str $keyword, Bool :$quiet --> List) {
		my $raw = $line ~~ /'#' <ws> $keyword <ws> if $<r>=(.*)/ ?? ~$<r> !! '';
		my $parts = try split-condition($raw);
		return $parts if $parts.defined;
		note "     onefite warning: ignoring \"{ $line.trim }\": { $!.message }" unless $quiet;
		Nil
    }
    
    method read (Str $txt,
		 Bool :$fit,
		 Bool :$plot,
		 Bool :q(:$quiet),
		 :xg(:$xgrid),
		 :yg(:$ygrid),
		 :eb(:$errorbars),
		 :ssz(:$symbolsize)
		){
	$!Graph = Graph.new.path($!path);
	$!Graph.Curves.push: %( label      => "",
				posx       => 0,
				posy       => 0,
				color      => 1,
				linetype   => 0,
				symbolsize => ($symbolsize.defined) ?? $symbolsize !! 1,
				errorbars  => ($errorbars.defined) ?? $errorbars !! "off",
				No         => 0
			     );

	for $txt.lines -> $line {
	    if $line.contains("DATA") { 
			$!T = ($line.split("=")[1] // '').subst(/^\s*/,""); 
		}
	    elsif $line.contains("TAG") { 
			$!Tag = ($line.split("=")[1] // '').subst(/^\s*/,""); 
		}
	    elsif $line.contains("TITLE") {
			$!Graph.Title.read($line);
			<title posx posy>.map({ $!Graph.Curves[0]{$_}=$!Graph.Title.h{$_} });
	    }
	    elsif $line.contains("XAXIS") {
			$!Graph.Xaxis.read($line).auto(False);
			$!Graph.Xaxis.grid: set => ($xgrid.defined) ?? "on" !! "off" 
	    }
	    elsif $line.contains("YAXIS") {
			$!Graph.Yaxis.read($line).auto(False);
			$!Graph.Yaxis.grid: set => ($ygrid.defined) ?? "on" !! "off" 
	    }
	    elsif $line.contains(/fit <ws> if/) {
			# "# fit if CONDITION[,STEP]" (OneFit::Condition's
			# split-condition: the step defaults to 1); a malformed one is
			# ignored with a warning, every row kept
			with self!condition-line($line, 'fit', :$quiet) -> ($c, $s) {
				$!fstep = $s;
				$!fcond = $c;
				$!fcondition = compile-condition($c);
			}
	    }
	    elsif $line.contains(/plot <ws> if/) {
			with self!condition-line($line, 'plot', :$quiet) -> ($c, $s) {
				$!pstep = $s;
				$!pcond = $c;
				$!pcondition = compile-condition($c);
			}
	    }
	    else {
			if $line {
				#				if $line ~~ /^ \s* '#'/ or $line.words.elems < 2 {
				if 
					$line.words.elems < 2 
					|| 
					$line.words.map({ 
						so $_ !~~ /^ <[+-]>?  [ \d+ [ '.' \d*]?  | '.' \d+ ] [ <[eEr]> <[+-]>? \d+ ]? $/ 
					}).any.so 
					{
					note "     onefite warning: ignoring non-conform line: $line" unless $quiet
		    	}
		    	else { 
					@!Data.push: $line 
				}

			}
	    }
	}
	@!Data = @!Data.map({ .words } ).sort({ +$^a[0] <=> +$^b[0] }).map({ .join(" ") });
	#	@!Data>>.say;
	self.select(:fit($fit),:plot($plot));
	self.XYE;
	self
    }
	multi method set-errorbars(Bool :$on) { self.Graph.Curves[0]<errorbars> = "on" }
	
	multi method set-errorbars(Bool :$off) { self.Graph.Curves[0]<errorbars> = "off" }
    
	multi method No () { $!No }
    
	multi method No ($no) { $!No=$no; self }
    
	method Tag () { $!Tag }
    
	method Data () { @!Data }
    
	method Export-data () { @!Export-data }

	# Npts of the fit: the rows MINUIT fitted (all of them without fit if)
	method fit-npts () { $!fit-npts // @!Data.elems }

	# the fit rows --remove-outliers took out of this block (prune)
	method npts-removed () { $!npts-removed }
	
	method Export-data-removed-outliers () { @!Export-data-removed-outliers }
    
	multi method T () { $!T }
	
	multi method T ($str) { $!T = $str }
    
	method export ( :$path, Bool :$fit, Bool :$plot ) {
		$!path = $path if $path.defined;
		self.select(:fit($fit), :plot($plot));
		if $fit { $!fit-npts = @!Export-data.elems; $!npts-removed = 0 }
		{ "$!path/data" ~ $!No+1 ~ ".dat" }().IO.spurt: {($!T.words.elems>1) ?? $!No+1 !! $!T.words[0]}() ~ "\n" ~ @!Export-data.join("\n") ~ "\n";
#	{ "$!path/data" ~ $!No+1 ~ ".dat" }().IO.spurt: $!No+1 ~ "\n" ~ @!Export-data.join("\n") ~ "\n";
		self
    }
   	
	method prune( :@remove ) {
		# positions in a block with conditions: prune-selected; -N ranks the
		# residues of the fitted rows, which are the fit rows anyway
		return $!npts-removed = self.prune-selected(:@remove) if @remove.head.Num >= 0 && self.has-condition;
		my $npts-removed=0;
		my @dataro;
		if @remove.head.Num < 0 {
			$npts-removed = +@remove.head.Num.abs;
			# each residue row with its own error, from the fitted rows it
			# came from (the residues file has none): the refit weights the
			# kept points as the first fit did
			my @res = "$!path/fit-residues-{$!No+1}.res".IO.lines.grep(/^<![#]>/).grep(*.words.elems >= 2);
			my @errs = self!residue-errors(@res);
			my @pruned-data = (^@res).map(-> $k {
					my @a = @res[$k].words;
					(@a[0], @a[1], @errs[$k], @a.tail.Numeric.abs).join(' ')
				})
				.sort: *.words.tail.Numeric;
#			my $head = "$!path/data{$!No+1}.dat".IO.lines.head;
			my $head = 	($!T.words.elems>1) ?? ($!No+1).Str !! $!T.words[0]; 
			my $body = 	@pruned-data
							.head(* + @remove.head)
							.map({ .words.head(3).join(' ') })
							.sort( *.words.head.Numeric ).join("\n");
			"$!path/data{$!No+1}ro.dat".IO.spurt: $head ~ "\n" ~ $body;
			@dataro = $body.lines;
		}
		else {
			my @pruned-data="$!path/data{$!No+1}.dat".IO.lines;
			$npts-removed = 0;
			for @remove {
				@pruned-data.splice( +.head - $npts-removed, +.tail ).join("\n");
				$npts-removed +=  +.tail;
	 		}
			#			say @pruned-data.join("\n");
			my $head = @pruned-data.head; 
			my $body = @pruned-data.tail(*-1).map({ keep-row-error($_) }).join("\n");
			"$!path/data{$!No+1}ro.dat".IO.spurt: $head ~ "\n" ~ $body; 		
			@dataro = $body.lines;
		}
		@!Export-data-removed-outliers = @dataro;
		# an Int: set-data-err's chi2/ndf must stay an exact Rat division
		$!npts-removed = $npts-removed.Int;
	}

	# prune's positions (--remove-outliers=2, 1..3, ...) for a block whose fit
	# if or plot if leaves rows out (prune keeps its own code for every other
	# block, and for -N): the positions still refer to the plotted rows, but
	# the re-fit takes the FIT rows less the removed ones, so a row fit if
	# left out never comes back, and the count returned is of removed rows
	# the fit used. OFE-Go's Block::prune_selected does the same.
	# the error of each residue row: the fitted rows, in the order fitted -
	# the residues' order, so row k is residue k when the counts agree;
	# otherwise each residue takes the first unused fitted row with the same
	# X and Y (to the residues' 6 significant digits); none: 1
	method !residue-errors(@res) {
		my @fit = self.selection(:fit).map({ @!Data[$_] });
		my &err = { .words[2] // 1 };
		return @fit.map(&err) if @fit.elems == @res.elems;
		my &close = -> $a, $b { abs($a - $b) <= 5e-6 * max(abs($a), abs($b), 1e-300) };
		my @used = False xx @fit.elems;
		@res.map(-> $r {
			my ($x, $y) = $r.words[0,1]>>.Numeric;
			my $e = 1;
			for ^@fit -> $i {
				next if @used[$i];
				my @w = @fit[$i].words;
				next unless @w.elems >= 2 && close($x, +@w[0]) && close($y, +@w[1]);
				@used[$i] = True; $e = @w[2] // 1; last;
			}
			$e
		});
	}

	method prune-selected( :@remove ) {
		my @fit = self.selection(:fit);
		my @plot = self.selection(:plot);
		# prune's own splicing, over the plotted rows' indices
		my @slots = (Any, |@plot);
		my $spliced = 0;
		for @remove {
			@slots.splice( +.head - $spliced, +.tail ) if +.head - $spliced < @slots.elems;
			$spliced += +.tail;
		}
		my %left = @slots.grep(*.defined).map(* => True);
		my %removed = @plot.grep({ !%left{$_} }).map(* => True);
		my @dataro = @fit.grep({ !%removed{$_} }).map(-> $i { keep-row-error(@!Data[$i]) });
		my $head = "$!path/data{$!No+1}.dat".IO.lines.head;
		"$!path/data{$!No+1}ro.dat".IO.spurt: $head ~ "\n" ~ @dataro.join("\n");
		@!Export-data-removed-outliers = @dataro;
		@fit.grep({ %removed{$_} }).elems;
	}

	method set-data-err (
			:$chi2 = $.chi2, 
			:$ndf = self.fit-npts - $!npts-removed - self.parameters.free,
			:$file = "$!path/data{$!No+1}.dat",
		Bool :ro(:$removed-outliers) = False 
	) {
		my @data = $removed-outliers ?? @!Export-data-removed-outliers !! @!Export-data;
		# ndf = Npts - free parameters (Npts: the fit rows less the removed
		# outliers); with none left, or a perfect fit (chi2 0), there is no
		# error scale to rescale by
		if $ndf <= 0 {
			note "     onefite warning: block {$!No+1}: no degrees of freedom left (ndf = $ndf), its plotted errors are not rescaled";
		}
		elsif $chi2 == 0 {
			note "     onefite warning: block {$!No+1}: a perfect fit (\x[03C7]\x[00B2] = 0), its plotted errors are not rescaled";
		}
		else {
			@data = @data.map({ 
				my @a = .words.head(3); 
				@a[2] *= sqrt( $chi2 / $ndf ); 
				@a.join(' '); 
			});
		}
		
		my $body = @data.join("\n");
		my $head = ($!T.words.elems>1) ?? ($!No+1).Str !! $!T.words[0];
		$file.IO.spurt: $head ~ "\n" ~ $body;	
		self;
	}

	method Graph () { $!Graph }

    method select (Bool :$fit, Bool :$plot) {
	@!Export-data = @!Data[self.selection(:$fit, :$plot)];
	self
    }

    # the indices into @!Data of the rows select exports (every row without
    # a condition): prune maps the plotted rows back to @!Data with them
    method selection (Bool :$fit, Bool :$plot) {
	if ($fit and $!fcond.Bool) or ($plot and $!pcond.Bool) {
	    my $condition = $fit ?? $!fcondition !! $!pcondition;
	    my @selection = gather {
		my $i=0;
		repeat while $i < @!Data.elems {
		    my @columns = @!Data[$i].words;
		    take $i if !$condition.defined || $condition.evaluate(
			c1 => @columns[0],
			c2 => @columns[1],
			c3 => @columns[2],
		    );
		    $i += ($fit and $!fcond.Bool) ?? $!fstep !! $!pstep;
		}
	    }
	    return @selection;
	}
	(^@!Data.elems).List
    }

    # whether a fit if or plot if leaves rows out ($!fcond and $!pcond
    # default to 1, so their text can't say): prune-selected is for those
    method has-condition () {
	so self.selection(:fit).elems != @!Data.elems || self.selection(:plot).elems != @!Data.elems
    }
    
    method XYE () {
	# assuming:
	# x y ey ex
	# or
	# x y ey
	@!X=();
	@!Y=();
	@!E=();
	my $ex=0;
	my @a;
	for @!Data.hyper {
	    @a.push: .words
	}
#	say @a.join("\n");
#	@a= @a.sort: { +$^a[2] <=> +$^b[2] };
#	say @a.join("\n");
#	@a=@a.sort: { +$^a[1] <=> +$^b[1] };
#	say @a.join("\n");
	for @!Data.hyper {
	    my @arr = $_.words;
	    @!X.push: +@arr[0];   # the + is to make sure X will get numnbers
	    @!Y.push: +@arr[1];   # the + is to make sure Y will get numnbers
	    if @arr[3].defined { $ex = @arr[3]; @!E.push: @arr[2..3].join(" ") }
	    else {
		@arr[2].defined ?? @!E.push: "@arr[2] 0.0" !! @!E.push: "1.0 0.0"
	    }
	}
	self.E(:ex-to-ey) if ($ex>=0 or any(@!E>>.contains('%')));
	self
    }
    method X () { @!X }
    method Y () { @!Y }
    
    method E (:$ex, :$ey, Bool :$ex-to-ey) {
	if none($ex,$ey,$ex-to-ey) { return @!E }
	my @Ex;
	for (0..^ @!E.elems).hyper {
	    my @a = @!E[$_].split(" ");
	    @a.push(0.0) unless @a[1].defined; 
	    try {
	    	@Ex.push: { $ex.defined ?? +$ex !! +@a[1]}() ;
		CATCH {
			default {
				say "error reading Ex: Ex set to 1.0";
				@Ex.push(1.0);
			}
		}
	    }
	    try {
		my $i = $_;
	    	@!E[$i]= +@a[0];
		CATCH {
			default {
				say "error setting E to \"{@a[0]}\": E set to 1.0";
	    			@!E[$i]= +1.0;
			}
		}
	    }
	}	
	if $ey.defined {
	    if $ey.contains("%") {
		for (0..^ @!E.elems) { @!E[$_] = +$ey.subst("%","")*@!Y[$_]/100 }
	    }
	    else {
		@!E = (@!E <<*>> 0) <<+>> $ey
	    }
	}
	if (@!X.elems > 4 and any(@Ex) > 0) {
	    my @Ee;
	    my @h;
	    for 0 ..^ @!X.elems -> $i {
		if $i < 2 {
		    @h = (@!X[$i+3]-@!X[$i+2],@!X[$i+2]-@!X[$i+1],@!X[$i+1]-@!X[$i]);
		    @Ee[$i] = abs(2.0/6.0*(@!Y[$i+3]-@!Y[$i+2])/@h[0]
				  -7.0/6.0*(@!Y[$i+2]-@!Y[$i+1])/@h[1]
				  +11.0/6.0*(@!Y[$i+1]-@!Y[$i])/@h[2]);
		}
		elsif $i > @!X.elems-3 {
		    @h = (@!X[$i-2]-@!X[$i-3],@!X[$i-1]-@!X[$i-2],@!X[$i]-@!X[$i-1]);
		    @Ee[$i] = abs(  -2.0/6.0*(@!Y[$i-3]-@!Y[$i-2])/@h[0]
				    +7.0/6.0*(@!Y[$i-2]-@!Y[$i-1])/@h[1]
				    -11.0/6.0*(@!Y[$i-1]-@!Y[$i])/@h[2]);
		}
		else {
		    @h = (@!X[$i+2]-@!X[$i-2],@!X[$i+1]-@!X[$i-1]);
		    @Ee[$i] = abs(  -1.0/3.0*(@!Y[$i+2]-@!Y[$i-2])/@h[0]
				    +4.0/3.0*(@!Y[$i+1]-@!Y[$i-1])/@h[1]);
		}
	    }
	    @!E = @!E <<+>> (@Ee <<*>> @Ex); 
	}
	for (0..^@!Data.elems).hyper -> $b {
#	    for (0 ..^ @!X.elems) -> $i { @!Data[$b] = "@!X[$i] @!Y[$i] @!E[$i]" }
#       @!Data[$b]=([Z] @!X,@!Y,@!E)[$b;*].join: " "  there was a precison bug caused by this (Claude found it)
		my @orig-xy = @!Data[$b].words[0,1];
		# the error as a Num: +"0.0825344" is a Rat, 51584/625000, which
		# prints with as many decimals as its denominator has digits -
		# "0.082534" - so some errors lost a digit on the way to the fit
  		@!Data[$b]=(@orig-xy, @!E[$b].Num).join: " "	
	}
#	@!Data>>.say;
	self;
    }
    
	
	# Engine.blocks' per-block axis handling, shared with inverse-laplace,
	# whose plots follow the same axes as a fit of the same blocks. Xmin ..
	# Ymax are this block's own entries of the engine's lists (Nil when the
	# engine has none); @x/@y are the plotted points (the block's own).
	method scale-axes (:$Xmin, :$Xmax, :$Ymin, :$Ymax, Bool :$logx, Bool :$logy,
	                   Bool :$autox, Bool :$autoy, :@x = @!X, :@y = @!Y) {
		$!Graph.Xaxis.type("Logarithmic") if $logx;
		$!Graph.Yaxis.type("Logarithmic") if $logy;
		$!Graph.Xaxis.scale( min => $Xmin, max => $Xmax, nt => 5 ) if $Xmin.defined && $Xmax.defined && $!Graph.Xaxis.auto;
		$!Graph.Yaxis.scale( :min($Ymin), :max($Ymax), :nt(5) ) if $Ymin.defined && $Ymax.defined && $!Graph.Yaxis.auto;
		my ($xlo, $xhi) = axis-data-range(@x, $!Graph.Xaxis);
		my ($ylo, $yhi) = axis-data-range(@y, $!Graph.Yaxis);
		$!Graph.Xaxis.scale( min => $xlo, max => $xhi, nt => 5 , auto => True) if $autox;
		$!Graph.Yaxis.scale( :min($ylo), :max($yhi), :nt(5), auto => True) if $autoy;

		if all(!$autox,$logx,$!Graph.Xaxis.h<min> <= 0.Num) {
			$!Graph.Xaxis.scale( min => $xlo, max => $xhi, nt => 5 , auto => True);
			note  "===> Attention: you have --logx with Xaxis<min> {$!Graph.Xaxis.h<min>}. Setting Xaxis<min>= { $xlo }";
		}
		if all(!$autoy,$logy,$!Graph.Yaxis.h<min> <= 0.Num) {
			$!Graph.Yaxis.scale( :min($ylo), :max($yhi), :nt(5), auto => True);
			note  "===> Attention: you have --logx with Yaxis<min> {$!Graph.Yaxis.h<min>}. Setting Yaxis<min>= { $ylo }";
		}
		self
	}

	method write-agr (:$path) {
		$!path = $path if $path.defined;
		my $agr = OneFit::Engine::Agrs::template.new;
		$!Graph.rminf.autoposxy($agr);
		my $TXT = $agr.head(
	    	$!Graph.Title.h<title>,
	    	$!Graph.Title.h<posx>,
	    	$!Graph.Title.h<posy>,
	    	$!Tag,
	    	$!Graph.Curves[0]<symbolsize>
		);

		for $!Graph.Curves -> %label {
	    	$TXT ~= $agr.string(%label<label>,%label<color>,%label<posx>,%label<posy>);
		}
		$TXT ~= $agr.setgraph($!Graph.Xaxis,$!Graph.Yaxis);
		$TXT ~= $agr.dataset(0,
			     :type<xydy>,
			     :symbol,
			     symbolsize => $!Graph.Curves[0]<symbolsize>,
			     errorbars => $!Graph.Curves[0]<errorbars>
			    );
		for (1 ..^ $!Graph.Curves.elems)  {
		    $TXT ~= $agr.dataset($_,
					 :l,
					 lt => $!Graph.Curves[$_]<linetype>,
					 c  => $!Graph.Curves[$_]<color>
					);
		}
		$TXT ~= $agr.dataset($!Graph.Curves.elems,:l);
	    
		{ "$!path/fit" ~ $!No+1 ~ ".agr-par" }().IO.spurt: $TXT;
		self
    }

	method correlation-coefficient () {
		my @lines = "$!path/fit-residues-{$!No+1}.res".IO.lines(:close);
		my @ye;
		my @yt;
		my @yes;
		my @yts;
		for @lines[1..*] { 
			my @words = .words;
			@ye.push: @words[1];
			@yt.push: @words[2];
		}
		my $yea = @ye.sum/@ye.elems;
		my $yta = @yt.sum/@yt.elems;

		for (0 ..^ @ye.elems) -> $i { 
			@yes.push:  @ye[$i]-$yea;
			@yts.push:  @yt[$i]-$yta;
		}
		my $r = (@yes Z* @yts).sum / sqrt( @yes.map({ $_** 2 }).sum * @yts.map({ $_ ** 2 }).sum );
		# this is the Pearson correlation
		my $R2 = $r ** 2
		# this is the quality coefficient
	}

}
