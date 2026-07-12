# cryoetsim-generator

Simulation pipeline for generating **CryoETSim**, a synthetic cryo-electron
tomography dataset of protein mixtures with systematically varied defocus,
sample thickness, and molecular crowding. Built on top of
[cryotomosim (CTS)](https://github.com/carsonpurnell/cryotomosim_CTS) and
[EMIODist2](https://github.com/rbehrouzi/emtoolbox) (bundled with CTS as
its .mrc read/write dependency). Used to generate the training data for
[CryoSiam](https://github.com/frosinastojanovska/cryosiam).

Everything is driven by a single JSON config file — edit the paths and
simulation parameters, then run one command.

## Repo layout

```
cryoetsim-generator/
├── config.example.json     # copy this to config.json and edit
├── run_pipeline.sh          # the one command you run
├── get_config.py            # helper used by run_pipeline.sh
├── matlab/
│   └── simulate_dataset.m   # model + tilt series + CTF/noise, per tomogram
└── python/
    └── organize_simulated_dataset.py   # collects output into final dataset
```

## What it does

For each tomogram, `simulate_dataset.m`:

1. builds a 3D model by placing particles (membrane proteins, target
   particles, other proteins, DNA filaments, small particles) into a
   crowded volume with CTS,
2. simulates the tilt series through that model,
3. immediately applies CTF convolution and electron-dose noise to the same
   tilt series.

Steps 1–3 happen together per tomogram in one loop, so nothing needs to be
rediscovered from folder names afterward.

`organize_simulated_dataset.py` then reconstructs tomograms from the tilt
series (via IMOD's `tilt`/`trimvol`), builds ground-truth label volumes
from the configured label mapping, and copies everything into the final
dataset folders (noisy tomograms, clean tomograms, semantic maps, instance
maps, ground truth). It supports three `--stage` modes (`prepare`,
`labels`, `all`) since `organize.label_mapping` can't be filled in until
you've seen at least one real run's raw output — see Usage below.

## Setup

Requires MATLAB (tested on R2019b), [IMOD](https://bio3d.colorado.edu/imod/)
(for the `tilt`/`trimvol` reconstruction step), and Python 3 with `mrcfile`,
`numpy` installed (`pip install mrcfile numpy`).

**1. Get CTS and EMIODist2.** These are the two dependencies the MATLAB
simulation code calls into — clone them somewhere on your system:

```bash
git clone https://github.com/carsonpurnell/cryotomosim_CTS.git
git clone https://github.com/rbehrouzi/emtoolbox.git
```

Note the paths you cloned them to — you'll point `config.json` at them in
the next step.

**2. Clone this repo and create your config:**

```bash
git clone <this-repo>
cd cryoetsim-generator
cp config.example.json config.json
```

**3. Edit `config.json`.** Below is a full walkthrough of every field —
no CS/EM-simulation background assumed.

### `paths` — where things live on disk

| Field          | What it is                                                                                                                                        |
|----------------|---------------------------------------------------------------------------------------------------------------------------------------------------|
| `cts_software` | Folder where you cloned CTS (step 1).                                                                                                             |
| `emtoolbox`    | Folder where you cloned EMIODist2 (step 1).                                                                                                       |
| `results_dir`  | Where the raw, unorganized simulation output gets written (one subfolder per tomogram). This can get large — make sure there's enough disk space. |

### `paths.templates` — your particle "ingredients"

CTS builds each tomogram by taking real atomic structures and placing
copies of them into a 3D volume, like scattering objects into a box.

**What are `.pdb`/`.cif` files?** They're plain-text files that describe
the 3D position of every atom in a molecule (a protein, a protein
complex, a piece of DNA/RNA) — essentially a structural "blueprint,"
determined experimentally (X-ray crystallography, single-particle
cryo-EM, NMR) or predicted computationally (e.g. AlphaFold). `.pdb` is
the older/legacy format, `.cif` (specifically "mmCIF") is the modern
replacement — CTS accepts either, and there's no practical difference for
this pipeline. You don't need to convert or preprocess them in any way;
just drop the raw files you download into the right folder.

**Where to get them:**

- **[RCSB PDB](https://www.rcsb.org)** — the primary public archive of
  experimentally determined structures. Search for your
  protein/complex of interest, and download the `.pdb` or `.cif` file
  directly from its entry page. This is almost certainly where your
  `target_particles` structures should come from.
- **[AlphaFold DB](https://alphafold.ebi.ac.uk)** — if no experimental
  structure exists for your target, you can use an AlphaFold-predicted
  model instead (downloadable as `.pdb` or `.cif`). Keep in mind
  predicted structures, especially of large complexes, may be less
  accurate than an experimental one.
- **A curated diverse set for background "clutter"** — for
  `other_proteins`, you generally want many different structures
  (dozens+) so the simulated crowding looks realistic and diverse rather
  than repetitive. [TomoTwin](https://github.com/MPI-Dortmund/tomotwin-cryoet)
  curated ~100+ structures from the PDB specifically for this kind of
  cryo-ET simulation use case (spanning a wide range of sizes, from
  ~30 kDa to several MDa) — a convenient starting point if you don't
  want to hand-pick your own background set. See their paper/repo for
  the specific list.
- **DNA/filaments** — search the PDB for nucleic-acid or
  filament-specific entries (e.g. actin, microtubules, chromatin/DNA
  structures) for `dna_filaments`.

**How the folders are configured.** `paths.templates` is a **list**, not a
fixed set of named fields — each entry is `{"name": ..., "dir": ...}`, and
every `.cif`/`.pdb` file found in that folder is used (you don't list
individual files, just point `dir` at the right folder):

```json
"templates": [
{"name": "membrane_proteins", "dir": "/path/to/membrane_proteins"},
{"name": "target_particles", "dir": "/path/to/your_targets"},
{"name": "other_proteins", "dir": "/path/to/background_set"},
{"name": "dna_filaments", "dir": "/path/to/filaments"},
{"name": "little_particles", "dir": "/path/to/small_particles"}
]
```

`name` is just a human-readable label (it doesn't affect behavior) — what
matters is the **order and count** of entries, because CTS pairs each
template layer with a placement-attempt count from `simulation.iters` by
position: the first `templates` entry uses `iters[0]` placement attempts,
the second uses `iters[1]`, and so on. **`templates` and `iters` must
therefore have exactly the same length** — `simulate_dataset.m` checks
this explicitly and stops with a clear error if they don't match, rather
than letting CTS fail confusingly deeper in.

This means the number of particle categories is entirely up to you: to
drop DNA filaments from the mixture entirely, delete that entry from
`templates` *and* the corresponding entry from `iters`; to add a 6th
category, add one entry to each. There's no fixed "5 categories" built
into the code — the 5 below are just a reasonable starting set:

| Typical role        | What goes here                                                                                                                                    |
|---------------------|---------------------------------------------------------------------------------------------------------------------------------------------------|
| `target_particles`  | The specific protein(s)/complex(es) you actually want the model to learn to detect — your structure(s) of interest.                               |
| `other_proteins`    | Other proteins to fill out the crowded cellular background (distractor/context molecules that aren't the target, e.g. from the TomoTwin PDB set). |
| `dna_filaments`     | DNA/filament-like structures, if you want those present.                                                                                          |
| `membrane_proteins` | Proteins that get embedded in the membrane/vesicle CTS generates (see `mem_range` below).                                                         |
| `little_particles`  | Small particles/molecules (e.g. ribosomal subunits, small complexes) added for additional crowding realism.                                       |

If you want a category present but empty (e.g. no DNA in this particular
mixture), point its `dir` at an existing-but-empty folder rather than
removing the entry — or just remove both the `templates` entry and its
matching `iters` value together, per the rule above.

### `organize` — where the finished dataset goes

Note this is a **top-level** config section (`organize`), a sibling of
`paths` and `simulation` — not nested inside `paths`.

| Field            | What it is                                                                                                                                                                                                                                                                                                                                                                                                                                   |
|------------------|----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| `dataset_name`   | Prefix used for every output subfolder, e.g. `"protein_mixture"` produces `protein_mixture_noisy`, `protein_mixture_without_noise`, `protein_mixture_semantic`, `protein_mixture_instance`, and `protein_mixture_gt` under `output_root`. Change this to whatever fits the dataset you're actually generating — nothing else needs to change, since every other output path is derived from this + `output_root`, not configured separately. |
| `tomosim_parent` | The `tomosim` subfolder that CTS actually creates inside `results_dir` — this is where the organize step looks for raw output. **Must exactly equal `paths.results_dir` + `/tomosim`** — if these two ever drift apart (e.g. you change one but not the other), the organize step will silently look in the wrong place.                                                                                                                     |
| `output_root`    | The parent folder for the final, organized dataset — every `<dataset_name>_*` subfolder (noisy, without_noise, semantic, instance, gt) gets created under here automatically.                                                                                                                                                                                                                                                                |
| `label_mapping`  | See below.                                                                                                                                                                                                                                                                                                                                                                                                                                   |

**`label_mapping`** — CTS assigns each particle type a numeric ID in the
order it placed them, which will differ between runs/template sets. This
mapping translates those raw, run-specific IDs into a fixed, consistent
set of class labels you define (e.g. "raw ID 174 is always class 3" —
maybe "ribosome" in your labeling scheme). Any raw ID *not* listed in the
mapping defaults to class `0` (background). You'll need to inspect your
own simulation output once to figure out which raw IDs correspond to
which particle types, then fill in this mapping accordingly — it's
specific to your particular set of template files.

### `simulation` — tomogram batch settings

| Field                    | What it is                                                                                                                                                                                                                     |
|--------------------------|--------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| `seed`                   | Random seed. Keeping this fixed means re-running the pipeline reproduces the exact same tomograms — useful for debugging. Change it to get a different random batch.                                                           |
| `tomo_start`, `tomo_end` | Which tomogram numbers to generate, inclusive (e.g. `1` to `100` generates 100 tomograms, numbered accordingly). **Recommendation:** set this to `1`–`2` for your first run, check that the output looks right, then scale up. |

### `simulation` — imaging/microscope settings

These mimic real electron microscope and data-collection settings — if
you've collected cryo-ET data before, these should feel familiar. All of
them get passed straight through to CTS's own `param_simulate`.

| Field           | What it is                                                                                                                                                                                                                                                                                                                                                                                    | Typical value                                                |
|-----------------|-----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|--------------------------------------------------------------|
| `pix_size`      | Pixel size in Ångströms — should match (or approximate) the pixel size of your real data, since this controls the effective resolution of the simulated tomogram.                                                                                                                                                                                                                             | e.g. `6.8` Å/px for a binned cryo-ET dataset                 |
| `voltage`       | Microscope accelerating voltage, in kV.                                                                                                                                                                                                                                                                                                                                                       | `300` for most modern cryo-ET microscopes (e.g. Titan Krios) |
| `aberration`    | Spherical aberration (Cs) of the microscope, in mm — a fixed property of the microscope's electron optics, not something you choose per-experiment.                                                                                                                                                                                                                                           | `2.7` mm is standard for most Krios-class instruments        |
| `sigma`         | An internal CTF "envelope" parameter controlling how sharply image contrast decays at high resolution (finer detail). Unless you know your specific microscope's calibrated value, leave at the default.                                                                                                                                                                                      | `0.9`                                                        |
| `defocus_range` | `[min, max]` defocus in micrometers (μm), randomly chosen per tomogram. Negative = underfocus (standard for cryo-EM/ET). More negative (further from 0) means more contrast but lower resolution; closer to 0 means the opposite. Varying this across your dataset (rather than using one fixed value) is what teaches a downstream network to be robust to defocus differences in real data. | `[-5, -2]`                                                   |
| `tilt`          | `[min, step, max]` in degrees describing the tilt series — e.g. `[-60, 3, 60]` collects images every 3° from −60° to +60°. Matches how you'd program a real tilt series on the microscope.                                                                                                                                                                                                    | `[-60, 3, 60]`                                               |
| `tiltscheme`    | Order in which tilt angles are acquired. `"symmetric"` alternates outward from 0° (mimicking a dose-symmetric collection scheme, the common real-world approach); alternatively you can supply a specific "flip angle" (a number) for a simple bidirectional scheme.                                                                                                                          | `"symmetric"`                                                |
| `dose`          | Total electron dose across the whole tilt series, in e⁻/Å². This is split across all the tilt images — higher dose gives a stronger signal but more radiation damage (see `raddamage` below), lower dose gives noisier, more realistic low-dose images.                                                                                                                                       | `120`                                                        |
| `raddamage`     | A scale factor (0 = off, 1 = "standard" amount) for how much simulated radiation/beam damage accumulates as the dose is used up over the tilt series — later tilt images degrade more than earlier ones, as happens in real data collection.                                                                                                                                                  | `1`                                                          |

### `simulation` — 3D model / crowding settings

These control how CTS builds the actual 3D arrangement of molecules
*before* any imaging simulation happens.

| Field          | What it is                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                          |
|----------------|-------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| `xy_size`      | `[width, height]` of the simulated volume, in pixels (so, together with `pix_size`, this sets the physical size of your simulated field of view).                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                   |
| `z_size_range` | `[min, max]` thickness of the tomogram along the beam direction (Z axis), in pixels, randomly chosen per tomogram — this simulates the natural variation in ice/sample thickness you'd see across a real dataset.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                   |
| `density`      | How crowded the volume is with particles, on CTS's own crowding scale (higher = more densely packed). `0.8` was found to work well and mimic realistic cellular crowding — see the CTS paper if you want to explore other values.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                   |
| `mem_range`    | `[min, max]` number of membrane/vesicle structures to generate per tomogram (randomly chosen), each of which can have `membrane_proteins` embedded in it.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                           |
| `iters`        | Controls how CTS builds up the model in "layers" — each attempt to place a structure into the volume is one "iteration," and CTS works through the volume one layer of placements at a time (placing a batch of structures, then trying again with what's left over, and so on). This field is a **list**, with **one number per layer**, e.g. `[3000, 10000, 10000, 10000, 10000]` means 5 layers, where the first layer gets 3000 placement attempts and each of the other 4 layers gets 10000. **The number of layers is the length of this list, and it must exactly match the number of entries in `paths.templates`** (see above) — layer *k* uses `iters[k]` placement attempts on `templates[k]`'s particle set. Change individual numbers to give a specific layer more or fewer chances to pack particles in tightly; more attempts generally means denser, more thoroughly packed models, at the cost of longer runtime. |

## Usage

`run_pipeline.sh` takes the step as its **first argument** (`simulate`,
`organize`, or `all`), followed by `-c config.json`:

```bash
./run_pipeline.sh simulate -c config.json
./run_pipeline.sh organize -c config.json
./run_pipeline.sh all -c config.json
```

There's no `--step` flag — it's a plain positional argument, and only
those three values are valid.

By default each step runs directly in your current shell — no cluster
required. It will `module load IMOD` / `module load MATLAB/2019b`
automatically if a module system is available (trying the common init
script locations first if `module` isn't already on your path — see the
comments in `load_modules()` in the script if you need to add another
location for your specific cluster), and just assumes IMOD/MATLAB are
already on `$PATH` if no module system is found at all.

**Why `simulate` and `organize` are separate steps:** `organize.label_mapping`
in the config can't be filled in until you've actually run a simulation —
it depends on raw particle-class IDs that CTS only assigns once it's
generated output. So the intended first-time workflow is:

1. Set `simulation.tomo_start`/`tomo_end` to a small range (e.g. 1–2) to
   sanity-check things first.
   ```bash
   ./run_pipeline.sh simulate -c config.json
   ```
2. Run the organize step's `prepare` stage — this reconstructs tomograms
   and copies everything except the ground-truth label volumes, so you
   don't need `label_mapping` filled in yet:
   ```bash
   ./run_pipeline.sh organize -c config.json --stage prepare
   ```
3. Inspect the `Atlas*.txt` file CTS produced (lists `background` then
   each particle-type name, in the same order as the raw class IDs) and
   fill in `label_mapping` in `config.json` accordingly.
4. Run the `labels` stage to build the ground-truth volumes now that
   `label_mapping` is known:
   ```bash
   ./run_pipeline.sh organize -c config.json --stage labels
   ```
5. Once you're happy with the result, set `tomo_start`/`tomo_end` to your
   real range and re-run — from here on `label_mapping` is already known,
   so `all` works fine for subsequent runs (which also runs `organize`
   with its default `--stage all`):
   ```bash
   ./run_pipeline.sh all -c config.json
   ```

### If you do have a SLURM cluster

```bash
./run_pipeline.sh all -c config.json --slurm -A myaccount -p mypartition --mem 200G --time 7-00:00:00
```

Each step is submitted with `sbatch` and the script **exits immediately**
once submission is done — it does not sit there blocking your terminal
while the job actually runs. For `all`, the `organize` job is chained
after `simulate` using SLURM's own `--dependency=afterok`, so it starts
automatically once `simulate` finishes successfully, without this script
needing to stay running to coordinate that. Check on progress the normal
way:

```bash
squeue -u $USER
```

Jobs are named `<name>_simulate` / `<name>_organize` so you can tell
them apart in `squeue` — by default `<name>` comes from your config
file's basename (`config.json` → `config_simulate`/`config_organize`),
or set your own with `-J`:

```bash
./run_pipeline.sh all -c config.json --slurm -A myaccount -p mypartition -J my_run
```

**Logs** go to `<results_dir>/logs/` (created automatically), as separate
stdout/stderr files per job: `<name>_simulate_<jobid>.out`/`.err` and
`<name>_organize_<jobid>.out`/`.err`. The script prints the exact paths
when it submits each job, and again in its final summary. Check the
`.err` file first if something went wrong — an empty `.err` with output
in `.out` usually means it's just running normally.

This is entirely optional — nothing about SLURM lives in the config file
or in the MATLAB/Python scripts themselves; it's just how
`run_pipeline.sh` chooses to launch the two commands. `--slurm` works the
same way with `simulate`/`organize`/`all` — e.g. `./run_pipeline.sh simulate -c config.json --slurm -A ... -p ...`.

## Calling the pieces individually

```bash
CONFIG="$(realpath config.json)"   # use an absolute path, since we cd below
(cd matlab && matlab -batch "simulate_dataset('$CONFIG')")
python3 python/organize_simulated_dataset.py --config config.json
```

(`simulate_dataset.m` is called from inside `matlab/`, matching how the
original scripts always ran with `cd` into the scripts folder before
calling MATLAB — this avoids any difference in MATLAB's toolbox path
resolution that `addpath` from a different working directory could
introduce.)