use v6;

# Where this OneFit-Engine's files are: the one place that knows.
#
# The engine root is, in order:
#   1. the path given to set-ofe-path - bin/onefite passes --ofe-path DIR,
#      else its own OFE-PATH constant (written in by INSTALL's make set);
#      each test passes its own OFE-PATH constant;
#   2. else a program's own `our constant OFE-PATH`, as before this module
#      existed (an older script that declares one still works unchanged).
# Never an environment variable: OFE_PATH belongs to OFE-Go, whose .deb
# exports OFE_PATH=/opt/onefite-go in every login shell and whose GUI unit
# sets it for every program the GUI starts.
#
# The layout is decided once for the root:
#   source  - an INSTALL tree (the default, unchanged): C sources, aliases,
#             log and pdf2mp4 are siblings of the root (../C, ../etc,
#             ../log, ../bin).
#   package - a self-contained root, marked by the file etc/package-layout
#             (written by the compiled package, onefite-rakupp): everything
#             inside the root, as OFE-Go's /opt/onefite-go (src/c-code,
#             src/minuit, etc, bin); the log and the archive in the running
#             user's home, since an ordinary user cannot write in the root.
#
# Paths are built by plain concatenation, exactly as the code did before, so
# `onefite path` prints the same lines.

unit module OneFit::Path;

my $root;    # Str once set
my $layout;  # 'source' or 'package', for $root

our sub set-ofe-path(Str:D $path) is export {
    $root = $path;
    $layout = Nil;
    $root
}

our sub ofe-path() is export {
    $root // ((try ::('OFE-PATH')) // Str)
}

our sub ofe-layout() is export {
    my $r = ofe-path();
    return 'source' without $r;
    $layout //= "$r/etc/package-layout".IO.e ?? 'package' !! 'source';
}

sub package() { ofe-layout() eq 'package' }

# The user's own place for a package's log and archive.
our sub package-state-dir() is export {
    "$*HOME/.local/share/onefite-rakupp"
}

# The C-code root. Source layout, in order: ../C (what INSTALL makes), C,
# src/c-code (an OFE-Go doctor --install tree); the first that exists.
our sub c-code-root() is export {
    my $r = ofe-path();
    return "$r/src/c-code" if package();
    for "/../C", "/C", "/src/c-code" -> $candidate {
        my $path = $r ~ $candidate;
        return $path if $path.IO.d;
    }
    $r ~ "/C"
}

# The minuit checkout the engine is built from.
our sub minuit-dir() is export {
    package() ?? ofe-path() ~ "/src/minuit" !! ofe-path() ~ "/../minuit"
}

our sub minuit-inc() is export { minuit-dir() ~ "/minuit/d506cm.inc" }

# The folder with the installed aliases.json.
our sub aliases-dir() is export {
    package() ?? ofe-path() ~ "/etc" !! ofe-path() ~ "/../etc"
}
our sub aliases-file() is export { aliases-dir() ~ "/aliases.json" }

# Programs installed beside the engine (pdf2mp4).
our sub tools-bin-dir() is export {
    package() ?? ofe-path() ~ "/bin" !! ofe-path() ~ "/../bin"
}
our sub pdf2mp4() is export { tools-bin-dir() ~ "/pdf2mp4" }

our sub log-dir() is export {
    package() ?? package-state-dir() ~ "/log" !! ofe-path() ~ "/../log"
}
our sub archive-dir() is export { log-dir() ~ "/arc" }
our sub service-log() is export { log-dir() ~ "/onefite" }
