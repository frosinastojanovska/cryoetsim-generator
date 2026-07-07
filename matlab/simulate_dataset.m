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

% Each entry in cfg.paths.templates is one layer's particle set --
% {"name": ..., "dir": ...}. There must be exactly as many template
% entries as there are values in iters, since CTS pairs them up
% one-to-one (layer k uses particles{k} with iters(k) placement attempts).
% Fail loudly here rather than letting CTS fail confusingly deeper in.
n_template_layers = numel(cfg.paths.templates);
if n_template_layers ~= layers
    error(['config.paths.templates has %d entries but config.simulation.iters ' ...
           'has %d entries -- these must match exactly (one template layer per ' ...
           'iters value). Add/remove entries from one or the other.'], ...
           n_template_layers, layers);
end

particles = cell(1, n_template_layers);
for k = 1:n_template_layers
    particles{k} = list_particle_files(cfg.paths.templates(k).dir);
end

for i = cfg.simulation.tomo_start:cfg.simulation.tomo_end

    % ---- step 1: build the 3D model and simulate the tilt series ----
    mem = randi(mem_range);
    parammodel = param_model(pix_size, 'layers', layers, ...
        'density', density, 'iters', iters, 'mem', mem, ...
        'particles', particles);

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
    % output_file_path is a .mat file path (e.g.
    % .../model_67_.../something_tomo67_size_144.mat), not a folder --
    % its parent directory is the actual model_* folder cts_simulate
    % writes its sim_* subfolder into. Using fileparts here is
    % deterministic (no guessing at "most recently created" folders,
    % which breaks if more than one simulate job runs concurrently
    % against the same results_dir).
    [model_folder, ~, ~] = fileparts(output_file_path);
    sim_subdir_info = dir(fullfile(model_folder, 'sim_*'));
    if isempty(sim_subdir_info)
        contents = dir(model_folder);
        contents = contents(~ismember({contents.name}, {'.', '..'}));
        error('simulate_dataset:no_sim_subdir', ...
            ['No sim_* subfolder found in %s for tomogram %d. cts_simulate ' ...
             'may have failed for this tomogram -- check for earlier ' ...
             'warnings/errors in the MATLAB output above this one. ' ...
             'Contents of that folder: %s'], ...
            model_folder, i, strjoin({contents.name}, ', '));
    end
    sim_dir = fullfile(model_folder, sim_subdir_info(1).name);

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