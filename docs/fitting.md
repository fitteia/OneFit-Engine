# Fitting workflows

## Choose a command form

### Create without fitting

```bash
onefite create 'y(x,a,b)=a+b*x' data.dat --save-to=definition.json
```

`create` imports data, parses and compiles the model, and saves or prints
an engine description. It does not run MINUIT.

### Fit an expression and raw data

```bash
onefite fit 'y(x,a,b)=a+b*x' data.dat --save-to=result.json
```

This form supports data-import controls, auxiliary code, aliases, and
dynamic model overrides.

### Refit a saved description

```bash
onefite fit result.json --fit-methods='simp scan min minos'
```

This form supports `--export` and `--individual`, but raw-data import
options are already baked into the description. It creates a ZIP package by
default.

### Plot without fitting

```bash
onefite plot result.json --autoxy
```

Every parameter is written to the `.par` file as fixed before this
re-evaluates and re-plots the model, so it genuinely never optimizes
anything - previously any parameter still marked free in the saved
description was silently re-optimized here too, which this "without
fitting" title never actually described.

## Selecting data blocks

By default, a run reads the blocks selected by the file's `Tags` values.
`SelectedDataSet` in an existing JSON or SAV file is retained as metadata and
does not change this default. To request a temporary subset, pass
`--selected-dataset` (also available as `--sds`):

```bash
onefite fit experiment.json --individual --selected-dataset='20kHz_1,40kHz_1'
onefite plot experiment.json --selected-dataset='#1-#4,#7'
```

TAG selectors match the block's `TAG` exactly. Positional selectors use `#N`
or `$N` with one-based source-file order; inclusive ranges such as `#1-#4`
are supported. This avoids ambiguity when a TAG itself is numeric. Selectors
may be mixed. The override is local to that command, so
concurrent runs do not share selection state.

### Randomize starting parameters

```bash
onefite random 'y(x,a:0[-10<10],b:0[-10<10])=a+b*x' data.dat --global
```

`onefite random` assigns a random value within each bounded parameter's
range, fixes those parameters, and runs the resulting model. It supports
fewer controls than `fit` - notably no `--fit-methods`, `--aux-code`,
`--archive`, or dynamic overrides, and its "skip plotting" flag is spelled
`--inp`/`--no-plot` rather than `fit`'s `--np`/`--no-plot`. Consult
`onefite --help`/`onefite man` for the exact, current option list.

### Which options apply to which form?

`create`, `random`, and both forms of `fit` share most of their
data-scaling and workspace options (`--autox`/`--logx`/etc.,
`--work-folder`), but diverge in real ways beyond what's listed above - for
example `create` and the expression form of `fit` share `--SymbSize`,
`--zone-window`, `--gfilt`, and `--set-err`, none of which apply once you're
re-fitting a saved file. Don't assume an option that works on one form
works on all of them; `onefite man` documents each command's actual
signature.

## MINUIT methods

The default method sequence for new definitions is:

```text
simp scan min minos
```

Override it with a whitespace-separated list:

```bash
--fit-methods='simp min minos'
```

Methods run in the specified order. Dropping `minos` specifically loses
its (slower, but more reliable) asymmetric parameter-error estimates -
keep it in the sequence for anything but a quick exploratory fit. It's
sometimes dropped for large hybrid/MIXED fits to keep per-worker runtime
down; see [Hybrid/MIXED](#hybridmixed) below.

## Fitting modes

### Individual

Each data set is fitted independently. This is the default for ordinary
multi-file fitting. When loading a saved file, `--individual` forces this
mode.

### Global

```bash
onefite fit MODEL sample-*.dat --global
```

Global fitting minimizes a shared objective over all selected data sets.
Available on `create`, `random`, and both forms of `fit`.

### Hybrid/MIXED

```bash
onefite fit MODEL sample-*.dat --hybrid --workers=2 --fit-methods='simp scan min'
```

Hybrid mode expands the parameter list and fits all blocks together.
`minos` re-minimizes for each free parameter to find asymmetric errors, so
its cost can grow substantially with that expanded list. The separate
`mixed.h` mechanism can also run fits per block. Dropping `minos` (as
above) can keep exploratory runs faster; add it back
(`--fit-methods='simp scan min minos'`, the default) when you need its
asymmetric error estimates. MIGRAD (`min`) still estimates symmetric errors.

Hybrid mode implies global fitting. Parameters aren't tagged
global/individual/hybrid individually - which ones vary per data set is
decided by their **name ending in an underscore** (`Minf_`, `T11_`, ...);
everything else stays shared. That naming convention only takes effect
in hybrid mode. The project's `t/12/p96.json` fixture fits its
underscore-named parameters independently per data set in hybrid mode,
but shares them under plain Global fitting. The `--hybrid` flag is only
available on `fit` (either form), not `create` or `random`.

A saved JSON can select hybrid fitting itself:

```json
"FitType": "Hybrid"
```

`onefite fit model.json` then enables hybrid parameter expansion without
`--hybrid`. Explicit `--hybrid`, `--global` or `--individual` takes priority
over the saved mode; when flags are combined, the existing priority is
Hybrid, then Global, then Individual. `--save-to=result.json` records
`"FitType": "Hybrid"` for hybrid runs, with the original model and parameter
names restored. Reopening that result keeps hybrid mode. Older files with
`Global`, `Individual`, or no `FitType` keep their existing behaviour. These
rules are the same in OFE-Raku and OFE-Go.

If every parameter name ends in `_`, every parameter has its own copy per
block; no parameters remain shared. With P such parameters and B blocks,
there are P × B parameter slots (fixed/free status still applies).

Separately, if a model's auxiliary C code (`--aux-code`) includes the
project's `mixed.h` helper and follows its convention (a parameter
literally named `MIXED`, fixed to 1, as the function's *last* parameter),
that per-data-set behavior can also happen under plain `--global`, without
`--hybrid` - `mixed.h` checks that last parameter's value inside your
compiled C code, independently of `onefite`'s own `--hybrid` handling.
That's only relevant for hand-written AuxCode; ordinary model expressions
should use `--hybrid` plus the naming convention above. Validate a mixed
model against a known result before increasing parallelism. See
[model expressions](model-expressions.md#individual-global-and-mixed-parameters).

## Parallel execution

Parallel fitting of hybrid/mixed data blocks is enabled by default.

```bash
--workers=4
--no-parallel
```

A positive worker count sets `ONEFITE_WORKERS`; `--no-parallel` sets
`ONEFITE_NO_PARALLEL=1` for the current process. Both only affect `fit`.

## Parallel fits

Several independent fits run in parallel when every argument of `fit` is a
complete fit: a saved `.json`/`.sav`, a packed `'#alias,data1.dat[,data2.dat]'`
(a comma inside a file name is written `\,`), or `@FILE`, a jobs file with one
fit per line - a saved fit, or a model and its data files, separated by TABs,
then that fit's own options in further TAB fields, one per field (blank lines
and `#!` lines are ignored). Relative paths in a jobs file are relative to its
own folder.

```text
#2exp	d1.dat	d2.dat	--hybrid
#2exp	d1.dat	d2.dat	--global
#2exp	d1.dat	--individual
#2exp	d2.dat	--individual
y(x,A:1,k:1)=A*exp(-k*x)	d1.dat	--fit-methods=simp min
run1.json	--#T11_=1e-5
```

A line's options replace the same options given for the whole batch, for that
fit only. A line naming a fit mode (`--hybrid`, `--global`, `--individual`)
replaces the batch's fit mode, and its fit's name ends in `-hybrid`, `-global`
or `-individual` - so the example compares a hybrid and a global fit of
`d1.dat` + `d2.dat` with separate fits of each, in one batch. Where the fits'
files go (`--work-folder`, `--save-to`, `--zip-to`, `--jobs`) is for the whole
batch, and a line can't set it.

```bash
onefite fit run1.json run2.json run3.json --hybrid
onefite fit '#1exp,d1.dat' '#2exp,d1.dat' '#2exp,d2.dat' --save-to={name}.json
onefite fit @fits.txt --jobs=2 --wf=results
```

A single packed argument, `onefite fit '#2exp,d1.dat'`, is the ordinary
`onefite fit '#2exp' d1.dat`.

- The fits run `--jobs` at a time (default: the number of CPUs), each as its
  own `onefite fit` in the current folder, so relative paths and
  `./aliases.json` resolve as for one fit.
- Each fit's output goes to its own folder `NAME/` of a new
  `WORK-FOLDER/batch-YYYYmmdd-HHMMSS/`: NAME is the saved fit's name, or the
  alias and first data file (`2exp-d1`), with `-2`, `-3` for repeats. Its
  console output is in `NAME/onefite.log`; one line per fit is printed as it
  finishes.
- `batch.json` in the batch folder records each fit: its state (queued,
  running, done, failed, stopped), exit status, chi2, time, its own options
  and fit mode (`options`, `mode`), and where its
  `All.pdf`, `All.mp4`, zip, plots and saved result actually are (relative to
  the batch folder; `null` when missing).
- Every other option applies to every fit. `--save-to` and `--zip-to` need a
  `{name}` pattern (`--save-to={name}.json` writes `NAME/NAME.json`);
  `--export`, `--archive` and `--define-alias` are refused.
- Unless `--workers` or `--no-parallel` is given, each fit gets
  `ONEFITE_WORKERS` = CPUs / (fits running at once).
- A failed fit does not stop the others. Ctrl-C (or SIGTERM) stops the running
  fits and everything they started, and starts no more. The exit status is 0
  when every fit succeeded, 1 when any failed, 130 when stopped.

## RAM-backed work

`--use-ramdisk` stages supported fits in a RAM-backed filesystem (`/dev/shm`
on non-macOS systems; a mounted RAM disk on macOS). This can improve
I/O-intensive fits but consumes memory and is not durable. Save or archive
required output before shutdown.

## Data and quality controls

- `--remove-outliers=2`, `2..5`, or `1,3,5` removes selected points: a bare
  number N removes the N worst-fitting points of each block (`0` removes
  none, the same fit as without it). The refit keeps each remaining point's
  own error (10% errors stay 10% of y); one common factor per block then
  rescales the errors so that chi-square is close to the degrees of
  freedom. It requires visual inspection, thus plots: with `--no-plot` the
  fit stops with a message.
- `--reduced-chi2` recalculates parameter errors for a reduced chi-square
  close to the number of degrees of freedom.
- `--error-bars` includes error bars in fit output and plots.
- `--pearson-correlation`/`--R2` calculates a Pearson quality coefficient.
- `--print-columns='2,a,a+1'` stores selected result columns.

These controls affect scientific interpretation. Record them with the fit
description or archive entry.

## Plot controls

```bash
--autox --autoy
--autoxy
--logx --logy
--logxy
--Num=200
--SymbSize=1.5
--no-plot
--mp4
```

`--mp4` converts `All.pdf` using the installed `pdf2mp4` helper and
requires the external PDF/video toolchain.

## Saving and packaging

```bash
--save-to=result.json
--zip-to=result.zip
--archive
```

`--save-to` writes a reusable engine description. `--zip-to` packages the
work directory. `--archive` records the command and associated data in
OFE's history. See [output and archives](output-and-archives.md).
