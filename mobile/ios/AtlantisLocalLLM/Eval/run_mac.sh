#!/bin/zsh
# Mac eval: run_mac.sh MODEL.gguf CONTEXT.json [label]
# Writes Eval/results/<label>-{gpu,cpu-cold,cpu-diskprefix}.jsonl and prints the scores.
set -e
cd "${0:A:h}/.."
model=$1
context=$2
label=${3:-${model:t:r}}
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode-beta.app/Contents/Developer}
swift build -c release >/dev/null
mkdir -p Eval/results
cache=$(mktemp -d)

.build/release/capture-eval "$model" "$context" Eval/cases.json > "Eval/results/$label-gpu.jsonl" 2>/dev/null
CAPTURE_GPU_LAYERS=0 CAPTURE_PREFIX_CACHE=$cache .build/release/capture-eval "$model" "$context" Eval/cases.json > "Eval/results/$label-cpu-cold.jsonl" 2>/dev/null
CAPTURE_GPU_LAYERS=0 CAPTURE_PREFIX_CACHE=$cache .build/release/capture-eval "$model" "$context" Eval/cases.json > "Eval/results/$label-cpu-diskprefix.jsonl" 2>/dev/null
rm -rf "$cache"

for run in gpu cpu-cold cpu-diskprefix; do
  echo "== $label $run"
  python3 Eval/score.py "$context" "Eval/results/$label-$run.jsonl"
done
