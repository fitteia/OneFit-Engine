use v6;

# How a test runs the onefite command line.
#
# ONEFITE_TEST_BIN set (the path of a compiled onefite-rakupp): that
# program, so the command-line tests check the compiled package. Tests that
# load the modules directly still run under Rakudo; a run reports which.
# Not set: this tree's bin/onefite under the running raku, with its lib.

unit module OneFiteTest;

sub onefite-cmd(Str:D $root = '.') is export {
    with %*ENV<ONEFITE_TEST_BIN> { return ($_,) }
    $root eq '.' ?? ($*EXECUTABLE, '-Ilib', 'bin/onefite')
                 !! ($*EXECUTABLE, "-I$root/lib", "$root/bin/onefite")
}
