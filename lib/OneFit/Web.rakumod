use v6;

# The onefite web service (onefite start-web-engine): its routes, the
# server and the log rotation. A module of its own so that Cro, which only
# the web service needs, is loaded only when it starts (bin/onefite
# requires this module there); the commands it runs and the helpers it
# shares with the command line come in as callbacks.

unit module OneFit::Web;

use OneFit;
use OneFit::Engine::Grammars;
use OneFit::Engine::Parameters;
use OneFit::Engine::Parfiles;
use OneFit::Engine::Stpfiles;
use OneFit::Engine::Import;
use OneFit::Engine::Archive;
use OneFit::Batch;
use OneFit::Path;
use OneFit::InverseLaplace;
use X::OFE::BadRequest;
use Cro::HTTP::Router;
use Cro::HTTP::Server;
use Cro::HTTP::Middleware;
use Cro::HTTP::Response;
use OneFit::WebState;

# Refuses (403) a request whose Host is not a name of this machine (against
# DNS rebinding; OneFit::WebState's host-allowed, as OFE-GUI's -allowed-hosts).
class HostGuard does Cro::HTTP::Middleware::Conditional {
    has %.allowed;
    has $.log-fh;
    method process(Supply $requests --> Supply) {
        supply whenever $requests -> $request {
            my $host = $request.header('Host') // '';
            if host-allowed($host, %!allowed) {
                emit $request;
            }
            else {
                my $name = $host.subst(/ ':' \d+ $/, '');
                $!log-fh.say("{ DateTime.now }: refused unknown host name '$host'");
                $!log-fh.flush;
                my $response = Cro::HTTP::Response.new(:$request, :403status);
                $response.append-header('Content-Type', 'text/plain');
                $response.set-body: "refused: unknown host name $host (start the web service with --allowed-hosts=$name if this is your own name for this machine)\n";
                emit $response;
            }
        }
    }
}
use Cro::HTTP::Log::File;
use JSON::Fast;

our sub serve(
    :$ip!, :$port!, :$log-file!,
    Str :$allowed-hosts = '',       # extra host names (--allowed-hosts)
    :$time!,                        # when onefite started (the convert route's log line)
    :&main!,                        # bin/onefite's MAIN: help, list, man
    :&create-web-request-directory!, :&inside-folder!, :&keep-input-in-root!,
    :&print-cols!, :&self-command!, :&upload-name!,
) is export {
    my $log-fh = open($log-file, :a);
    my $application = route {
	   get -> {
	     $log-fh.say("{ DateTime.now }: ({ request.connection.peer-host }) get webform");
	     $log-fh.flush;

	       content 'text/html', q:to/HTML/;
               	<!DOCTYPE html>
            	<html>
           	 <head>
            	   <title>OneFit Engine Web Server</title>
            	 </head>
            	  <body>
            	     <h1>OneFit Engine Web Server</h1>

            	     <form action="/fit" method="post" enctype="multipart/form-data">
            	     Upload file [.json | .sav | .hdf5 | data-file ] <input type="file" name="file"><br/>
		       Download: <input type="text" name="download" value="zip"><br/>
		       Username: <input type="text" name="username" value="<username>"><br/>
		       Num points: <input type="text" name="Num" value="100"><br/>
		       Symbol size: <input type="text" name="SymbSize" value="1.0"><br/>
		       Fit methods: <input type="text" name="fit-methods" value="simp scan min minos"><br/>
		       Selected datasets (comma-separated TAGs): <input type="text" name="selected-dataset" value=""><br/>
		       Data file fitting function: <textarea rows="1" cols="100" name="function" value=""></textarea>
		       <table>
		       <tr><td></td><td>yes/no</td></tr>
		       <tr><td>create mpeg4: </td><td><input name="mp4" type="radio" value="yes">/<input name="mp4" type="radio" value="no" checked="checked"></td></tr>
		       <tr><td>hybrid fit: </td><td><input name="hybrid" type="radio" value="yes">/<input name="hybrid" type="radio" value="no" checked="checked"></td></tr>
		       <tr><td>global fit: </td><td><input name="global" type="radio" value="yes">/<input name="global" type="radio" value="no" checked="checked"></td></tr>
		       <tr><td>autox: </td><td><input name="autox" type="radio" value="yes">/<input name="autox" type="radio" value="no" checked="checked"></td></tr>
		       <tr><td>autoy: </td><td><input name="autoy" type="radio" value="yes">/<input name="autoy" type="radio" value="no" checked="checked"></td></tr>
		       <tr><td>autoxy: </td><td><input name="autoxy" type="radio" value="yes">/<input name="autoxy" type="radio" value="no" checked="checked"></td></tr>
		       <tr><td>logx: </td><td><input name="logx" type="radio" value="yes">/<input name="logx" type="radio" value="no" checked="checked"></td></tr>
		       <tr><td>logy: </td><td><input name="logy" type="radio" value="yes">/<input name="logy" type="radio" value="no" checked="checked"></td></tr>
		       <tr><td>reduced-chi2: </td><td><input name="reduced-chi2" type="radio" value="yes">/<input name="reduced-chi2" type="radio" value="no" checked="checked"></td></tr>
		       <tr><td>Pearson Correlation: </td><td><input name="R2" type="radio" value="yes">/<input name="R2" type="radio" value="no" checked="checked"></td></tr>
		       <tr><td>R1: </td><td><input name="R1" type="radio" value="yes">/<input name="R1" type="radio" value="no" checked="checked"></td></tr>
		       <tr><td>err: </td><td><input name="err" type="text" value="">(number, num%, avg, num*avg, num%avg, num% avg split xvalue, std, num*std, num%std, std split xvalue; ex. 1.0, 10%, avg, 0.1*avg, 10%avg, 1% avg split at 2e4, std, 2*std, "std split at 2e4")</td></tr>
		       <tr><td>zone-window: </td><td><input name="zone-window" type="text" value="">(window range: i:f)</td></tr>
		       <tr><td>remove-outliers: </td><td><input name="remove-outlieres" type="text" value="">(ex: 1 or 1,3,6 or 1:3,5)</td></tr>
		       <tr><td>plot-if: </td><td><input name="plot-if" type="text" value="">(ex: c1>0.5,1)</td></tr>
		       <tr><td>fit-if: </td><td><input name="fit-if" type="text" value="">(ex: c1<2,10)</td></tr>
		       <tr><td>gfilt: </td><td><input name="gfilt" type="text" value="">(int number)</td></tr>
		       <tr><td>sef-R1-file: </td><td><input name="sef-R1-file" type="text" value=""></td></tr>
		       <tr><td>print-cols: </td><td><input name="print-cols" type="text" value=""></td></tr>
		       </table>
           	       <button type="submit">fit</button>
            	     </form>
            	     <form action="/convert" method="post" enctype="multipart/form-data">
           	       <button type="submit">convert</button>
            	     </form>
            	     <form action="/list" method="post" enctype="multipart/form-data">
           	       <button type="submit">list models</button>
            	     </form>
            	     <form action="/help" method="post" enctype="multipart/form-data">
           	       <button type="submit">help</button>
		       model: <input name="model" type="text" value="BPP" size=20>
		       key: <input name="key" type="text" values="" size=20>
            	     </form>
            	     <form action="/man" method="post" enctype="multipart/form-data">
           	       <button type="submit">man page</button>
            	     </form>
 
            	  </body>
            	 </html>
HTML
	}
	get -> 'list',*@args {
	     $log-fh.say("{ DateTime.now }: ({ request.connection.peer-host }) list");
	     $log-fh.flush;
	     if @args.so { content 'text/plain', "{ main('list',@args.head,:quiet) }\n" }
	     else { content 'text/plain', "{ main('list',:quiet) }\n" }	
	}	
	
	post -> 'list',*@args {
	     $log-fh.say("{ DateTime.now }: ({ request.connection.peer-host }) list");
	     $log-fh.flush;
	     if @args.so { content 'text/plain', "{ main('list',@args.head,:quiet) }\n" }
	     else { content 'text/plain', "{ main('list',:quiet) }\n" }	
	}
	
	get -> 'help',*@args {
	     $log-fh.say("{ DateTime.now }: ({ request.connection.peer-host }) help");
	     $log-fh.flush;
	     if so @args {
		  	if @args.elems > 1 { content 'text/plain', "{ main('help',@args.head, @args.tail, :quiet) }\n" }
		  	else { content 'text/plain', "{ main('help',@args.head,:quiet) }\n" }
	     }
	     else { 	content 'text/plain', "type model name or model name and key to get help\n" }
	}	
	
	post -> 'help' {
            request-body -> (:$model, *%rest) {
	    	$log-fh.say("{ DateTime.now }: ({ request.connection.peer-host }) help");
			$log-fh.flush;
	    	if so %rest.kv {
		   		for %rest.kv -> $k,$v {
		       		if so $v.Str { content 'text/plain', "{ main('help',$model.Str, $v.Str, :quiet) }\n" }
		       		else { content 'text/plain', "{ main('help',$model.Str,:quiet) }\n" }
		   		}
	    	}
		    else { 	content 'text/plain', "{ main('help',$model.Str,:quiet) }\n" }
	    }
	}
		
	get -> 'man',*@args {
	    	$log-fh.say("{ DateTime.now }: ({ request.connection.peer-host }) help");
			$log-fh.flush;
		   	content 'text/plain', "{ main( man => True ) }\n" 
	}
	

	post -> 'man' {
	    	$log-fh.say("{ DateTime.now }: ({ request.connection.peer-host }) help");
			$log-fh.flush;
		   	content 'text/plain', "{ main( man => True ) }\n" 
	}
	
	post -> 'fit',*@args {
            request-body -> (:$file,*%rest) {
		CATCH { when X::OFE::BadRequest { bad-request 'text/plain', .message } }
	        my $username = "";
	        my $time = now;
		my $filename = upload-name($file.filename);
		my $folder = $filename.IO.extension('').Str;
		my $zip-file = $filename.IO.extension('zip').Str;		
		my $file-to-download = ""; 
		my $function = "";
		my $autox = "";
		my $autoy = "";
		my $autoxy= "";
		my $logx= "";
		my $logy= "";
		my $global="";
		my $hybrid="";
		my $individual="";
		my $mp4="";
		my $R1 = "";
		my $R2= "";
		my $err = "";
		my $fit-if = "";
		my $plot-if = "";
		my $gfilt = "";
		my $zone-window = "";
		my $remove-outliers="";
		my $reduced-chi2="";
		my $no-plot="";
		my $sef-R1-file = "";
		my $print-cols = "";
		my $num   = "--Num=100";
		my $ssz   = "--SymbSize=1.0";
		my $fit-methods = "--fit-methods=simp scan min minos";
		my $selected-datasets = "";
		my $file-content = $file.body-blob;
		my @ht-args=();
#		$filename.IO.spurt: $file-content.decode('UTF-8');
		if so %rest.kv {
		   for %rest.kv -> $k, $v {
		       $fit-methods	      = "--fit-methods={$v.Str}" if $k eq any(<fit-methods fm>);
		       $selected-datasets = "--selected-dataset={$v.Str}" if $k eq any(<selected-dataset selected-datasets sds>) and $v.Str.Bool;
		       $function      	      = $v.Str if $k.contains("function");
		       $num        	      = "--Num={+$v.Str} " if $k eq any(<Num n npts>);
		       $ssz		      = "--SymbSize={$v.Str} " if $k eq any(<SymbSize ssz>);
		       $username   	      = $v.Str     if $k eq "username";
		       $global      	      = "--global" if $k eq any(<global g>)  and $v eq any("yes",1);
		       $hybrid      	      = "--hybrid" if $k eq any(<hybrid mixed>)  and $v eq any("yes",1);
		       $individual  	      = "--individual" if $k eq any(<individual i>)  and $v eq any("yes",1);
		       $mp4      	      = "--mpeg4" if $k eq any(<mpeg4 mp4>)  and $v eq any("yes",1);
		       $autox      	      = "--autox"  if $k eq any(<autox auto-x ax>)  and $v eq any("yes",1);
		       $autoy      	      = "--autoy"  if $k eq any(<autoy auto-y ay>)  and $v eq any("yes",1);
		       $autoxy     	      = "--autoxy" if $k eq any(<autoxy auto-xy axy>) and $v eq any("yes",1);
		       $logx       	      = "--logx"   if $k eq any(<logx log-x xlog loglin lx>) and $v eq any("yes",1);
		       $logy       	      = "--logy  " if $k eq any(<logy log-y ylog linlog ly>) and $v eq any("yes",1);
		       $reduced-chi2      = "--reduced-chi2  " if $k eq any(<reduced-chi2 rchi2 rc>) and $v eq any("yes",1);
		       $no-plot	      	      = "--no-plot" if $k eq any(<no-plot np>) and $v eq any("yes",1);
		       $R1  		         = "--R1 " if $k eq "R1" and $v eq any("yes",1);
		       $R2  		         = "--R2 " if $k eq any(<R2 pearson-correlation pco peco>) and $v eq any("yes",1);
		       $sef-R1-file        = "--sef-R1-file={$v.Str}  " if $k eq any(<sef-R1-file sf>) and $v.Bool;
		       $print-cols         = "--print-cols={$v.Str}  " if $k eq any(<pc prco print-cols cols print-columns>) and $v.Str.Bool;
		       $err                = "--err={$v.Str}  " if $k eq any(<err set-err se>) and $v.Str.Bool;
		       $zone-window          = "--zone-window={$v.Str}  " if $k eq "zone-window" and $v.Str.Bool;
		       $remove-outliers     = "--remove-outliers={$v.Str}  " if $k eq any(<remove-outliers ro>) and $v.Str.Bool;
		       $fit-if   			= "--fit-if={$v.Str}  " if $k eq any(<fit-if fi>) and $v.Str.Bool;
		       $plot-if   			= "--plot-if={$v.Str}  " if $k eq any(<plot-if pi>) and $v.Str.Bool;
		       $gfilt   			= "--gfilt={$v.Str}  " if $k eq "gfilt" and $v.Str.Bool;
			   # a '#name' field forwards a dynamic override ('#a=0.0[0<2]'),
			   # never any other option
			   @ht-args.push: ($k ~~ /^'#'/ && $v.Str.starts-with('#')) ?? "--$v" !! "";

		       if $k eq "download" {
		       	  if $v eq "zip" { $file-to-download = $zip-file }
			  elsif $v eq "json" { $file-to-download = "$folder/" ~ $filename.IO.extension('json') }
			  else { $file-to-download = "$folder/{$v.Str}" if $v.Str.Bool }
		       }
		   }
		}
		$username = @args.head ~~ /username/ ?? @args.tail !! @args.head if @args.so;
		my $persistent-parent;
		if $username.so {
		    my $candidate = $*CWD.add($username);
		    $persistent-parent = $candidate
		        if $username.IO.basename eq $username && $candidate.d;
		}
		my $request-folder = create-web-request-directory;
		LEAVE {
		    # LEAVE runs even when the request was refused before the folder existed
		    my Bool $request-folder-was-created = $request-folder.defined && $request-folder.e;
		    run 'rm', '-rf', '--', $request-folder.Str if $request-folder-was-created;
		    $log-fh.say("{ DateTime.now }: ({ request.connection.peer-host }) fit { $file.filename } concluded in { now - $time } s. { 'Temporary folder:' ~ $request-folder.basename ~ ' removed.' if $request-folder-was-created }");
		    $log-fh.flush;
		}
		my $input-folder = $request-folder.add('input');
		mkdir $input-folder;
		my $input-file = $input-folder.add($filename);
		# username selects persistent storage.  Give every request a unique
		# retained child so concurrent jobs never share output paths.
		my $work-folder = $persistent-parent.defined
		    ?? create-web-request-directory($persistent-parent)
		    !! $request-folder;
		if any($filename.IO.extension.contains("zip"),$filename.IO.extension.contains("hdf5")) {
		   $input-file.IO(:bin).spurt: $file-content
		}
		else {		 
		    $input-file.IO.spurt: $file-content.decode('UTF-8')
		}	   
		keep-input-in-root($input-file, $filename);
		$file-to-download = $work-folder.add($file-to-download)
		    if $file-to-download.Bool;
		# The model expression is onefite's first argument: it must not be
		# read as an option.
		die X::OFE::BadRequest.new(message => "function: a model expression or alias cannot start with '-'\n")
		    if $function.starts-with('-');

		# Pass request values as literal process arguments: no shell parses
		# them, here or in onefite fit (see docs/security.md).
		my @onefite-args = 'fit';
		if so $function {
		    @onefite-args.push($function);
		    @onefite-args.push($filename);
		    for $mp4, $global, $hybrid, $autox, $autoy, $autoxy, $logx,
			    $logy, $R1, $sef-R1-file, $err, $plot-if, $fit-if, $selected-datasets,
		        $zone-window, $gfilt, $fit-methods, $num, $ssz,
		        $remove-outliers, $reduced-chi2, $R2, $print-cols, $no-plot -> $flag {
		        @onefite-args.push($flag.trim) if $flag.trim.chars;
		    }
		    @onefite-args.append: @ht-args.grep(*.chars);
		    @onefite-args.push: "--work-folder={$work-folder.Str}";
		    @onefite-args.push: "--zip-to=$zip-file";
		    @onefite-args.push:
		        "--save-to={$work-folder.add("$folder/$folder.json").Str}";
		}
		else {
		    @onefite-args.push($filename);

			# a saved fit takes --fit-if/--plot-if too: [BLOCKS:]CONDITION[,STEP]
			for $mp4, $global, $hybrid, $individual, $autox, $autoy, $autoxy, $logx, $logy, $plot-if, $fit-if, $fit-methods, $num, $reduced-chi2, $R2, $print-cols, $selected-datasets, $no-plot -> $flag {
				@onefite-args.push($flag.trim) if $flag.trim.chars;
			}

		    @onefite-args.append: @ht-args.grep(*.chars);
		    @onefite-args.push: "--work-folder={$work-folder.Str}";
		    @onefite-args.push:
		        "--save-to={$work-folder.add("$folder/$folder.json").Str}";
		}
		my $proc = run |self-command(), |@onefite-args,
		    :cwd($input-folder.Str), :out;
		my $txt = $proc.out.slurp(:close);
		die "onefite fit failed with exit code {$proc.exitcode}\n$txt"
		    if $proc.exitcode != 0;
		# download names a file of this request's work folder, nothing else
		die X::OFE::BadRequest.new(message => "download: not a file of this fit's work folder\n")
		    if $file-to-download.Bool && !inside-folder($file-to-download, $work-folder);
		die X::OFE::BadRequest.new(message => "download: this fit made no {$file-to-download.basename}\n")
		    if $file-to-download.Bool && !$file-to-download.IO.f;
		if $file-to-download.Bool { content 'application/octet-stream', $file-to-download.IO.slurp(:bin) }
		else { content 'text/plain', "File '$filename' uploaded and fitted.\n$txt\n" }
	    }
	 }
	post -> 'plot' {
	    request-body -> (:$file, *%rest) {
		CATCH { when X::OFE::BadRequest { bad-request 'text/plain', .message } }
		my $time = now;
		my $filename = upload-name($file.filename);
		my $request-folder = create-web-request-directory;
		LEAVE {
		    run 'rm', '-rf', '--', $request-folder.Str if $request-folder.defined && $request-folder.e;
		    $log-fh.say("{ DateTime.now }: ({ request.connection.peer-host }) plot { $filename } concluded in { now - $time } s.");
		    $log-fh.flush;
		}
		my $input-folder = $request-folder.add('input');
		mkdir $input-folder;
		my $input-file = $input-folder.add($filename);
		my $content = $file.body-blob;
		if any($filename.IO.extension.contains("zip"), $filename.IO.extension.contains("hdf5")) {
		    $input-file.IO(:bin).spurt: $content;
		} else {
		    $input-file.IO.spurt: $content.decode('UTF-8');
		}
		keep-input-in-root($input-file, $filename);
		my @args = 'plot', $filename, "--work-folder={$request-folder.Str}";
		for %rest.kv -> $k, $v {
		    @args.push: "--autox" if $k eq any(<autox auto-x ax>) && $v eq any(<yes 1>);
		    @args.push: "--autoy" if $k eq any(<autoy auto-y ay>) && $v eq any(<yes 1>);
		    @args.push: "--autoxy" if $k eq any(<autoxy auto-xy axy>) && $v eq any(<yes 1>);
		    @args.push: "--logx" if $k eq any(<logx log-x xlog loglin lx>) && $v eq any(<yes 1>);
		    @args.push: "--logy" if $k eq any(<logy log-y ylog linlog ly>) && $v eq any(<yes 1>);
		    @args.push: "--Num={+$v.Str}" if $k eq any(<Num n npts>) && $v.Str ~~ /^\d+$/;
		}
		my $proc = run |self-command(), |@args, :cwd($input-folder.Str), :out;
		my $txt = $proc.out.slurp(:close);
		die "onefite plot failed with exit code {$proc.exitcode}\n$txt" if $proc.exitcode != 0;
		my $zip = $request-folder.add($filename.IO.extension('zip').Str);
		unless $zip.e { die "onefite plot did not produce {$zip.basename}\n$txt" }
		content 'application/octet-stream', $zip.IO.slurp(:bin);
	    }
	}
	 post -> 'convert' {
            request-body -> (:$file, *%rest) {
		CATCH { when X::OFE::BadRequest { bad-request 'text/plain', .message } }
		my $time = now;  # this request's start (the outer $time is the service's)
		my $filename = upload-name($file.filename);
		my $file-content = $file.body-blob;
		my $request-folder = create-web-request-directory;
		my $work-folder = $request-folder;
		LEAVE {
		    run 'rm', '-rf', '--', $request-folder.Str if $request-folder.defined && $request-folder.e;
		    $log-fh.say("{ DateTime.now }: ({ request.connection.peer-host }) convert { $file.filename } concluded in { now - $time } s. { 'Folder:' ~ $work-folder ~ ' removed.' }");
		    $log-fh.flush;
		}
		my $input-file = $request-folder.add($filename);
		$input-file.IO(:bin).spurt: $file-content;
		keep-input-in-root($input-file, $filename);
		my $file-to-download = $filename.IO.extension.Str ~~ /sav/
		    ?? $request-folder.add($filename.IO.extension('json').Str)
		    !! $request-folder.add($filename.IO.extension('sav').Str);
		my $proc = run |self-command(), 'convert', $filename,
		    $file-to-download.basename, "--work-folder={$work-folder.Str}",
		    :cwd($request-folder.Str), :out;
		my $txt = $proc.out.slurp(:close);
		die "onefite convert failed with exit code {$proc.exitcode}\n$txt"
		    if $proc.exitcode != 0;
#		content 'text/plain', "$txt\n";
		content 'application/octet-stream', $file-to-download.IO.slurp(:bin);
	     }
	}
    }
     
    say "Starting onefite web service on $ip port $port";
    my Cro::Service $service = Cro::HTTP::Server.new:
			       host => $ip,
			       port => $port,
			       before => [HostGuard.new(allowed => allowed-hosts($allowed-hosts), :$log-fh)],
			       :$application;
    
    $service.start;

    my $log-supply = Supply.interval(60);
    
    react {
	whenever $log-supply {
	    if $log-file.IO.s > 1024*1024 {
		my $now = DateTime.now;
		$log-fh.say("$now - onefite log rotate");
		$log-fh.flush;
		$log-file.IO.rename($log-file ~ ".0");
		try $log-fh = open($log-file, :a) or die "can't open file $!";
	    }
	}
	whenever signal(SIGINT) {
	    $service.stop;
	    $log-fh.close;
	    exit;
	}
    }
}
