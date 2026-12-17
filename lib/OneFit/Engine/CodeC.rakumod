unit module OneFit::Engine::CodeC;

use OneFit::Path;

class template is export {
    has $.head = q:to/EOT/;
#include <math.h>
#include <stdio.h>
#include <string.h>
#include "globals.h"
#include "struct.h"
#include "userlib.h"
#include "ndata.h"
#define pi 3.1415926
#define PI 3.1415926
#define pI 3.1415926
#define Pi 3.1415926
#define SIGN(a) ((a) > 0.0 ? 1 : -1)
EOT


    has $.struct = qq:to/EOA/;
typedef struct    \{
  int                n;
  double             t;
  double             x0;
  double             x;
  double             h;
  double             y0[NODE1];
  double             y[NODE1];
  double             (*dy[NODE1])();
  Parameter          par[50];
\} ODEn;

static int ruku4thnode1_first_time=1;

EOA

    has $.RungeKutta = qq:to/EOB/;
double RuKu4thNODE1(double xxx, ODEn *oden)
\{
  double h,n,af;
  int i;

  n=oden->n;
  h=oden->h;
  if(ruku4thnode1_first_time==1)\{
    _x_[0]=_x_[1]=oden->x0;
    for(i=0;i<n;i++)\{ _y_[i][0]=_y_[i][1]=oden->y0[i]; \}
    ruku4thnode1_first_time=0;
  \}
  if(xxx<=_x_[0])\{
    _x_[0]=_x_[1]=oden->x0;
    for(i=0;i<n;i++)\{ _y_[i][0]=_y_[i][1]=oden->y0[i]; \}
  \}
  do \{
    _x_[0]=_x_[1];
    for(i=0;i<n;i++)\{ _y_[i][0]=_y_[i][1]; \}

    oden->x=_x_[0];
    for(i=0;i<n;i++)\{ oden->y[i]=_y_[i][0]; \}
    for(i=0;i<n;i++)\{ _df_[i][0]=h*oden->dy[i](oden); \}

    oden->x=_x_[0]+0.5*h;
    for(i=0;i<n;i++)\{ oden->y[i]=_y_[i][0]+0.5*_df_[i][0]; \}
    for(i=0;i<n;i++)\{ _df_[i][1]=h*oden->dy[i](oden); \}

    oden->x=_x_[0]+0.5*h;
    for(i=0;i<n;i++)\{ oden->y[i]=_y_[i][0]+0.5*_df_[i][1]; \}
    for(i=0;i<n;i++)\{ _df_[i][2]=h*oden->dy[i](oden); \}

    oden->x=_x_[0]+h;
    for(i=0;i<n;i++)\{ oden->y[i]=_y_[i][0]+_df_[i][2]; \}
    for(i=0;i<n;i++)\{ _df_[i][3]=h*oden->dy[i](oden); \}

    _x_[1]=_x_[0]+h;
    for(i=0;i<n;i++)\{ _y_[i][1]=_y_[i][0]+(_df_[i][0]+2*_df_[i][1]+2*_df_[i][2]+_df_[i][3])/6.0; \}
   \} while (xxx>=_x_[1]);
\n\n
   af= (_y_[SOLVE-TO][1]-_y_[SOLVE-TO][0])/(_x_[1]-_x_[0])*(xxx-_x_[0])+_y_[SOLVE-TO][0];
   return af;
\}
EOB

}


# Not "Code": Rakupp 5.12 lets an exported class shadow the core type of
# that name in other modules (OneFit::Condition's `has Code`, Cro).
class CCode is export {
    has %!engine;
    has @!blocks;
    has $!path = '.';
	
    method path ($folder) {$!path = $folder; self }
    
    method cwrite (%e,@blocks,@Functions,:$path) {
	$!path =$path if $path.defined;
	%!engine=%e;
	@!blocks=@blocks;
	
	my $auxcode = (%!engine<AuxCode>.defined and %!engine<AuxCode>.Bool)
			  ?? %!engine<AuxCode>
			  !! q:to/EOT/;
#include <math.h>

/*
 * HPAR(k) is par[k] for the current data block: in a --hybrid fit a
 * parameter whose name ends in '_' has its own copy for each block, and
 * HPAR(k) reads this block's (plain par[k] always reads block 1's).
 * Example: D = HPAR(18);  It needs par and the data-set variable (e.g. N)
 * as arguments of the function. ndata.h defines it, with the counts
 * OFE_USER_NPARS and OFE_HYBRID_NPARS; older engines do not.
 */

#define pi 3.1415926

double template1(double x, double a)
{
  double result;
  result = a;
  return result;
}

double template2(double x, double a)
{
  double result;
  result=a*x;
  return result;
}
EOT
	my $auxdeclar = (%!engine<AuxDeclar>.defined and %!engine<AuxDeclar>.Bool) ?? %!engine<AuxDeclar> !! "double template1(), template2()";
	
	dir($!path, :test(/\.c/)).race.map({ $_.unlink if $_.IO.f });

	for (0 ..^ @Functions.elems).race { @Functions[$_].write-c(path => $!path, name => "userfitf$_" ,x => %!engine<X>.Str ,y => %!engine<Y>.Str,t => %!engine<T>.Str, AuxDeclar => ($auxdeclar.defined) ?? $auxdeclar.subst(/double|int|void|string|<ws>/,'') !! '') }

	if $auxcode {
	    $auxcode = gather {
		for $auxcode.lines {
		    take $_ unless $_.contains(any <stdio.h stdlib.h math.h string.h globals.h struct.h userlib.h ndata.h mixed.h AuxCode.h>)
		}
	    } .join("\n");

	    $auxcode = "#include \"mixed.h\"\n" ~ $auxcode unless $auxcode.contains("mixed.h");
	    $auxcode = "#include \"ndata.h\"\n" ~ $auxcode unless $auxcode.contains("ndata.h");
	    $auxcode = "#include \"userlib.h\"\n" ~ $auxcode unless $auxcode.contains("userlib.h");
	    $auxcode = "#include \"struct.h\"\n" ~ $auxcode unless $auxcode.contains("struct.h");
	    $auxcode = "#include \"globals.h\"\n" ~ $auxcode unless $auxcode.contains("globals.h");
	    $auxcode = "#include <string.h>\n" ~ $auxcode unless $auxcode.contains("string.h");
	    $auxcode = "#include <stdlib.h>\n" ~ $auxcode unless $auxcode.contains("stdlib.h");
	    $auxcode = "#include <math.h>\n" ~ $auxcode unless $auxcode.contains("math.h");
	    $auxcode = "#include <stdio.h>\n" ~ $auxcode unless $auxcode.contains("stdio.h");
		if %!engine<FitMethods> && $auxcode.contains("SET_FIT_METHODS") {
			my $methods = %!engine<FitMethods>.words.map({ qq{"$_"} }).join(',');
			my @lines = $auxcode.lines;
			my $k = @lines.first(/SET_FIT_METHODS/,:k);
			@lines[$k] = "SET_FIT_METHODS($methods);";
			$auxcode = @lines.join("\n");
		}
	    "$!path/AuxCode.c".IO.spurt: $auxcode;
	}
	
	if ($auxdeclar.defined) {
	    $auxdeclar = $auxdeclar.split(';').head;
	    $auxdeclar ~~ s:g/double|int|void|string|\(|\)//;
	    my @a;
	    for $auxdeclar.split(/\s*','\s*/) { @a.push: self!get-auxfunc($_,$auxcode) }
	    "$!path/AuxCode.i".IO.spurt: "%module AuxCode\n\n%inline " ~
								       "%\{\n" ~
								       @a.join(";\n") ~
								       ";\n%\}\n" ~
								       @a.join(";\n") ~
								       ";\n";
	}
	else { "$!path/AuxCode.i".IO(:e).unlink }
	self!write-tabfunc(@Functions>>.parameters);
	self!write-ndata-h();
	self	
    }
    
    method !get-auxfunc ($func,$code) {
	my $result="";
	for ($code.split('{')) {
	    if (/$func'('/ and $func.Bool) {
		$result = $_.split(/$func'('/)[1].split(')')[0];
		$result = $result.subst(/\s+|'double'|'('|')'\n*/,'',:g).subst(',',', double ',:g);
	    }
	}
	return "extern double " ~ $func.subst(/^\s*/,'') ~ { ($result) ?? "(double $result)" !! "()" }();
    }
    
    method !write-ndata-h () {
	my $t = %!engine<T>;
	my @tpars=@!blocks.head.T.words;
	
	# Parameters-tmp exists only while hybrid expansion is active; count
	# the original user list, not the appended copies for later blocks.
	my $original = %!engine<Parameters-tmp> // %!engine<Parameters> // '';
	my @pars = $original.split(',').map(*.trim).grep(*.chars);
	my $nhybrid = %!engine<Parameters-tmp>:exists
	    ?? @pars.grep({ .ends-with('_') }).elems !! 0;
	# HPAR(k): par[k] for the current data block - the block's own copy
	# when k is a hybrid parameter; @ordinal[k] is its place among them,
	# -1 for a shared one (and par[0]); $t_0 is the block number
	my $j = 0;
	my @ordinal = -1, |@pars.map({ $nhybrid && .ends-with('_') ?? $j++ !! -1 });
	my $b = "(int) ({$t}_0)";
	my $TXT = "#define OFE_USER_NPARS {@pars.elems}\n"
	        ~ "#define OFE_HYBRID_NPARS $nhybrid\n\n"
	        ~ "/* HPAR(k): par[k] for the current data block - the block's own copy of a --hybrid (name_) parameter */\n"
	        ~ "static const int OFE_HYBRID_J[{@ordinal.elems}] __attribute__((unused)) = \{{@ordinal.join(',')}\};\n"
	        ~ "#define HPAR(k) (par[(OFE_HYBRID_NPARS == 0 || $b <= 1 || (k) < 1 || (k) > OFE_USER_NPARS || OFE_HYBRID_J[(k)] < 0) ? (k) : OFE_USER_NPARS + 1 + ($b - 2) * OFE_HYBRID_NPARS + OFE_HYBRID_J[(k)]])\n\n";
	for (0 .. @tpars.elems) {
	    $TXT ~= "#define $t" ~ "_$_ (Matrix_$t\[(int) ($t)\]\[$_\])\n";
	}
	for (0 ..^ @!blocks.elems) -> $i {
	    FIRST {
		$TXT ~= "\nstatic double Matrix_$t\[\]\[{ @tpars.elems + 1 }\]=\{\n";
		$TXT ~= "\{" ~ "{ { (0 .. $^a) >>*>> 0 }(@tpars).join(',') }" ~ "\},\n";
	    }
	    my @a = ($i+1);
	    $TXT ~= "\{" ~ "{ @a.push(@!blocks[$i].T.words.Slip).join(',') }" ~ "\},\n";
	    LAST { $TXT ~= "\};\n"; }
	}
	"$!path/ndata.h".IO.spurt: $TXT;
	self
    }

    method !write-tabfunc (@parameters) {
	my $txt = q:to/EOT/;
#include <unistd.h>
#include <stdio.h>
#include <math.h>
#ifndef MacOSX
   #include <malloc.h>
#endif
#include <stdlib.h>
#include "globals.h"
#include "struct.h"
#include "userlib.h"

void user_initialize()
{
    START_INITIALIZE;

EOT
        for (0 ..^ @parameters) -> $i {
	    $txt = $txt ~ "        NEW_ENTRY(\"userfitf{$i}\",userfitf{$i},NOLINPAR,\"userfitf{$i}({@parameters[$i].join(',')}): \");\n";
        }    
	$txt = $txt ~ q:to/END/;

    CLOSE_INITIALIZE;
}
END
        "$!path/tabfunc.c".IO.spurt: $txt;
        self
    }
    
    method compile (Bool :$quiet) {
#	my $path = ::('OFE-PATH').subst("rakumod/OFE","");
	my $path = ofe-path();
	"$!path/compile.log".IO(:e).unlink;
	my $fho = open :a, "$!path/compile.log";
	my $proc = run 'make', "ROOT=$path", '-f', "$path/etc/OFE/default/makefile", 'gfitn', :cwd(~$!path), :out($fho), :err($fho);
	$fho.close;
	my @log-lines="$!path/compile.log".IO.lines;
	my @warnings = @log-lines.grep(/'warning:'/);
	my @errors = @log-lines.grep(/'error:'/);
	if !$proc.exitcode {
	   	note "===> C code extracted compiled OK (gcc exitcode: { $proc.exitcode })!" unless $quiet;
		if @warnings.so {
	    	note "===> compilation warnings:\n     { @warnings.join("\n     ") }" unless $quiet;
		}
	}
	else {
	   	note "===> C code extracted compiled with errors (gcc exitcode: { $proc.exitcode })!" unless $quiet;
		if any(@errors.so, @warnings.so) {
	    	note "===> compilation warnings and errors:\n     { @warnings.join("\n     ") if @warnings.so } { @errors.join("\n     ") if @errors.so}" unless $quiet;
		}
	}
	$proc = run 'make', "ROOT=$path", '-f', "$path/etc/OFE/default/makefile", 'clean', :cwd(~$!path), :out, :err;
	self
    }

}
