#!/usr/bin/env bash
# Edit an open-weight checkpoint with Heretic, then publish an MLX model for Mari.
set -euo pipefail

if [[ $# -ne 2 || "$1" == "--help" ]]; then
  echo "Usage: $0 <Hugging Face model ID or local Transformers checkpoint> <output name>"
  echo "Writes ~/Models/<output name>. Set MARI_HERETIC_TRIALS to override the 100 optimization trials."
  echo "Set MARI_HERETIC_TRIAL_INDEX to select a zero-based index in Heretic's results without prompting."
  [[ $# -eq 1 && "$1" == "--help" ]]
  exit
fi

source_model="$1"
name="$2"
trials="${MARI_HERETIC_TRIALS:-100}"
if [[ ! "$name" =~ ^[[:alnum:]][[:alnum:]._-]*$ || ! "$trials" =~ ^[1-9][0-9]*$ ]]; then
  echo "Use a model name with letters, numbers, dots, underscores or hyphens, and a positive trial count." >&2
  exit 1
fi
selection=()
if [[ -n "${MARI_HERETIC_TRIAL_INDEX:-}" ]]; then
  if [[ ! "$MARI_HERETIC_TRIAL_INDEX" =~ ^[0-9]+$ ]]; then
    echo "MARI_HERETIC_TRIAL_INDEX must be a non-negative integer." >&2
    exit 1
  fi
  selection=(--trial-index "$MARI_HERETIC_TRIAL_INDEX")
fi
if [[ -d "$source_model" ]]; then
  source_model="$(cd -- "$source_model" && pwd -P)"
fi
for executable in uvx mlx_lm.convert; do
  if ! command -v "$executable" >/dev/null; then
    echo "Required executable is missing: $executable" >&2
    exit 1
  fi
done

models_dir="$HOME/Models"
destination="$models_dir/$name"
if [[ -e "$destination" || -L "$destination" ]]; then
  echo "Model already exists at $destination" >&2
  exit 1
fi

mkdir -p "$models_dir"
# Mari skips hidden subdirectories. Keep downloads and exports out of its scan until conversion finishes.
staging="$(mktemp -d "$models_dir/.mari-prepare.XXXXXXXX")"
trap 'rm -rf -- "$staging"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

cd "$staging"
: > config.toml
HF_HUB_CACHE="$staging/hub" HERETIC_CONFIG_FILE="$staging/config.toml" PYTHONUNBUFFERED=1 \
  uvx --python 3.12 --from heretic-llm==2.1.0 heretic --model "$source_model" \
    --n-trials "$trials" --max-batch-size 16 ${selection[@]+"${selection[@]}"} \
    --model-action save --export-strategy MERGE --save-directory "$staging/edited"

if [[ ! -s "$staging/edited/config.json" ]]; then
  echo "Heretic did not export a checkpoint." >&2
  exit 1
fi

output="$staging/output/$name"
mkdir "$staging/output"
mlx_lm.convert --hf-path "$staging/edited" --mlx-path "$output" \
  --quantize --q-bits 8

# Both directories are on the same volume. Skip an existing name on concurrent runs.
mv -n "$output" "$models_dir/"
if [[ -d "$output" ]]; then
  echo "Model already exists at $destination" >&2
  exit 1
fi
echo "Ready for Mari Chat: $destination"
