unit module OneFit::Engine::DataMetadata;

sub validate-data-metadata(Str:D $source, Str:D $contents, Str :$t) is export {
    for $contents.lines.kv -> $i, $line {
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
