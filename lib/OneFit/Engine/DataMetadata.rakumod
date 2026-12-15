unit module OneFit::Engine::DataMetadata;

# A plain decimal number (5e3, -0.5, .5, 20000) - no NaN, Inf, hex or
# complex. OFE-Go's internal/datametadata uses the same pattern.
my regex title-number { <[+-]>? [ <[0..9]>+ '.'? <[0..9]>* | '.' <[0..9]>+ ] [ <[eE]> <[+-]>? <[0..9]>+ ]? }

# A "# TITLE "text" posx posy" line: the text in one pair of quotes (it may
# hold commas and markup, not a quote), then the title's position, two
# numbers. Both engines split the line at its quotes: OFE-Raku stopped
# with an error on a title without them, OFE-Go lost it.
sub valid-title(Str:D $line --> Bool:D) {
    my @parts = $line.split('"');
    return False unless @parts.elems == 3;
    my @words = @parts[2].words;
    so @words.elems >= 2 && @words[0] ~~ /^ <&title-number> $/ && @words[1] ~~ /^ <&title-number> $/
}

sub validate-data-metadata(Str:D $source, Str:D $contents, Str :$t) is export {
    for $contents.lines.kv -> $i, $line {
        if $line ~~ /^ \h* '#' \h* TITLE <?before [\h | '=' | $]>/ {
            die "$source:{ $i + 1 }: # TITLE must be \"text\" posx posy, e.g. # TITLE \"Run 1, sample A\" 0.5 0.9"
                unless valid-title($line);
            next;
        }
        next unless $line ~~ /^ \h* '#' \h* (DATA|TAG|XAXIS|YAXIS) <?before [\h | '=' | $]>/;
        my $directive = ~$0;
        my $where = "$source:{ $i + 1 }";
        die "$where: # $directive does not allow commas" if $line.contains(',');
        if $directive eq 'DATA' && $t.defined &&
            $line ~~ /^ \h* '#' \h* DATA \h+ (<-[\s=]>+) \h* '='/ && ~$0 ne $t {
            die "$where: # DATA variable \"$0\" does not match engine T \"$t\"";
        }
    }
}
