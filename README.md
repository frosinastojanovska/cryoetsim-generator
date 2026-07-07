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
maps, ground truth, particle densities).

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

| Field | What it is |
|---|---|
| `cts_software` | Folder where you cloned CTS (step 1). |
| `emtoolbox` | Folder where you cloned EMIODist2 (step 1). |
| `results_dir` | Where the raw, unorganized simulation output gets written (one subfolder per tomogram). This can get large — make sure there's enough disk space. |

### `paths.templates` — your particle "ingredients"

CTS builds each tomogram by taking real atomic structures (`.cif`/`.pdb`
files — the same kind of file you'd download from the PDB) and placing
copies of them into a 3D volume, like scattering objects into a box. Each
field below is a folder of such files, and each folder plays a different
"role" in the mixture:

| Field | What goes here |
|---|---|
| `target_particles_dir` | The specific protein(s)/complex(es) you actually want the model to learn to detect — your structure(s) of interest. |
| `other_proteins_dir` | Other proteins to fill out the crowded cellular background (distractor/context molecules that aren't the target, e.g. from the TomoTwin PDB set). |
| `dna_filaments_dir` | DNA/filament-like structures, if you want those present. |
| `membrane_proteins_dir` | Proteins that get embedded in the membrane/vesicle CTS generates (see `mem_range` below). |
| `little_particles_dir` | Small particles/molecules (e.g. ribosomal subunits, small complexes) added for additional crowding realism. |

Every `.cif` and `.pdb` file in each folder is used — you don't list
individual files, just point each field at the right folder. Leave a
folder's contents empty if you don't want that category represented (e.g.
no DNA in your mixture) — just make sure the folder itself still exists.

### `paths.organize` — where the finished dataset goes

| Field | What it is |
|---|---|
| `tomosim_parent` | The `tomosim` subfolder that CTS creates inside `results_dir` — this is where the organize step looks for raw output. Only change this if you changed `results_dir`. |
| `semantic_dir` | Where per-voxel "what protein is this?" label maps go. |
| `gt_dir` | Where the final ground-truth label volumes go (after remapping through `label_mapping`, see below). |
| `output_root` | The parent folder for the final, organized dataset — subfolders for noisy tomograms, clean tomograms, semantic maps, instance maps, and particle densities all get created under here. |
| `label_mapping` | See below. |

**`label_mapping`** — CTS assigns each particle type a numeric ID in the
order it placed them, which will differ between runs/template sets. This
mapping translates those raw, run-specific IDs into a fixed, consistent
set of class labels you define (e.g. "raw ID 174 is always class 3" —
maybe "ribosome" in your labeling scheme). Any raw ID *not* listed in the
mapping defaults to class `0` (background). You'll need to inspect your
own simulation output once to figure out which raw IDs correspond to
which particle types, then fill in this mapping accordingly — it's
specific to your particular set of template files. Because of this,
`label_mapping` is left blank (or with placeholder/previous values) until
*after* you've run the simulate step once — see the two-step workflow
under [Usage](#usage) below.

### `simulation` — tomogram batch settings

| Field | What it is |
|---|---|
| `seed` | Random seed. Keeping this fixed means re-running the pipeline reproduces the exact same tomograms — useful for debugging. Change it to get a different random batch. |
| `tomo_start`, `tomo_end` | Which tomogram numbers to generate, inclusive (e.g. `1` to `100` generates 100 tomograms, numbered accordingly). **Recommendation:** set this to `1`–`2` for your first run, check that the output looks right, then scale up. |

### `simulation` — imaging/microscope settings

These mimic real electron microscope and data-collection settings — if
you've collected cryo-ET data before, these should feel familiar. All of
them get passed straight through to CTS's own `param_simulate`.

| Field | What it is | Typical value |
|---|---|---|
| `pix_size` | Pixel size in Ångströms — should match (or approximate) the pixel size of your real data, since this controls the effective resolution of the simulated tomogram. | e.g. `6.8` Å/px for a binned cryo-ET dataset |
| `voltage` | Microscope accelerating voltage, in kV. | `300` for most modern cryo-ET microscopes (e.g. Titan Krios) |
| `aberration` | Spherical aberration (Cs) of the microscope, in mm — a fixed property of the microscope's electron optics, not something you choose per-experiment. | `2.7` mm is standard for most Krios-class instruments |
| `sigma` | An internal CTF "envelope" parameter controlling how sharply image contrast decays at high resolution (finer detail). Unless you know your specific microscope's calibrated value, leave at the default. | `0.9` |
| `defocus_range` | `[min, max]` defocus in micrometers (μm), randomly chosen per tomogram. Negative = underfocus (standard for cryo-EM/ET). More negative (further from 0) means more contrast but lower resolution; closer to 0 means the opposite. Varying this across your dataset (rather than using one fixed value) is what teaches a downstream network to be robust to defocus differences in real data. | `[-5, -2]` |
| `tilt` | `[min, step, max]` in degrees describing the tilt series — e.g. `[-60, 3, 60]` collects images every 3° from −60° to +60°. Matches how you'd program a real tilt series on the microscope. | `[-60, 3, 60]` |
| `tiltscheme` | Order in which tilt angles are acquired. `"symmetric"` alternates outward from 0° (mimicking a dose-symmetric collection scheme, the common real-world approach); alternatively you can supply a specific "flip angle" (a number) for a simple bidirectional scheme. | `"symmetric"` |
| `dose` | Total electron dose across the whole tilt series, in e⁻/Å². This is split across all the tilt images — higher dose gives a stronger signal but more radiation damage (see `raddamage` below), lower dose gives noisier, more realistic low-dose images. | `120` |
| `raddamage` | A scale factor (0 = off, 1 = "standard" amount) for how much simulated radiation/beam damage accumulates as the dose is used up over the tilt series — later tilt images degrade more than earlier ones, as happens in real data collection. | `1` |

### `simulation` — 3D model / crowding settings

These control how CTS builds the actual 3D arrangement of molecules
*before* any imaging simulation happens.

| Field | What it is |
|---|---|
| `xy_size` | `[width, height]` of the simulated volume, in pixels (so, together with `pix_size`, this sets the physical size of your simulated field of view). |
| `z_size_range` | `[min, max]` thickness of the tomogram along the beam direction (Z axis), in pixels, randomly chosen per tomogram — this simulates the natural variation in ice/sample thickness you'd see across a real dataset. |
| `density` | How crowded the volume is with particles, on CTS's own crowding scale (higher = more densely packed). `0.8` was found to work well and mimic realistic cellular crowding — see the CTS paper if you want to explore other values. |
| `mem_range` | `[min, max]` number of membrane/vesicle structures to generate per tomogram (randomly chosen), each of which can have `membrane_proteins` embedded in it. |
| `iters` | Controls how CTS builds up the model in "layers" — each attempt to place a structure into the volume is one "iteration," and CTS works through the volume one layer of placements at a time (placing a batch of structures, then trying again with what's left over, and so on). This field is a **list**, with **one number per layer**, e.g. `[3000, 10000, 10000, 10000, 10000]` means 5 layers, where the first layer gets 3000 placement attempts and each of the other 4 layers gets 10000. **The number of layers is simply the length of this list** — add or remove entries to change the number of layers, and change individual numbers to give a specific layer more or fewer chances to pack particles in tightly. More layers/attempts generally means denser, more thoroughly packed models, at the cost of longer runtime. |

## Usage

**`label_mapping` can't be filled in ahead of time** — CTS assigns each raw
particle-type ID in the order it happens to place things, so you can only
learn which raw ID means what by looking at an actual simulation's
semantic maps. Because of that, the pipeline is meant to be run in two
steps, with a pause in between to edit `config.json`:

### Step 1 — simulate

```bash
./run_pipeline.sh -c config.json --step sim
```

Runs the MATLAB simulation/CTF step, then reconstructs tomograms and
copies everything into `output_root` **except** the final ground-truth
label volumes — including the raw (un-remapped) semantic maps in
`semantic_dir`. At the end it prints a reminder with a one-liner for
inspecting a semantic map, e.g.:

```bash
python3 -c "import mrcfile, numpy as np; print(sorted(np.unique(mrcfile.open('semantic_dir/sample_1.mrc', permissive=True).data.astype(int))))"
```

Use the unique raw IDs it prints to fill in `paths.organize.label_mapping`
in `config.json` (raw ID → your fixed class label), then move on to step 2.

Before committing to a full run, set `simulation.tomo_start`/`tomo_end` in
the config to a small range (e.g. 1–2) so this step (and your label
inspection) only has to deal with one or two tomograms.

### Step 2 — build ground truth

```bash
./run_pipeline.sh -c config.json --step labels
```

Once `label_mapping` is filled in, this builds the final ground-truth
label volumes in `gt_dir` from the semantic maps produced in step 1.
Nothing gets re-simulated or re-reconstructed.

### Already know your label_mapping?

If you're reusing a `label_mapping` from a previous run with the same
template set, you can run both steps back to back with `--step all`
(the default if `--step` is omitted):

```bash
./run_pipeline.sh -c config.json
```

### If you do have a SLURM cluster

Add `--slurm` (with `-A`/`-p`) to any of the above, e.g.:

```bash
./run_pipeline.sh -c config.json --step sim --slurm -A myaccount -p mypartition --mem 200G --time 7-00:00:00
./run_pipeline.sh -c config.json --step labels --slurm -A myaccount -p mypartition
```

Each step is submitted with `sbatch --wait` instead of running inline.
This is entirely optional — nothing about SLURM lives in the config file
or in the MATLAB/Python scripts themselves; it's just how
`run_pipeline.sh` chooses to launch the commands.

## Calling the pieces individually

```bash
matlab -batch "addpath('matlab'); simulate_dataset('config.json')"

# Step 1: reconstruct tomograms + organize files (no label_mapping needed yet)
python3 python/organize_simulated_dataset.py --config config.json --stage prepare

# ... inspect semantic_dir, fill in paths.organize.label_mapping ...

# Step 2: build ground-truth label volumes
python3 python/organize_simulated_dataset.py --config config.json --stage labels

# Or, if label_mapping is already known, do both at once:
python3 python/organize_simulated_dataset.py --config config.json --stage all
```