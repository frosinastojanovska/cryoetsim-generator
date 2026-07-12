import os
import json
import shutil
import mrcfile
import argparse
import numpy as np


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


def get_output_dirs(cfg):
    """Single source of truth for every output subfolder, all derived from
    organize.output_root + organize.dataset_name. Used by both
    organize_files() and make_ground_truths() so they can never drift out
    of sync with each other (previously semantic_dir/gt_dir were separate
    config fields that had to be kept manually consistent with what
    organize_files() actually created -- if they ever didn't match,
    make_ground_truths() would silently look in the wrong place)."""
    output_root = cfg['organize']['output_root']
    dataset_name = cfg['organize'].get('dataset_name', 'protein_mixture')
    return {
        'noisy': os.path.join(output_root, f'{dataset_name}_noisy'),
        'clean': os.path.join(output_root, f'{dataset_name}_without_noise'),
        'semantic': os.path.join(output_root, f'{dataset_name}_semantic'),
        'instance': os.path.join(output_root, f'{dataset_name}_instance'),
        'gt': os.path.join(output_root, f'{dataset_name}_gt'),
    }


def make_ground_truths(cfg):
    dirs = get_output_dirs(cfg)
    gt_path = dirs['gt']
    semantic_path = dirs['semantic']

    tomos = os.listdir(semantic_path)
    os.makedirs(gt_path, exist_ok=True)

    # JSON object keys are strings, so cast back to int for the mapping.
    # Any raw ID not explicitly listed in label_mapping falls back to
    # class 0 (background) via the dict.get default below -- no hardcoded
    # upper bound on how many distinct raw IDs can appear, unlike the
    # previous range(206)-based ChainMap fallback, which silently returned
    # None (crashing numpy) for any raw ID >= 206.
    raw_mapping = {int(k): v for k, v in cfg['organize']['label_mapping'].items()}

    def remap(raw_id):
        return raw_mapping.get(raw_id, 0)

    for tomo in tomos:
        tomo = os.path.basename(tomo)
        print(tomo)
        sem = read_tomogram(os.path.join(semantic_path, tomo)).astype(int)
        gt = np.vectorize(remap)(sem)
        save_tomogram(os.path.join(gt_path, tomo), gt.astype(np.int16))


def organize_files(cfg):
    parent_path = cfg['organize']['tomosim_parent']
    output_dirs = get_output_dirs(cfg)
    noisy_dir = output_dirs['noisy']
    clean_dir = output_dirs['clean']
    semantic_dir = output_dirs['semantic']
    instance_dir = output_dirs['instance']
    for d in (noisy_dir, clean_dir, semantic_dir, instance_dir):
        os.makedirs(d, exist_ok=True)

    tomo_dirs = os.listdir(parent_path)
    tomo_dirs = sorted(tomo_dirs, key=lambda x: int(x.split('_')[1]))

    i = 1
    for dir_name in tomo_dirs:
        dir_path = os.path.join(parent_path, dir_name)
        if not os.path.isdir(dir_path):
            continue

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
        help=("Which part of the organize step to run. 'prepare' reconstructs "
              "tomograms and copies everything except the ground-truth label "
              "volumes (the raw, un-remapped semantic maps are included, so "
              "you can inspect them to build label_mapping). 'labels' only "
              "builds the ground-truth volumes from organize.label_mapping "
              "-- run this after you've filled that mapping in. 'all' runs both "
              "(default; use this if you already know your label_mapping)."))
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
