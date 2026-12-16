unit module OneFit::Engine::DataMetadata;

# Repairs OFE data headers before import or fitting reads them. Nothing is
# refused: a header the engines would misread is rewritten in what is
# fitted (the user's own file is left alone) and a one-line note says so.
# OFE-Go's internal/datametadata is the twin; t/35 has its cases.

# A plain decimal number (5e3, -0.5, .5, 20000) - no NaN, Inf, hex or complex.
my regex title-number { <[+-]>? [ <[0..9]>+ '.'? <[0..9]>* | '.' <[0..9]>+ ] [ <[eE]> <[+-]>? <[0..9]>+ ]? }
# a title-number that is also finite (1e999 is not); OFE-Go's plainNumber
sub plain-number(Str() $w --> Bool:D) { so $w ~~ /^ <&title-number> $/ && $w.Num.abs < Inf }
my regex data-line { ^ \h* '#' \h* DATA [ <[\h=]> | $ ] }

# The smallest x and largest y of the block's data rows (up to the next
# # DATA line), as written in the file; 0 0 without data.
sub block-corner(@block) {
    my ($x, $y, $xv, $yv);
    for @block -> $line {
        last if $line ~~ &data-line;
        my @f = $line.words;
        next unless @f >= 2 && plain-number(@f[0]) && plain-number(@f[1]);
        if !$x.defined || +@f[0] < $xv { ($x, $xv) = @f[0], +@f[0] }
        if !$y.defined || +@f[1] > $yv { ($y, $yv) = @f[1], +@f[1] }
    }
    $x.defined ?? ($x, $y) !! ('0', '0')
}

# Lays a title out as # TITLE "text" posx posy; Nil when it already is
# (one pair of quotes, two plain numbers after them).
sub repair-title(Str $head, Str $rest is copy, @block) {
    $rest .= trim;
    my ($text, $after) = $rest, '';
    my ($first, $last) = $rest.index('"'), $rest.rindex('"');
    if $first.defined && $last > $first {
        $text = $rest.substr($first + 1, $last - $first - 1);
        $after = $rest.substr($last + 1);
    }
    my @words = $after.words;
    my $placed = @words >= 2 && plain-number(@words[0]) && plain-number(@words[1]);
    return Nil if $placed && $rest.comb('"').elems == 2;
    @words = block-corner(@block) unless $placed;
    $head ~ ' "' ~ $text.subst('"', '', :g) ~ '" ' ~ @words.join(' ')
}

# Returns $contents with its metadata lines made readable by both engines:
#   - # DATA, # TAG, # XAXIS and # YAXIS: commas become spaces (the engines
#     split names and results on commas; "300,1" stays two values), but in
#     a DATA variable's name they are dropped (T,P is TP: a name is a word);
#   - # TITLE: laid out as "text" posx posy - the text quoted (inner quotes
#     dropped), a missing or non-numeric position replaced by the block's
#     smallest x and largest y, so the title sits inside its data;
#   - with :t (an engine description's T), each # DATA variable takes that
#     name (a saved fit of a mixed batch has "# DATA dum" blocks).
# Contents with nothing to repair come back unchanged.
sub repair-data-metadata(Str:D $source, Str:D $contents, Str :$t --> Str:D) is export {
    my @lines = $contents.subst(/\r\n?/, "\n", :g).split("\n");
    my $changed = False;
    for @lines.kv -> $i, $line {
        my $where = "$source:{ $i + 1 }";
        # the text after "=" (anything, so "# TITLE=Run 1" too) or after a
        # blank or quote
        if $line ~~ /^ (\h* '#' \h* TITLE) [ \h* '=' (.*) | (<[\h"]> .*)? ] $/ {
            with repair-title(~$0, ~($1 // ''), @lines[$i + 1 .. *]) -> $fixed {
                @lines[$i] = $fixed;
                $changed = True;
                note "$where: # TITLE read as { $fixed.trim }";
            }
            next;
        }
        next unless $line ~~ /^ \h* '#' \h* (DATA|TAG|XAXIS|YAXIS) <?before [\h | '=' | $]>/;
        my $directive = ~$0;
        if $line.contains(',') {
            my $fixed = $line;
            # a name is one word: T,P is TP (its values keep apart below)
            if $directive eq 'DATA' && $fixed ~~ /^ (\h* '#' \h* DATA \h+) (<-[=]>* ',' <-[=]>*?) (\h* '=')/ {
                $fixed = $0 ~ $1.Str.words.join.subst(',', '', :g) ~ $2 ~ $fixed.substr($/.to);
            }
            @lines[$i] = $fixed.subst(/\h* ',' <[\h,]>*/, ' ', :g).trim-trailing;
            $changed = True;
            note "$where: commas removed from # $directive";
        }
        if $directive eq 'DATA' && $t {
            if @lines[$i] ~~ /^ (\h* '#' \h* DATA \h+) (<-[\s=]>+) (\h* '=')/ && ~$1 ne $t {
                my $name = ~$1;
                @lines[$i] = $0 ~ $t ~ $2 ~ @lines[$i].substr($/.to);
                $changed = True;
                note "$where: # DATA variable \"$name\" taken as \"$t\", the fit's" unless $name eq 'dum';
            }
        }
    }
    $changed ?? @lines.join("\n") !! $contents
}
