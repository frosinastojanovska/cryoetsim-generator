#!/usr/bin/env python3
"""Print one or more dotted-path values from a JSON config file, one per line.

Usage: get_config.py config.json slurm.account paths.results_dir ...
"""
import json
import sys


def get(cfg, dotted_path, default=""):
    node = cfg
    for part in dotted_path.split('.'):
        if isinstance(node, dict) and part in node:
            node = node[part]
        else:
            return default
    return node


def main():
    if len(sys.argv) < 3:
        sys.exit("Usage: get_config.py config.json key.path [key.path ...]")

    config_path = sys.argv[1]
    keys = sys.argv[2:]

    with open(config_path) as f:
        cfg = json.load(f)

    for key in keys:
        print(get(cfg, key))


if __name__ == '__main__':
    main()
