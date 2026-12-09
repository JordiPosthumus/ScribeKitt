"""Model loading and caching utilities for Parakeet MLX."""

from __future__ import annotations

import gc
import os
from pathlib import Path
from typing import Any, Dict, Optional, Tuple

# Keep HF from grabbing a token implicitly; don't force offline globally here.
os.environ["HF_HUB_DISABLE_IMPLICIT_TOKEN"] = "1"
os.environ.setdefault("HF_HUB_DISABLE_PROGRESS_BARS", "1")

MODEL_CACHE: Dict[Tuple[str, str], Any] = {}
# Keep one active speech model resident so switching between Parakeet and Bark
# never holds two multi-gigabyte models in unified memory simultaneously.
MAX_CACHED_MODELS = 1
HF_ENV_KEYS = ("HF_HUB_OFFLINE", "TRANSFORMERS_OFFLINE")


def release_gpu_cache() -> None:
    """Drop the Metal allocator cache so finished work returns GPU memory."""
    try:
        import mlx.core as mx

        clear_cache = getattr(mx, "clear_cache", None) or mx.metal.clear_cache
        clear_cache()
    except Exception:
        pass


def get_resident_model(preferred_repo: Optional[str] = None) -> Any:
    """Return the preferred cached model if loaded, else the active resident model."""
    if preferred_repo is not None:
        preferred = MODEL_CACHE.get(("parakeet", preferred_repo))
        if preferred is not None:
            return preferred
    if not MODEL_CACHE:
        return None
    # Dict preserves insertion order; the last entry is the most recently loaded model.
    return next(reversed(MODEL_CACHE.values()))


def _set_offline_env() -> Dict[str, str]:
    """Enable offline flags, returning previous values for restoration."""
    previous = {k: os.environ.get(k) for k in HF_ENV_KEYS}
    os.environ["HF_HUB_OFFLINE"] = "1"
    os.environ["TRANSFORMERS_OFFLINE"] = "1"
    return previous


def _restore_env(previous: Dict[str, str]) -> None:
    """Restore HF offline flags to their prior state."""
    for key, value in previous.items():
        if value is None:
            os.environ.pop(key, None)
        else:
            os.environ[key] = value


def load_parakeet_model(repo: str):
    cache_key = ("parakeet", repo)
    if cache_key in MODEL_CACHE:
        return MODEL_CACHE[cache_key]

    try:
        from parakeet_mlx import from_pretrained
    except Exception as exc:
        raise RuntimeError(f"parakeet-mlx import failed: {exc}") from exc

    previous = _set_offline_env()
    try:
        from huggingface_hub import hf_hub_download

        # Hub libraries may cache their offline flag at import time. Resolve the
        # existing files explicitly offline, then pass the snapshot directory to
        # Parakeet so loading cannot make a metadata request. Decoder defaults,
        # weights and the process-level model cache remain unchanged.
        snapshot = Path(repo)
        if not snapshot.is_dir():
            config = Path(hf_hub_download(repo, "config.json", local_files_only=True))
            weights = Path(hf_hub_download(repo, "model.safetensors", local_files_only=True))
            if config.parent != weights.parent:
                raise RuntimeError("Cached model files refer to different snapshots")
            snapshot = config.parent
        model = from_pretrained(str(snapshot))
    except Exception as exc:
        _restore_env(previous)
        raise RuntimeError(f"Model not available offline: {exc}") from exc
    _restore_env(previous)

    MODEL_CACHE[cache_key] = model
    evicted = False
    while len(MODEL_CACHE) > MAX_CACHED_MODELS:
        MODEL_CACHE.pop(next(iter(MODEL_CACHE)))
        evicted = True
    if evicted:
        gc.collect()
        release_gpu_cache()
    return model


def configure_memory_limits() -> None:
    """Bound the Metal allocator cache so finished jobs release GPU memory.

    MLX keeps freed buffers up to a default cache limit that scales with total
    RAM, so an idle daemon could otherwise stay resident near its historical
    peak. A quarter of physical memory (max 6 GiB) still covers the resident
    Parakeet model with working headroom while letting RSS fall after jobs.
    """
    try:
        import mlx.core as mx

        try:
            total_bytes = os.sysconf("SC_PAGE_SIZE") * os.sysconf("SC_PHYS_PAGES")
        except (ValueError, OSError):
            total_bytes = 0
        cache_limit = min(6 * 1024**3, total_bytes // 4) if total_bytes else 4 * 1024**3
        # Prefer the current top-level API; older MLX only exposes the alias.
        set_cache_limit = getattr(mx, "set_cache_limit", None) or mx.metal.set_cache_limit
        set_cache_limit(cache_limit)
    except Exception:
        # Non-Metal hosts and older MLX keep the default allocator behavior.
        pass
