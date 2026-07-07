function simulate_dataset(config_file)
% SIMULATE_DATASET  Generate simulated protein-mixture tomograms with CTS:
% builds each 3D model, simulates the tilt series, then applies CTF
% convolution and electron-dose noise -- all in one pass per tomogram,
% driven entirely by a JSON config file.
%
% Usage (from the command line, with or without a cluster):
%   matlab -batch "simulate_dataset('/path/to/config.json')"

cfg = jsondecode(fileread(config_file));

addpath(cfg.paths.cts_software);
addpath(cfg.paths.emtoolbox);
setenv('HOME', cfg.paths.results_dir);

rng(cfg.simulation.seed);

pix_size = cfg.simulation.pix_size;
density  = cfg.simulation.density;
xy_size  = row(cfg.simulation.xy_size);
iters = row(cfg.simulation.iters);   % one entry per layer; length(iters) = number of layers
layers = length(iters);
mem_range     = row(cfg.simulation.mem_range);
z_range       = row(cfg.simulation.z_size_range);
defocus_range = row(cfg.simulation.defocus_range);
tilt = row(cfg.simulation.tilt);

target_particles   = list_particle_files(cfg.paths.templates.target_particles_dir);
other_proteins      = list_particle_files(cfg.paths.templates.other_proteins_dir);
dna_filaments        = list_particle_files(cfg.paths.templates.dna_filaments_dir);
membrane_proteins    = list_particle_files(cfg.paths.templates.membrane_proteins_dir);
little_particles     = list_particle_files(cfg.paths.templates.little_particles_dir);

for i = cfg.simulation.tomo_start:cfg.simulation.tomo_end

    % ---- step 1: build the 3D model and simulate the tilt series ----
    mem = randi(mem_range);
    parammodel = param_model(pix_size, 'layers', layers, ...
        'density', density, 'iters', iters, 'mem', mem, ...
        'particles', {membrane_proteins target_particles other_proteins dna_filaments little_particles});

    z_size = randi(z_range);
    [~, output_file_path] = cts_model(zeros(xy_size(1), xy_size(2), z_size), parammodel, ...
        'suffix', ['tomo' num2str(i) '_size_' num2str(z_size)], 'prefix', num2str(i));

    defocus = randi(defocus_range);
    param_sim = param_simulate(0, 'voltage', cfg.simulation.voltage, ...
        'aberration', cfg.simulation.aberration, 'sigma', cfg.simulation.sigma, ...
        'defocus', defocus, 'tilt', tilt, 'dose', cfg.simulation.dose, ...
        'tiltscheme', cfg.simulation.tiltscheme, 'raddamage', cfg.simulation.raddamage);

    cts_simulate(output_file_path, param_sim, ...
        'suffix', ['model' num2str(i) '_defocus_' num2str(defocus)], ...
        'atlasindividual', 0, 'dynamotable', 0);

    % ---- step 2: apply CTF convolution and electron-dose noise ----
    % We already know output_file_path and defocus from step 1 above,
    % so there is no need to rescan directories or regex-parse the
    % defocus back out of a folder name.
    sim_subdir = dir(fullfile(output_file_path, 'sim_*'));
    sim_subdir = sim_subdir(1).name;
    sim_dir = fullfile(output_file_path, sim_subdir);

    tilts_file_info = dir(fullfile(sim_dir, '1_tilt_*'));
    file_name = tilts_file_info(1).name;
    tilts_file = fullfile(sim_dir, file_name);

    param_sim.pix = pix_size;
    [tilts, ~] = ReadMRC(tilts_file);
    [convolved, ~] = helper_ctf(tilts, param_sim);
    WriteMRC(convolved, pix_size, fullfile(sim_dir, strcat('2_ctf', file_name(7:end))));

    param_sim.size = size(convolved);
    detected = helper_electrondetect(convolved, param_sim);
    WriteMRC(detected, pix_size, fullfile(sim_dir, strcat('3_dosetilt', file_name(7:end))));
end

end


function files = list_particle_files(dirname)
% Collect all .cif and .pdb template files in a directory.
cif_files = fullfile(dirname, {dir(fullfile(dirname, '*.cif')).name});
pdb_files = fullfile(dirname, {dir(fullfile(dirname, '*.pdb')).name});
files = [cif_files pdb_files];
end


function v = row(v)
% Ensure a numeric vector decoded from JSON is a row vector,
% regardless of how jsondecode happened to orient it.
v = reshape(v, 1, []);
end

