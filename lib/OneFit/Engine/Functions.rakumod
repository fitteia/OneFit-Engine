unit module OneFit::Engine::Functions;

use OneFit::Path;

use OneFit::Engine::CodeC;

# C expression tokens. Numbers, string literals, and comments are consumed
# whole so their contents cannot be mistaken for variable names.
my regex identifier { [ '_' | <:L> ] \w* }
my regex comment { '/*' .*? '*/' || '//' \N* }
my regex expression-token {
    <&comment>
    || [ 'u8' | <[L u U]> ]? [ '"' [ '\\' . | <-["\\]> ]* '"' | "'" [ '\\' . | <-['\\]> ]* "'" ]
    || [ <[0..9]> | '.' <[0..9]> ] [ <[e E p P]> <[+\-]> || <[a..z A..Z 0..9 _.]> ]*
    || <&identifier>
    || '->'
    || \S
}

my constant BUILTINS = set <
    pi PI pI Pi YES NO LINPAR NOLINPAR NULL NAN INFINITY HUGE_VAL HUGE_VALF HUGE_VALL
    M_E M_LOG2E M_LOG10E M_LN2 M_LN10 M_PI M_PI_2 M_PI_4 M_1_PI M_2_PI M_2_SQRTPI M_SQRT2 M_SQRT1_2
    FP_NAN FP_INFINITE FP_ZERO FP_SUBNORMAL FP_NORMAL
    char short int long signed unsigned float double void const volatile _Bool bool true false size_t sizeof _Alignof
    stdin stdout stderr EOF BUFSIZ FILENAME_MAX FOPEN_MAX TMP_MAX SEEK_SET SEEK_CUR SEEK_END
    MAXFLOAT FP_ILOGB0 FP_ILOGBNAN math_errhandling MATH_ERRNO MATH_ERREXCEPT signgam
>;

# header-declared-names: the #define names and file-scope declarators of
# one header's text (a name at brace and parenthesis depth 0 followed by
# , ; = or [): extern char *version_number; extern int Ma,Mfit,*Ndata,NT;
# Prototype parameter names, struct members and function bodies are left
# out. OFE-Go's cmd/onefite/header_names.go reads the headers the same way.
my constant HEADER-KEYWORDS = set <extern static const volatile typedef struct union enum>;
sub header-declared-names(Str:D $header) is export {
    my $text = $header.subst(/ \\ \r? \n /, ' ', :g).subst(/ '/*' .*? '*/' | '//' \N* /, ' ', :g);
    my @names;
    my $code = '';
    for $text.lines -> $line {
        if $line ~~ /^ \h* '#' \h* define \h+ (<[A..Z a..z _]> \w*)/ { @names.push: ~$0; next }
        next if $line ~~ /^ \h* '#'/;
        $code ~= "$line\n";
    }
    $code .= subst(/ '"' [ <-["\\\n]> | '\\' . ]* '"' | "'" [ <-['\\\n]> | '\\' . ]* "'" /, '""', :g);
    my ($braces, $parens) = 0, 0;
    for $code.match(/ <[{}()]> | <[A..Z a..z _]> \w* /, :g) -> $m {
        given ~$m {
            when '{' { $braces++ }
            when '}' { $braces-- }
            when '(' { $parens++ }
            when ')' { $parens-- }
            default {
                next if $braces || $parens || $_ ∈ HEADER-KEYWORDS;
                @names.push: $_ if $code.substr($m.to, 200) ~~ /^ \s* <[,;=[]>/;
            }
        }
    }
    @names
}

# header-names: the names the engine's own headers declare, which a model
# may use without declaring them (globals.h's version_number, NT, ...):
# <root>/include and the -I directories and -include files of
# <root>/etc/extensions.mk - the headers the generated C is compiled with.
my %header-names;
# The .h files under $d, at any depth, added to @files. At module level, not
# nested in header-names: Rakupp compiles a nested recursive sub wrongly.
sub add-header-dir(@files, IO::Path $d) {
    return unless $d.d;
    for $d.dir -> $e { $e.d ?? add-header-dir(@files, $e) !! ($e.extension eq 'h' && @files.push($e)) }
}

sub header-names(Str $root --> Set:D) is export {
    return set() unless $root && $root.IO.d;
    %header-names{$root} //= do {
        my @files;
        add-header-dir(@files, "$root/include".IO);
        my $mk = "$root/etc/extensions.mk".IO;
        if $mk.f {
            for $mk.lines.grep(/^ \h* EXTERNAL_MODEL_INCLUDES/) -> $line {
                my @w = $line.words;
                for @w.kv -> $i, $w {
                    if $w.starts-with('-I') && $w.chars > 2 { add-header-dir(@files, $w.substr(2).IO) }
                    elsif $w eq '-include' && @w[$i + 1] { @files.push: @w[$i + 1].IO }
                }
            }
        }
        set @files.grep(*.f).map({ |header-declared-names(.slurp(:enc<utf8-c8>)) })
    }
}

sub check-expression(Str:D $expression, Set:D $scope, Str:D $location) {
    my @tokens = $expression.match(/<&expression-token>/, :g).grep({ .Str !~~ /^ <&comment>/ });
    for @tokens.kv -> $i, $token {
        my $name = $token.Str;
        next unless $name ~~ /^ <&identifier> $/;
        next if $name ∈ $scope || ($i && @tokens[$i - 1].Str eq any('.', '->'));
        # The installed C library can provide additional function names.
        next if $i + 1 < @tokens.elems && @tokens[$i + 1].Str eq '(';
        die "undeclared variable \"$name\" in $location";
    }
}

class Function is export {
    has $!formula;
    has @!parameters=();
    has @!dif-eqs;
    has $!solve-to = 0;
    has $!dif-h;
    has $!ODEidx;
    has Bool $!IS-NODE1;
    has Str $.label is rw = "";
    has $.posx is rw = 0;
    has $.posy is rw = 0;
    has $.color is rw = 1;
    has $.line is rw = 1;
    has $.No;
    has $!path = '.';

    method path ($folder) { $!path = $folder; self }
    
    method decode ($function, %e) {
	$!formula =  $function.contains(/{%e<T>}_/) ?? $function !! $function.subst(%e<T>,"{%e<T>}",:g);
#	$!formula =  $function;

	$.label = %e{"Func" ~ $!No-1} if %e{"Func" ~  $!No-1}.defined;
	$.posx = %e{"Funcx" ~ $!No-1} if %e{"Funcx" ~ $!No-1}.defined;
	$.posy = %e{"Funcy" ~ $!No-1} if %e{"Funcy" ~ $!No-1}.defined;
	$.color = %e{"Cor" ~ $!No-1} if %e{"Cor" ~ $!No-1}.defined;
	$.line = %e{"Traco" ~ $!No-1} if %e{"Traco" ~ $!No-1}.defined;

	my @p = split(/\s*','\s*/,%e<Parameters>.subst(/\s/,'',:g));
	for @p {
	    @!parameters.push($_) if $!formula.contains(/ <|w> $_ <?wb> /);
	}
	$!formula.subst(/\n/,"",:g).match:
    / ^ [
        ||
        [
            $<head> = [
                <-[",)]>+
                [ <.ws> ',' <.ws> <-[",)]>+ ]*
            ]
            [
                <.ws> ',' <.ws>
                '"' $<captures> = ( <-["]>+ ) '"'
            ]+
            [
                <.ws> ',' <.ws>
                $<no> = ( <-[)]>+ )
            ]?
            ')'
        ]

        ||
        $<plain-call> = [
            <[\w]>+
            '('
            <-[)]>*
            ')'
        ]

        ||
        $<expr> = \N+
    ] $ /;
	@!dif-eqs=$<captures>.Array>>.Str if $<captures>.defined;
	$!solve-to = $<no>.Str if $<no>.defined;
	$!IS-NODE1 = ($!formula.contains(/^NODE1/)) ?? True !! False;
	if $!IS-NODE1 {
	    $!dif-h = $!formula.split(',')[@!dif-eqs.elems+2];
	    $!ODEidx=($!dif-h eq @!parameters[@!dif-eqs.elems+1]) ?? 
								  @!dif-eqs.elems+2 !! @!dif-eqs.elems+1;

	}
	self
    }
    method parameters () { @!parameters }
    method formula () { $!formula }
    method validate-model(%e, Int:D $data-columns) {
        my $t = %e<T>.Str;
        my $x = %e<X>.Str;
        my @aux = (%e<AuxDeclar> // '').subst(/double|int|void|string|<ws>/, '').split(',');
        my @aux-names = @aux.map({ .match(/^ \h* '*'* \h* (<&identifier>)/)[0] // '' })>>.Str;
        my $common = BUILTINS ∪ set($t, "Matrix_$t", |(0..$data-columns).map({ "{$t}_$_" }),
            |@aux-names, |<OFE_USER_NPARS OFE_HYBRID_NPARS OFE_HYBRID_J>)
            ∪ header-names(ofe-path());
        my $scope = $common ∪ set($x, |@!parameters, |<par mode par_names nnames af>);
        my $location = "model expression (sub-function {$!No - 1})";
        if $!IS-NODE1 {
            $scope ∪= set <i oden _x_ _y_ _df_>;
            check-expression($!dif-h.Str, $scope, 'NODE1 step size');
            check-expression($!solve-to.Str, $scope, 'NODE1 solve index');
            my @states = @!parameters.head(@!dif-eqs.elems + 1).map({ .subst('0', '') });
            my $derivative-scope = $common ∪ set(|@!parameters, |@states, |<oden _x_ _y_ _df_>);
            for @!dif-eqs -> $equation {
                check-expression($equation, $derivative-scope, 'NODE1 derivative');
            }
        }
        check-expression($!formula, $scope, $location);
    }

    method No ($n) { $!No = $n; self }
    
    method write-c (:$path, :$name, :$x,:$y, :$t, :$AuxDeclar) {
	$!path = $path if $path.defined;
	my $template = template.new;
	my $TXT = $template.head;
	my %Eq-names = (1 .. @!dif-eqs.elems).map({ @!parameters[$_].subst('0','') => $_ - 1 }) if $!IS-NODE1;

	if $!IS-NODE1 {
	    $TXT ~= $template.struct.subst("NODE1",@!dif-eqs.elems,:g);

	    my $arr = { (0 ..^ $^n).map( {$_ * 0 } ).join(',') }; # creates "0,0,0,..$^n
	    my $mat = "\{\n\{" ~ (1 .. @!dif-eqs.elems).map( { $arr(4) } ).join("\},\n\{") ~ "\}\n}";
	    # creates {{0,0,..$^n},{...}}
	    $TXT ~= "static double _df_[][4]=$mat;\n\n";
	    
	    $mat = "\{\n\{" ~ (1..@!dif-eqs.elems).map( { $arr(2) } ).join("\},\n\{") ~ "\}\n}";
	    $TXT ~= "static double _x_[]=\{0,0\};\n";
	    $TXT ~= "static double _y_[][2]=$mat;\n\n";
	}
	
	$TXT ~= "\n/**\n    XGFITN CONTROL START\n";
	$TXT ~= "     NAME=$name\n";
	$TXT ~= "     XY= $x $t\n";
	$TXT ~= (0 ..^ @!parameters.elems).map({ "     PAR="~ @!parameters[$_] ~ " 1 2 3 4\n" }).join('');
	$TXT ~= "     DESCRIPTION=$name\n";
	$TXT ~= "\n   XGFITN CONTROL END\n**/\n\n/** XGFITN HEADER START **/";
	$TXT ~= "\nstatic int $name" ~ "_first_time=YES;\n";
	$TXT ~= (0 ..^ @!parameters).map({ "static int $name" ~ "_arg_" ~ @!parameters[$_] ~ "=-1;\n" }).join('');
	$TXT ~= "\ndouble $name\(double $x, double \*par, double $t, int mode, char \*\*par_names, int nnames\)\n\{\n   double { ["af"].push(@!parameters.Slip).join(',')};\n";
	$TXT ~= "   double $AuxDeclar;\n" if ($AuxDeclar);
	
	if $!IS-NODE1 {
	    $TXT ~= "   int i;\n";
	    $TXT ~= "   double RuKu4thNODE1()," ~ (1..@!dif-eqs.elems).map({ "_dy" ~ $_ ~"dx__\(\)" }).join(',') ~ ";\n";
	    $TXT ~= "   ODEn oden;\n" ;
	}

	$TXT ~= "\n   if(par_names != NULL)\{\n      if(nnames<{@!parameters.elems}) gfitn_error(\"$name: \",\" needs {@!parameters.elems} parameters as arguments\");\n ";
	$TXT ~= (0..^ @!parameters.elems).map({ "     GETPAR\($name" ~ "_arg_@!parameters[$_],par_names\[$_\]\);\n"  });
	$TXT ~= "      $name" ~ "_first_time=NO;\n    \}\n ";
	$TXT ~= "   else \{\n ";
	$TXT ~= (0..^ @!parameters.elems).map({ "     $name" ~ "_arg_@!parameters[$_] = {$_+2};\n" });
	$TXT ~= "    }\n ";
	$TXT ~= (0 ..^ @!parameters.elems).map({ "   @!parameters[$_] = par\[$name" ~ "_arg_@!parameters[$_]\];\n"; }); 

	if $!IS-NODE1 {
	    $TXT ~= "    oden.t=$t;\n";
            $TXT ~= "    oden.n={@!dif-eqs.elems};\n";
	    $TXT ~= "    oden.x0=@!parameters[0];\n ";
	    $TXT ~= (0 ..^ @!dif-eqs.elems).map({ "   oden.dy\[$_\]=\&_dy{$_+1}dx__;\n    oden.y0\[$_\] = @!parameters[$_+1];\n" });
            $TXT ~= "    oden.h = $!dif-h;\n ";
	    $TXT ~= ($!ODEidx ..^ @!parameters.elems).map({ "   oden.par\[{ $_ - $!ODEidx }\].val = @!parameters[$_];\n"; });
	}
	
	$TXT ~= "/** XGFITN HEADER END **/\n    \{\n/** XGFITN MAIN CODE START **/\n";
	if $!IS-NODE1 {
	    $TXT ~= "    af=RuKu4thNODE1($x,&oden);\n";
            $TXT ~= "    i = { $!solve-to ?? "\(int\) $!solve-to" !! 1 };\n";
	    $TXT ~= "    af=\(_y_\[i-1\]\[1\]-_y_\[i-1\]\[0\]\)/\(_x_\[1\]-_x_\[0\])\*\($x - _x_\[0\]\)+_y_\[i-1\]\[0\];\n";
	}
	else {
	    $TXT ~= "    af=$!formula;\n";
	}
	$TXT ~= "    return af;\n";
	$TXT ~= "\n/** XGFITN MAIN CODE END **/\n  \}\n}\n/** XGFITN ADITIONAL CODE START **/\n";
	if $!IS-NODE1 { 
	    my @all-par-names = gather { for %Eq-names.sort(*.value).map(*.kv) -> ($k,$v) { take $k } };
	    @all-par-names.push: @!parameters.Slip;
	    for (0 ..^ @!dif-eqs.elems) {
	    	my @dif-eq-pars = gather { for @all-par-names -> $name { take $name if @!dif-eqs[$_].contains(/<|w> $name <|w>/) } };
		$TXT ~= "double _dy{$_+1}dx__\(ODEn *oden\)\n\{\n   double ";
		$TXT ~= "$t," if @!dif-eqs[$_].contains(/<|w> $t '_'? \d* <|w>/);
		$TXT ~= "@!parameters[0].subst('0','')," if @!dif-eqs[$_].contains(/<|w> $x <|w>/);
		$TXT ~= "{ @dif-eq-pars.join(',') };\n ";
		$TXT ~= "  double $AuxDeclar;\n" if ($AuxDeclar);
		$TXT ~= "{ gather { for ($!ODEidx ..^ @!parameters.elems) -> $i { 
		     my $par = @!parameters[$i]; 
		     take "\n   @!parameters[$i] = oden->par\[{ $i - $!ODEidx }\].val;" if @!dif-eqs[$_].contains(/<|w> $par <|w>/);
		     } } }";	
		my $h = $!dif-h;
		$TXT ~= "\n   $!dif-h = oden->h;" if @!dif-eqs[$_].contains(/<|w> $h <|w>/) and !$h.contains($t);
		$TXT ~= "\n   $t = oden->t;" if @!dif-eqs[$_].contains(/<|w> $t '_'? \d*/) ;
		$TXT ~= "\n   $x = oden->x;" if @!dif-eqs[$_].contains(/<|w> $x '_'? \d*<|w>/) ;
		for %Eq-names.sort(*.value).map(*.kv) -> ($k,$v) { $TXT ~= "\n   $k = oden->y\[$v\];" if @!dif-eqs[$_].contains(/<|w> $k <|w>/) };
		$TXT ~= "\n   return @!dif-eqs[$_];";
		$TXT ~= "\n\}\n\n";
	    }
	    $TXT ~= "\n" ~ $template.RungeKutta.subst("SOLVE-TO",%Eq-names{$y},:g);
	}
	$TXT ~= "\n/** XGFITN ADITIONAL CODE END **/\n";
	"$!path/$name.c".IO.spurt: $TXT;
	#say $TXT;
	self
    }

}


			
