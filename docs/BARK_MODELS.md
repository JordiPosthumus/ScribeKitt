# Optional Bark models

ScribeKitt can use Underdog's Bark 3.0 speech models as an alternative to
Parakeet v2. This document covers the experimental optional-model support and
the separate test build used to compare models without touching the installed
application.

## Models

All four variants are English-only and licensed **CC-BY 4.0**. Converted folders
are about 1.2 GB each; source downloads are 155–1196 MB.

| Variant | Hugging Face repo | Pinned revision | Source | Behaviour in testing |
| --- | --- | --- | --- | --- |
| Bark 3.0 Clean | `ConwayResearch/Underdog-Bark-3.0-Clean` | `6d34ed86` | 171 MB `.bark` | Removes fillers and false starts; punctuates and capitalises. |
| Bark 3.0 | `ConwayResearch/Underdog-Bark-3.0` | `85db2ad1` | 155 MB `.bark` | Verbatim; kept fillers. Lowercase/unpunctuated on the synthetic sample. |
| Bark 3.0 Plus | `ConwayResearch/Underdog-Bark-3.0-Plus` | `d4fab2f8` | 171 MB `.bark` | Verbatim; same output as Bark 3.0 on the sample. |
| Bark 3.0 Pro | `ConwayResearch/Underdog-Bark-3.0-Pro` | `4b5c51e0` | 1196 MB bf16 safetensors | Verbatim; full precision. Hugging Face only. |

Bark 3.0 is built on NVIDIA `parakeet-tdt-0.6b-v3` and Moondream
`parakeet-ultra`, both CC-BY 4.0. See `CREDITS.md`.

## Why no new Python dependency is needed

Bark's published MLX path uses `mlx-audio`, which pins `mlx==0.32.4`,
`transformers>=5.14`, and `huggingface_hub>=1.0`. That conflicts with this
app's established `parakeet-mlx 0.3.x` / `mlx 0.30` environment.

However, Bark is a Parakeet TDT model. Its converted tensor names
(`encoder.pre_encode.conv.*`, `joint.joint_net.2.*`,
`decoder.prediction.dec_rnn.lstm.*`) are the same layout `parakeet-mlx` already
loads, and its `mlx/config.json` is a NeMo config with the same
`target`/`model_defaults` as Parakeet v2 (vocabulary 8192 instead of 1024).
So the prepared weights load directly through the app's existing
`parakeet_mlx.from_pretrained` call. No `mlx-audio`, PyTorch, `transformers`
upgrade, or other runtime dependency is required.

The only preparation-time dependency is `constriction` (plus `mlx` for the
bfloat16 Pro file), used once to decode the source weights.

## Preparing models

```sh
uv venv /tmp/barkenv --python 3.11
VIRTUAL_ENV=/tmp/barkenv uv pip install --python /tmp/barkenv/bin/python \
  numpy safetensors constriction mlx

# Test-build layout (what ScribeKitt-BarkTest.app reads)
/tmp/barkenv/bin/python scripts/prepare-bark-models.py --output .bark-models

# Normal app-data layout
/tmp/barkenv/bin/python scripts/prepare-bark-models.py
```

The script pins each Hugging Face revision, skips folders that are already
prepared, and writes `config.json` + `model.safetensors` per variant. The `.bark`
decode uses Underdog's published decoder scripts, downloaded at the pinned
revision; they are not bundled or committed here.

## Running the test build safely

`ScribeKitt-BarkTest.app` is a separately identified bundle:

- Bundle ID `com.audiowhisper.barktest` (separate preferences and TCC identity)
- Reads models from `.bark-models` via the `ScribeKittModelRoot` default
- Keeps history in `.bark-test-support` via the `ScribeKittSupportRoot` default
- Localhost API disabled by default in this test build
- The installed `/Applications/ScribeKitt.app` is not modified

Build and configure:

```sh
DEVELOPER_DIR=/Applications/Xcode-beta.app/Contents/Developer \
  scripts/build-test-app.sh

defaults write com.audiowhisper.barktest ScribeKittModelRoot \
  "$PWD/.bark-models"
defaults write com.audiowhisper.barktest ScribeKittSupportRoot \
  "$PWD/.bark-test-support"
defaults write com.audiowhisper.barktest localhostSTTEnabled -bool false
```

Test:

1. Quit the installed ScribeKitt from its menu bar menu. Do not run both apps
   while recording; both would react to the same Right Command hotkey.
2. `open "$PWD/ScribeKitt-BarkTest.app"`.
3. Grant **Microphone** and **Accessibility** to "ScribeKitt Bark Test" when
   prompted (System Settings → Privacy & Security → Accessibility).
4. Open **Settings → Speech Model**, choose a model, and record.
5. Compare transcripts in the test build's Transcripts tab (its history is
   separate from the daily app's history).

The model picker applies to the next recording; the live preview uses the same
selected model. Missing model folders are reported as "Model files not found".

## Strongest model and measured footprint

Bark 3.0 Pro has the best published accuracy of the family: **4.29% average word
error rate** across the Open ASR Leaderboard's seven English sets, and 7.16% on
AMI meetings, versus 4.76%/7.76% for Plus and 4.94%/7.82% for Bark 3.0. Clean's
5.83% is not directly comparable because it intentionally drops filler words
(4.08% when scored against cleaned references).

Pro is stored as bfloat16, matching the full-precision source exactly.

Measured on this Mac with the same 5.5 s clip:

| Runtime metric | Parakeet v2 (current default) | Bark 3.0 Pro |
| --- | --- | --- |
| On-disk model | 2.3 GB | 1.2 GB |
| Peak RSS (load + decode) | 2.00 GB | 1.45 GB |
| Model load | 0.61 s | 0.53 s |
| Warm decode, 5.5 s audio | 0.066 s | 0.070 s |

The two models share the same 0.6B Parakeet-TDT architecture (24-layer Conformer,
1024-d model, encoder/decoder/joint dimensions identical), so compute cost is
effectively the same. Pro's *download* is larger than the compressed `.bark`
variants (1196 MB versus 155–171 MB), but its final on-disk and memory footprint
is smaller than the installed Parakeet v2's, not larger. Against the Parakeet
TDT v3 figures on Underdog's page (2508 MB), Pro is roughly half the size.

## Verification performed

- `swift test`: 326 tests, 0 failures (6 opt-in skips).
- Python daemon JSON-RPC `warmup` + `transcribe` + `preview_start/audio/end`
  succeeds for Parakeet v2 and all four Bark variants.
- Warm decode of a 5.5 s synthetic clip: 0.2–0.4 s per model; ~1.2–1.4 GB peak.
- Bark 3.0 Clean removed "um" and "you know"; the verbatim variants kept them.
- The test build launched and exited cleanly; the installed app and its shared
  Python environment were unchanged (verified by timestamps before/after).

## Known limits

- English only.
- Bark 3.0 does not support Underdog's custom words list (ScribeKitt has no
  custom vocabulary today).
- Clean intentionally omits fillers, so it is not verbatim.
- The `.bark` source format is custom; always use the pinned revisions above.
- Models are not yet downloaded or converted by the app's setup flow. This
  branch reads folders prepared by the script.

## Rollback

```sh
# Stop the test app
osascript -e 'tell application id "com.audiowhisper.barktest" to quit' 2>/dev/null \
  || pkill -f 'ScribeKitt-BarkTest.app/Contents/MacOS/AudioWhisper'

# Remove its preferences and files
defaults delete com.audiowhisper.barktest 2>/dev/null
rm -rf ScribeKitt-BarkTest.app .bark-test-support
# Keep .bark-models only if you plan to rebuild; each folder is 1.2 GB
```

The installed app is unaffected by any of the above.
