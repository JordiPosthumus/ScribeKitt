#!/usr/bin/env python3
"""Prepare Underdog Bark 3.0 models for ScribeKitt's local MLX runtime.

This is a development tool, not part of the app runtime. It downloads model
weights at a pinned Hugging Face revision, converts them into the tensor layout
used by the already-installed `parakeet-mlx` runtime, and writes a ready folder.

The app never runs this script. It only reads the resulting folder.

Requirements (use a throwaway venv, e.g. `uv venv /tmp/barkenv`):
    numpy safetensors constriction
    mlx            # only needed for Bark 3.0 Pro (bfloat16 safetensors)

Examples:
    # Test build layout used by ScribeKitt-BarkTest.app
    python scripts/prepare-bark-models.py --output .bark-models

    # Normal app data location (run from Terminal, not the app)
    python scripts/prepare-bark-models.py

Model files are CC-BY 4.0 by Conway Research / Underdog. See CREDITS.md.
"""
from __future__ import annotations

import argparse
import importlib.util
import json
import os
import shutil
import sys
import tempfile
import urllib.request

VARIANTS = {
    "bark-3.0-clean": {
        "repo": "ConwayResearch/Underdog-Bark-3.0-Clean",
        "revision": "6d34ed8639b2b9a33e764acf06748519bbb950cf",
        "format": "bark",
    },
    "bark-3.0": {
        "repo": "ConwayResearch/Underdog-Bark-3.0",
        "revision": "85db2ad18ab41e534a222ee253c29191d77ed919",
        "format": "bark",
    },
    "bark-3.0-plus": {
        "repo": "ConwayResearch/Underdog-Bark-3.0-Plus",
        "revision": "d4fab2f8b95681e5ad3cfb4e8c5f4e0c009b3deb",
        "format": "bark",
    },
    "bark-3.0-pro": {
        "repo": "ConwayResearch/Underdog-Bark-3.0-Pro",
        "revision": "4b5c51e04aa8d16dda9ecdff71bc29f7360149e4",
        "format": "safetensors",
    },
}


def fetch(repo: str, revision: str, name: str, destination: str) -> str:
    if not os.path.exists(destination) or os.path.getsize(destination) == 0:
        url = f"https://huggingface.co/{repo}/resolve/{revision}/{name}"
        print(f"download {url}", flush=True)
        urllib.request.urlretrieve(url, destination)
    return destination


def load_module(path: str, name: str):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    assert spec.loader is not None
    spec.loader.exec_module(module)
    return module


def convert_bark(repo: str, revision: str, output: str, work: str) -> None:
    import numpy as np
    from safetensors.numpy import save_file

    loader_path = fetch(repo, revision, "bark_loader.py", os.path.join(work, "bark_loader.py"))
    names_path = fetch(repo, revision, "bark_mlx.py", os.path.join(work, "bark_mlx.py"))
    bark_path = fetch(repo, revision, "model.bark", os.path.join(work, "model.bark"))
    config_path = fetch(repo, revision, "mlx/config.json", os.path.join(work, "config.json"))

    bark_loader = load_module(loader_path, "bark_loader")
    bark_mlx = load_module(names_path, "bark_mlx")

    print("decoding .bark weights (peak RAM is roughly 6 GB)", flush=True)
    state_dict, _ = bark_loader.load_state_dict(bark_path, as_numpy=True)
    weights = {k: np.asarray(v, np.float16) for k, v in bark_mlx.to_mlx_names(state_dict).items()}
    shutil.copy(config_path, os.path.join(output, "config.json"))
    save_file(weights, os.path.join(output, "model.safetensors"))
    print(f"wrote {len(weights)} tensors to {output}", flush=True)


def convert_safetensors(repo: str, revision: str, output: str, work: str) -> None:
    import numpy as np
    from safetensors.numpy import save_file

    names_path = fetch(repo, revision, "bark_mlx.py", os.path.join(work, "bark_mlx.py"))
    weights_path = fetch(repo, revision, "model.safetensors", os.path.join(work, "model.safetensors"))
    config_path = fetch(repo, revision, "mlx/config.json", os.path.join(work, "config.json"))
    bark_mlx = load_module(names_path, "bark_mlx")

    try:
        import mlx.core as mx
        print("loading bfloat16 weights via MLX", flush=True)
        raw = mx.load(weights_path)
        state_dict = {k: np.asarray(v.astype(mx.float32)) for k, v in raw.items()}
    except ImportError:
        from safetensors.numpy import load_file
        print("loading safetensors via NumPy (non-bfloat16 only)", flush=True)
        state_dict = load_file(weights_path)

    weights = {k: np.asarray(v, np.float16) for k, v in bark_mlx.to_mlx_names(state_dict).items()}
    shutil.copy(config_path, os.path.join(output, "config.json"))
    save_file(weights, os.path.join(output, "model.safetensors"))
    print(f"wrote {len(weights)} tensors to {output}", flush=True)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--output", default=os.path.expanduser(
        "~/Library/Application Support/AudioWhisper/models"))
    parser.add_argument("--variant", choices=sorted(VARIANTS), action="append",
                        help="prepare only this variant (repeatable); default is all")
    args = parser.parse_args()

    variants = args.variant or sorted(VARIANTS)
    os.makedirs(args.output, exist_ok=True)
    for slug in variants:
        spec = VARIANTS[slug]
        output = os.path.join(args.output, slug)
        if os.path.exists(os.path.join(output, "model.safetensors")) and \
                os.path.exists(os.path.join(output, "config.json")):
            print(f"skip {slug}: already prepared", flush=True)
            continue
        os.makedirs(output, exist_ok=True)
        with tempfile.TemporaryDirectory(prefix=f"bark-{slug}-") as work:
            print(f"preparing {slug} ({spec['format']})", flush=True)
            if spec["format"] == "bark":
                convert_bark(spec["repo"], spec["revision"], output, work)
            else:
                convert_safetensors(spec["repo"], spec["revision"], output, work)
        print(f"ready: {output}", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
