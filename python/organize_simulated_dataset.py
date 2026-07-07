import os
import json
import shutil
import mrcfile
import argparse
import numpy as np
from collections import ChainMap


def read_tomogram(filename):
    """Read a tomogram from MRC or REC file format and return the data as a numpy array."""
    with mrcfile.open(filename, permissive=True) as m:
        return m.data


def save_tomogram(file_path, data):
    """Save a numpy array as a tomogram in MRC or REC file format."""
    with mrcfile.new(file_path, data=data, overwrite=True) as m:
        return m.data


def make_tomograms(cfg):
    parent_path = cfg['organize']['tomosim_parent']
    dirs = os.listdir(parent_path)
    dirs = sorted(dirs, key=lambda x: int(x.split('_')[1]))
    for dir_name in dirs:
        dir_path = os.path.join(parent_path, dir_name)
        if not os.path.isdir(dir_path):
            continue
        sub_dir = [d for d in os.listdir(dir_path) if 'sim_dose' in d][0]
        sub_dir_path = os.path.join(dir_path, sub_dir)
        files_inside = os.listdir(sub_dir_path)

        model_path = os.path.join(sub_dir_path, [x for x in files_inside if x.startswith('0_model')][0])
        tilts_without_noise_path = os.path.join(sub_dir_path, [x for x in files_inside if x.startswith('1_tilt')][0])
        print(sub_dir_path)
        tilts_with_noise_path = os.path.join(sub_dir_path, [x for x in files_inside if x.startswith('3_dose')][0])
        tilt_angles_path = os.path.join(sub_dir_path, 'tiltangles.txt')
        temp_path = os.path.join(sub_dir_path, 'temp.mrc')

        model = read_tomogram(model_path)

        os.system(
            f"tilt -tiltfile {tilt_angles_path} -RADIAL 0.35,0.035 -width {model.shape[1]} "
            f"-thickness {model.shape[0]} {tilts_without_noise_path} {temp_path}")
        os.system(f"trimvol -rx {temp_path} {os.path.join(sub_dir_path, '5_tomogram.mrc')}")
        os.remove(temp_path)

        noisy_tilts = read_tomogram(tilts_with_noise_path)
        noisy_tilts = np.nan_to_num(noisy_tilts.copy(), 0)
        save_tomogram(tilts_with_noise_path, noisy_tilts)

        os.system(
            f"tilt -tiltfile {tilt_angles_path} -RADIAL 0.35,0.035 -width {model.shape[1]} "
            f"-thickness {model.shape[0]} {tilts_with_noise_path} {temp_path}")
        os.system(f"trimvol -rx {temp_path} {os.path.join(sub_dir_path, '5_noisy_tomogram.mrc')}")
        os.remove(temp_path)


def make_ground_truths(cfg):
    gt_path = cfg['organize']['gt_dir']
    semantic_path = cfg['organize']['semantic_dir']

    tomos = os.listdir(semantic_path)
    os.makedirs(gt_path, exist_ok=True)

    # JSON object keys are strings, so cast back to int for the mapping.
    raw_mapping = {int(k): v for k, v in cfg['organize']['label_mapping'].items()}
    mappings = ChainMap(raw_mapping, {key: 0 for key in range(206) if key not in raw_mapping})

    for tomo in tomos:
        tomo = os.path.basename(tomo)
        print(tomo)
        sem = read_tomogram(os.path.join(semantic_path, tomo)).astype(int)
        gt = np.vectorize(mappings.get)(sem)
        save_tomogram(os.path.join(gt_path, tomo), gt.astype(np.int16))


def organize_files(cfg):
    parent_path = cfg['organize']['tomosim_parent']
    output_root = cfg['organize']['output_root']

    noisy_dir = os.path.join(output_root, 'protein_mixture_noisy')
    clean_dir = os.path.join(output_root, 'protein_mixture_without_noise')
    semantic_dir = os.path.join(output_root, 'protein_mixture_semantic')
    instance_dir = os.path.join(output_root, 'protein_mixture_instance')
    density_dir = os.path.join(output_root, 'protein_mixture_densities')
    for d in (noisy_dir, clean_dir, semantic_dir, instance_dir, density_dir):
        os.makedirs(d, exist_ok=True)

    dirs = os.listdir(parent_path)
    dirs = sorted(dirs, key=lambda x: int(x.split('_')[1]))

    i = 1
    for dir_name in dirs:
        dir_path = os.path.join(parent_path, dir_name)
        if not os.path.isdir(dir_path):
            continue
        files_inside = os.listdir(dir_path)

        path = os.path.join(dir_path, [x for x in files_inside if x.startswith('densities')][0])
        shutil.copy(path, os.path.join(density_dir, f'sample_{i}.mrc'))

        sub_dir = [d for d in os.listdir(dir_path) if 'sim_dose' in d][0]
        defocus = int(sub_dir.split('defocus_')[1])
        print(f'sample_{i}, {defocus}')
        sub_dir_path = os.path.join(dir_path, sub_dir)
        files_inside = os.listdir(sub_dir_path)

        tomo_without_noise_path = os.path.join(sub_dir_path, "5_tomogram.mrc")
        tomo_with_noise_path = os.path.join(sub_dir_path, "5_noisy_tomogram.mrc")

        shutil.copy(tomo_without_noise_path, os.path.join(clean_dir, f'sample_{i}.mrc'))
        shutil.copy(tomo_with_noise_path, os.path.join(noisy_dir, f'sample_{i}.mrc'))

        path = os.path.join(sub_dir_path, [x for x in files_inside if x.startswith('atlas')][0])
        shutil.copy(path, os.path.join(semantic_dir, f'sample_{i}.mrc'))

        instance_files = [x for x in files_inside if x.startswith('instances')]
        if instance_files:
            path = os.path.join(sub_dir_path, instance_files[0])
            shutil.copy(path, os.path.join(instance_dir, f'sample_{i}.mrc'))
        else:
            print(f'sample_{i}: no instances file found, skipping instance copy')

        i += 1


def main():
    parser = argparse.ArgumentParser(description='Organize simulated protein-mixture tomogram datasets.')
    parser.add_argument('--config', required=True, help='Path to the pipeline JSON config file.')
    parser.add_argument(
        '--stage', choices=['prepare', 'labels', 'all'], default='all',
        help=(
            "Which part of the organize step to run. 'prepare' reconstructs "
            "tomograms and copies everything except the ground-truth label "
            "volumes (the raw, un-remapped semantic maps are included, so "
            "you can inspect them to build label_mapping). 'labels' only "
            "builds the ground-truth volumes from paths.organize.label_mapping "
            "-- run this after you've filled that mapping in. 'all' runs both "
            "(default; use this if you already know your label_mapping)."
        ))
    args = parser.parse_args()

    with open(args.config) as f:
        cfg = json.load(f)

    if args.stage in ('prepare', 'all'):
        make_tomograms(cfg)
        organize_files(cfg)
    if args.stage in ('labels', 'all'):
        make_ground_truths(cfg)


if __name__ == '__main__':
    main()
