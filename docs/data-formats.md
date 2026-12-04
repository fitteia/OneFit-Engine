# Data formats

OneFit-Engine accepts raw experimental data and reusable engine
descriptions. Import behavior varies by format.

## Plain text

Files with `.dat` or `.txt` extensions contain whitespace-separated numeric
columns. The common forms are:

```text
x y
x y ey
```

The third column, when present, is the uncertainty in `y`. Fixtures under
`t/1/` and `t/3/` demonstrate accepted plain-text input.

Use `--data-labels` when imported blocks need explicit labels.

## ZIP archives

ZIP files can contain supported raw data files. The import layer extracts
them into a temporary folder of its own (removed afterwards, so nothing in
the folder you run from is overwritten or left behind) and normalizes their
contents into the fit work directory. Subfolders inside the archive are
ignored: two entries with the same name (`a/d.dat`, `b/d.dat`) give a note
and only the last one is used. A `--sef-R1-file` may be inside the ZIP too.
Keep archive member names simple and avoid unrelated files.

`--zip-to` is different: it packages fit *output*, not input - see
[output and archives](output-and-archives.md).

## JSON and SAV

`.json` and `.sav` files are engine descriptions containing data,
parameters, functions, and fit settings.

```bash
onefite convert input.sav output.json
onefite convert input.json output.sav
onefite fit saved-fit.json
onefite plot saved-fit.sav
```

Conversion direction is inferred from the filename extensions (whichever
side contains `json` is treated as JSON; anything else is treated as the
legacy CGI-encoded `.sav` format). `convert` uses `/tmp` as its work
directory unless `--work-folder` is given.

## Stelar formats

The import layer recognizes Stelar `.sdf`, `.sef`, and `.hdf5` inputs.
Relevant controls include:

- `--R1` to import R1 rather than Mz data, where supported;
- `--sef-R1-file=FILE` to supply frequencies for `.sef` import;
- `--zw`/`--zone-window=start,end` to restrict a `.sdf` zone's own
  per-tau-step averaging window (0-based, `end` means the last point)
  instead of the full window;
- `--gfilt=N` to smooth imported data with a Gaussian filter;
- `--fit-if`/`--plot-if` to keep only the data rows matching a condition
  (see [Filtering data rows](#filtering-data-rows)).

Instrument formats supply their own errors; `--set-err` does not apply to
IST-FFC, SEF, or HDF5 imports.

A compressed HDF5 example ships at
`examples/command-line/test-data/C12-60.zip`.

## IST-FFC

`create` supports `--ist-ffc-Mz`/`--ist-ffc` for importing Mz data - it's
the only command that has this option. `--R1` (available on `create` and
the expression form of `fit`) is used for field-cycling R1 imports instead.
None of these apply when re-fitting an existing JSON/SAV description, since
the import step has already happened.

## Setting or deriving uncertainties

For ordinary text inputs, `--set-err`/`--err` accepts several forms:

```text
1.0
1%
10x
x10/100
std
2*std
50% std
std split at 5
avg
0.1*avg
10% avg
10% avg split at 10.5
```

`std` is the standard deviation of y and `avg` the average of |y|, both used
as a constant error; in front of them, `N*` takes N times the value and `N%`
N% of it (`0.1*avg` is `10% avg`). Any other value is refused. Verify derived errors on a small data set before
relying on them.

## Filtering data rows

`--fit-if='CONDITION[,STEP]'` keeps, in each block, only the data rows for
which CONDITION holds, taking every STEP-th of them (STEP defaults to 1);
`--plot-if` does the same for the plots. CONDITION uses the row's columns
`c1` (x), `c2` (y) and `c3` (error) with arithmetic (`+ - * / % **`),
comparisons, `and`/`or`/`not` (or `&&`/`||`/`!`) and the functions `abs`,
`int` (truncates), `sqrt`, `log` (natural), `log10`, `exp`, `sin`, `cos` and
`atan2(y, x)`:

```bash
onefite fit MODEL C12-60.zip --fit-if='c1>0.001 and c1<1'
onefite fit MODEL data.sdf --fit-if='log10(c1)>-2,2'
```

A fit of data files writes the condition into the header of each block it
imports (`# fit if CONDITION`): OneFit's own `# DATA` files, the Stelar
HDF5/SDF and IST-FFC imports, and an ordinary column file too, under the
`# DATA dum = N` / `# TAG = NAME` header the fit writes for it (N: the file's
number, or `--data-label`'s value). A block can also carry that line itself,
which a fit of data files leaves alone. `log` of a number up to 0 and `sqrt` of a
negative one stop the fit with an error, as in Perl; a step that is not a
whole number of at least 1 makes the block ignore its condition, with a
warning.

Re-fitting a saved fit (`onefite fit ENGINE.json|.sav`), the value may start
with the blocks it is for, in `--selected-dataset`'s syntax, then `:`:

```bash
onefite fit run.json --fit-if='c1<5'                 # every block
onefite fit run.json --fit-if='#1-#3,T300:c1<5,1'    # those blocks
onefite fit run.json --fit-if='T300:'                # T300: no condition
```

A block that already has a condition of its own keeps it, with a warning
naming it, unless the list names that block: naming it replaces the
condition, and a name with no condition after the `:` removes it. To choose
which blocks are fitted at all, use `--selected-dataset` (see
[fitting](fitting.md#selecting-data-blocks)).

## Format safety

Treat imported files as trusted input. Fit descriptions can carry embedded
model code (`AuxCode`), and both the CLI and the HTTP service write
uploaded/imported files to disk and invoke the fitting tools on them - see
[security](security.md).
