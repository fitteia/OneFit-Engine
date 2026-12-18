use v6;

# How a test runs the onefite command line.
#
# ONEFITE_TEST_BIN set (the path of a compiled onefite-rakupp): that
# program, so the command-line tests check the compiled package. Tests that
# load the modules directly still run under Rakudo; a run reports which.
# Not set: this tree's bin/onefite under the running raku, with its lib.

unit module OneFiteTest;

# The tree of the running test (t/NAME.rakutest), whatever the current folder:
# onefite-raku test runs the installed tests from anywhere.
my $tree = $*PROGRAM.absolute.IO.parent.parent.Str;

sub onefite-cmd(Str:D $root = $tree) is export {
    with %*ENV<ONEFITE_TEST_BIN> { return ($_,) }
    ($*EXECUTABLE, "-I$root/lib", "$root/bin/onefite")
}
