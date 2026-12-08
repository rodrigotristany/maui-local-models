#!/usr/bin/env bash
# Automated on-device LLM benchmark: build + install the app, make sure the models are on the
# device, run the experiments from INTERVIEW_PREP.md section 8 through the app's auto-run mode,
# collect the results and write a Markdown report to reports/.
#
# App contract (FileSystem.AppDataDirectory = files/ on Android), see BenchRunner.cs:
#   bench_config.json   pushed by this script, read + deleted by the app at startup
#   bench_results.jsonl one JSON result per run, appended by the app
#   bench_done          written by the app when every run has finished
#
# Written for macOS's bash 3.2 (no associative arrays, no mapfile).
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROJECT="$REPO_ROOT/MauiTechInterview/MauiTechInterview.csproj"
PROMPTS_DIR="$REPO_ROOT/scripts/prompts"
APP_ID="com.companyname.mauitechinterview"
LLAMA_COMMIT="845648f8a"
MODEL_SMALL="qwen2.5-0.5b-instruct-q4_k_m.gguf"
MODEL_LARGE="qwen2.5-1.5b-instruct-q4_k_m.gguf"
ALL_EXPERIMENTS="e0,e1,e2,e3,e5"
PROMPT_SIZE="short"

PLATFORM=""
EXPERIMENTS="$ALL_EXPERIMENTS"
DEVICE=""
MODELS_DIR="$REPO_ROOT/../models"
SKIP_BUILD=0
COOLDOWN=60
TIMEOUT=1800
REPEATS=3
MAX_TOKENS=512
DEFAULT_THREADS=1
E5_RUNS=10
REPORT_ONLY=""

usage() {
  cat <<EOF
Usage: scripts/bench.sh --platform android [options]
       scripts/bench.sh --report-only reports/<run-dir>

Options:
  --platform android|ios   Target platform (ios is not supported yet)
  --experiments LIST       Comma-separated subset of $ALL_EXPERIMENTS (default: all)
                             e0  baseline: 0.5B, $DEFAULT_THREADS threads, short prompt (first run is cold)
                             e1  threads 2/4/6/8
                             e2  prompt length short/medium/long
                             e3  model size 0.5B vs 1.5B
                             e5  thermal: $E5_RUNS back-to-back runs of the 1.5B model
  --device SERIAL          adb serial (needed only if several devices are connected)
  --models-dir DIR         Folder with the .gguf files (default: ../models next to the repo)
  --repeats N              Runs per configuration for e0-e3 (default: $REPEATS)
  --max-tokens N           Tokens to generate per run (default: $MAX_TOKENS)
  --cooldown SEC           Pause between experiments (default: $COOLDOWN)
  --timeout SEC            Max time per experiment (default: $TIMEOUT)
  --skip-build             Don't build/install; use the app already on the device
  --report-only DIR        Rebuild report.md from an existing run folder, no device needed
  --prompt-size short|medium|long
EOF
}

die()  { echo "error: $*" >&2; exit 1; }
warn() { echo "warning: $*" >&2; }
log()  { printf '\n==> %s\n' "$*"; }

while [[ $# -gt 0 ]]; do
  case $1 in
    --platform)    PLATFORM=${2:?}; shift 2 ;;
    --experiments) EXPERIMENTS=${2:?}; shift 2 ;;
    --device)      DEVICE=${2:?}; shift 2 ;;
    --models-dir)  MODELS_DIR=${2:?}; shift 2 ;;
    --repeats)     REPEATS=${2:?}; shift 2 ;;
    --max-tokens)  MAX_TOKENS=${2:?}; shift 2 ;;
    --cooldown)    COOLDOWN=${2:?}; shift 2 ;;
    --timeout)     TIMEOUT=${2:?}; shift 2 ;;
    --skip-build)  SKIP_BUILD=1; shift ;;
    --report-only) REPORT_ONLY=${2:?}; shift 2 ;;
    --prompt-size) PROMPT_SIZE=${2:?}; shift 2 ;;
    -h|--help)     usage; exit 0 ;;
    *)             usage >&2; die "unknown option: $1" ;;
  esac
done

command -v jq >/dev/null || die "jq is required"

# ---------------------------------------------------------------- report (jq)

JQ_DEFS='
def median: map(select(. != null)) | sort
  | if length == 0 then null
    elif length % 2 == 1 then .[(length - 1) / 2 | floor]
    else (.[length / 2 - 1] + .[length / 2]) / 2 end;
def r(d): if . == null then "–" else ((. * pow(10; d) | round) / pow(10; d) | tostring) end;
def okruns: map(select(.error == null));
def med(f): map(f) | median;
def row: "| " + (map(tostring) | join(" | ")) + " |";
def okcount($g): "\($g | okruns | length)/\($g | length)";
def exp($e): map(select(.experiment == $e));
'

JQ_REPORT='
($dev[0]) as $d | ($bat) as $bat |
"# On-device LLM benchmark: \($d.date)",
"",
"| | |", "|---|---|",
"| Device | \($d.manufacturer) \($d.model) |",
"| Chip | \($d.soc) |",
"| RAM | \($d.ramGb) GB |",
"| Android | \($d.android) (API \($d.sdk)), \($d.abi) |",
"| App commit | `\($d.appCommit)` |",
"| llama.cpp commit | `\($d.llamaCommit)` |",
"| Settings | max \($d.maxTokens) tokens, \($d.repeats) repeats per config, n_ctx 2048, CPU only |",
"",
"Values for e0–e3 are **medians** over the repeats. TTFT ≈ prefill time; tok/s = (tokens − 1) / time after the first token; PSS is read in-app after generation while the model is loaded.",
"",
"Battery per experiment:",
"",
"| Experiment | Level before → after (%) | Temp before → after (°C) |", "|---|---|---|",
( $bat | group_by(.exp)[]
  | (map(select(.when == "before"))[0]) as $b | (map(select(.when == "after"))[0]) as $a
  | [ .[0].exp, "\($b.level // "–") → \($a.level // "–")", "\($b.tempC // "–") → \($a.tempC // "–")" ] | row ),
"",

# ---- E0
( exp("e0") | sort_by(.repeat) | select(length > 0) | . as $runs |
  "## E0: Baseline",
  "",
  "`\($runs[0].model)`, \($runs[0].threads) threads, short prompt.",
  "",
  "| Run | Load (ms) | TTFT (ms) | tok/s | Tokens | Working set Δ (MB) | PSS (MB) |",
  "|---|---|---|---|---|---|---|",
  ( $runs[] | [ (if .repeat == 1 then "1 (cold)" else (.repeat | tostring) end),
      (.loadMs | r(0)), (.ttftMs | r(0)), (.tokPerSec | r(1)), (.tokens | r(0)),
      (.workingSetDeltaMb | r(0)), (.pssMb | r(0)) ] | row ),
  ( $runs | okruns | [ "**median**", (med(.loadMs) | r(0)), (med(.ttftMs) | r(0)), (med(.tokPerSec) | r(1)),
      (med(.tokens) | r(0)), (med(.workingSetDeltaMb) | r(0)), (med(.pssMb) | r(0)) ] | row ),
  ( $runs | okruns | map(select(.repeat > 1)) | select(length > 0)
    | [ "**median (warm)**", (med(.loadMs) | r(0)), (med(.ttftMs) | r(0)), (med(.tokPerSec) | r(1)),
        (med(.tokens) | r(0)), (med(.workingSetDeltaMb) | r(0)), (med(.pssMb) | r(0)) ] | row ),
  "" ),

# ---- E1
( exp("e1") | select(length > 0) | . as $runs |
  "## E1: Threads",
  "",
  "`\($runs[0].model)`, short prompt.",
  "",
  "| Threads | Load (ms) | TTFT (ms) | tok/s | PSS (MB) | OK runs |", "|---|---|---|---|---|---|",
  ( $runs | group_by(.threads)[] | . as $g | ($g | okruns) as $ok
    | [ $g[0].threads, ($ok | med(.loadMs) | r(0)), ($ok | med(.ttftMs) | r(0)),
        ($ok | med(.tokPerSec) | r(1)), ($ok | med(.pssMb) | r(0)), okcount($g) ] | row ),
  ( [ $runs | group_by(.threads)[] | { t: .[0].threads, s: (okruns | med(.tokPerSec)) } | select(.s != null) ]
    | select(length > 0) | max_by(.s) | "", "Fastest generation: **\(.t) threads** (\(.s | r(1)) tok/s)." ),
  "" ),

# ---- E2
( exp("e2") | select(length > 0) | . as $runs |
  "## E2: Prompt length → TTFT",
  "",
  "`\($runs[0].model)`, \($runs[0].threads) threads.",
  "",
  "| Prompt | Prompt tokens | TTFT (ms) | tok/s | OK runs |", "|---|---|---|---|---|",
  ( ["short", "medium", "long"][] as $p | ($runs | map(select(.promptLabel == $p))) as $g
    | select($g | length > 0) | ($g | okruns) as $ok
    | [ $p, ($ok | med(.promptTokens) | r(0)), ($ok | med(.ttftMs) | r(0)), ($ok | med(.tokPerSec) | r(1)), okcount($g) ] | row ),
  "" ),

# ---- E3
( exp("e3") | select(length > 0) | . as $runs | ($runs | group_by(.model)) as $groups |
  "## E3: Model size",
  "",
  "\($runs[0].threads) threads, short prompt.",
  "",
  "| Model | File size (MB) | Load (ms) | TTFT (ms) | tok/s | PSS (MB) | OK runs | Summary quality (1–5) |",
  "|---|---|---|---|---|---|---|---|",
  ( $groups[] | . as $g | ($g | okruns) as $ok
    | [ $g[0].model, ($sizes[0][$g[0].model] // null | if . == null then null else . / 1048576 end | r(0)),
        ($ok | med(.loadMs) | r(0)), ($ok | med(.ttftMs) | r(0)), ($ok | med(.tokPerSec) | r(1)),
        ($ok | med(.pssMb) | r(0)), okcount($g), "" ] | row ),
  ( [ $groups[] | { m: .[0].model, s: (okruns | med(.tokPerSec)), p: (okruns | med(.pssMb)) } ]
    | select(length == 2 and .[0].s != null and .[1].s != null)
    | "", "`\(.[1].m)` generates **\(.[0].s / .[1].s | r(1))× slower** than `\(.[0].m)`"
          + (if .[0].p != null and .[1].p != null then " and uses **\(.[1].p - .[0].p | r(0)) MB more** PSS." else "." end) ),
  "",
  "Outputs (first successful run of each model), for the quality score:",
  ( $groups[] | (okruns | first // empty) | "", "**\(.model)**", "", "```text", .output, "```" ),
  "" ),

# ---- E5
( exp("e5") | sort_by(.repeat) | select(length > 0) | . as $runs |
  "## E5: Sustained load / thermal",
  "",
  "`\($runs[0].model)`, \($runs[0].threads) threads, short prompt, \($runs | length) runs back to back.",
  "",
  "| Run | tok/s | TTFT (ms) | Battery temp (°C) |", "|---|---|---|---|",
  ( $runs[] | [ .repeat, (.tokPerSec | r(1)), (.ttftMs | r(0)), (.batteryTempC | r(1)) ] | row ),
  ( $runs | okruns | select(length >= 2) | (.[0].tokPerSec) as $f | (.[-1].tokPerSec) as $l
    | select($f != null and $l != null and $f > 0)
    | "", "tok/s first → last: \($f | r(1)) → \($l | r(1)) (**\(($f - $l) / $f * 100 | r(0))% drop**)." ),
  "" ),

# ---- Errors
( map(select(.error != null)) | select(length > 0) |
  "## Failed runs", "",
  ( .[] | "- `\(.id)`: \(.error)" ),
  "" )
'

write_report() {
  local dir=$1
  [[ -f $dir/device.json ]] || die "$dir/device.json not found"
  cat "$dir"/results-*.jsonl > "$dir/results.jsonl" 2>/dev/null || : > "$dir/results.jsonl"
  [[ -f $dir/battery.jsonl ]] || : > "$dir/battery.jsonl"
  [[ -f $dir/model-sizes.json ]] || echo '{}' > "$dir/model-sizes.json"
  jq -rs \
    --slurpfile dev "$dir/device.json" \
    --slurpfile sizes "$dir/model-sizes.json" \
    --slurpfile bat "$dir/battery.jsonl" \
    "$JQ_DEFS $JQ_REPORT" "$dir/results.jsonl" > "$dir/report.md"
  echo "Report: $dir/report.md"
}

if [[ -n $REPORT_ONLY ]]; then
  write_report "${REPORT_ONLY%/}"
  exit 0
fi

# ---------------------------------------------------------------- args / platform

case $PLATFORM in
  android) ;;
  ios) echo "iOS is not supported yet: llama.cpp has no iOS build in this project (see CLAUDE.md)." >&2; exit 2 ;;
  "") usage >&2; die "--platform is required" ;;
  *) die "unknown platform: $PLATFORM (android|ios)" ;;
esac

IFS=, read -r -a EXPS <<< "$EXPERIMENTS"
NEED_LARGE=0
for e in "${EXPS[@]}"; do
  case $e in
    e0|e1|e2) ;;
    e3|e5) NEED_LARGE=1 ;;
    *) die "unknown experiment '$e' (valid: $ALL_EXPERIMENTS)" ;;
  esac
done
for p in short medium long; do [[ -f $PROMPTS_DIR/$p.txt ]] || die "missing prompt $PROMPTS_DIR/$p.txt"; done
MODELS_DIR=$(cd "$MODELS_DIR" 2>/dev/null && pwd) || die "models dir not found: $MODELS_DIR (use --models-dir)"

# ---------------------------------------------------------------- tools / device

if command -v adb >/dev/null; then ADB=$(command -v adb)
elif [[ -x $HOME/Library/Android/sdk/platform-tools/adb ]]; then ADB=$HOME/Library/Android/sdk/platform-tools/adb
else die "adb not found"; fi

if [[ -x /usr/local/share/dotnet/dotnet ]]; then DOTNET=/usr/local/share/dotnet/dotnet   # official SDK, has the maui workload
elif command -v dotnet >/dev/null; then DOTNET=$(command -v dotnet)
else DOTNET=""; fi

devices=$("$ADB" devices | awk 'NR > 1 && $2 == "device" { print $1 }')
if [[ -z $DEVICE ]]; then
  count=$(printf '%s\n' "$devices" | grep -c . || true)
  [[ $count -eq 0 ]] && die "no authorized Android device (check 'adb devices' and the USB debugging prompt)"
  [[ $count -gt 1 ]] && die "several devices connected, pick one with --device: $(echo $devices)"
  DEVICE=$devices
else
  printf '%s\n' "$devices" | grep -qx "$DEVICE" || die "device $DEVICE not connected/authorized"
fi

adb_()   { "$ADB" -s "$DEVICE" "$@"; }
sh_()    { adb_ shell "$@" | tr -d '\r'; }
runas()  { adb_ shell run-as "$APP_ID" "$@"; }
prop()   { sh_ getprop "$1"; }

abi=$(prop ro.product.cpu.abi)
[[ $abi == arm64-v8a ]] || die "device ABI is $abi; the bundled llama.cpp libraries are arm64-v8a only"

# ---------------------------------------------------------------- build + install

if [[ $SKIP_BUILD -eq 0 ]]; then
  [[ -n $DOTNET ]] || die "dotnet not found"
  log "Building and installing (Debug: run-as needs a debuggable app)"
  "$DOTNET" build "$PROJECT" -f net10.0-android -c Debug -t:Install "-p:AdbTarget=-s $DEVICE" -v:minimal -nologo
fi
runas true 2>/dev/null || die "run-as $APP_ID failed: app not installed or not debuggable (drop --skip-build)"
runas mkdir -p files    # files/ only exists after the first launch

# ---------------------------------------------------------------- files on device

local_size()  { stat -f %z "$1" 2>/dev/null || stat -c %s "$1"; }
remote_size() { runas stat -c %s "files/$1" 2>/dev/null | tr -d '\r' || true; }

push_to_app() {   # <local file> <name in files/>
  local tmp="/data/local/tmp/$2"
  adb_ push "$1" "$tmp" >/dev/null
  runas cp "$tmp" "files/$2"
  adb_ shell rm -f "$tmp"
}

ensure_model() {
  local name=$1 src="$MODELS_DIR/$1" want have
  [[ -f $src ]] || die "model not found: $src"
  want=$(local_size "$src")
  have=$(remote_size "$name")
  if [[ $have == "$want" ]]; then
    echo "  $name already on device"
  else
    echo "  pushing $name ($((want / 1048576)) MB)…"
    push_to_app "$src" "$name"
    [[ $(remote_size "$name") == "$want" ]] || die "copy of $name has the wrong size on device"
  fi
}

log "Models"
ensure_model "$MODEL_SMALL"
[[ $NEED_LARGE -eq 1 ]] && ensure_model "$MODEL_LARGE"

# ---------------------------------------------------------------- report folder + device info

OUT="$REPO_ROOT/reports/$(date +%Y-%m-%d_%H%M)-android"
mkdir -p "$OUT"
: > "$OUT/battery.jsonl"

app_commit=$(git -C "$REPO_ROOT" rev-parse --short HEAD 2>/dev/null || echo unknown)
git -C "$REPO_ROOT" diff --quiet HEAD 2>/dev/null || app_commit="$app_commit-dirty"

jq -n \
  --arg date "$(date '+%Y-%m-%d %H:%M')" \
  --arg manufacturer "$(prop ro.product.manufacturer)" --arg model "$(prop ro.product.model)" \
  --arg soc "$(prop ro.soc.manufacturer) $(prop ro.soc.model)" \
  --arg android "$(prop ro.build.version.release)" --arg sdk "$(prop ro.build.version.sdk)" --arg abi "$abi" \
  --arg ramGb "$(sh_ cat /proc/meminfo | awk '/^MemTotal/ { printf "%.1f", $2 / 1048576 }')" \
  --arg appCommit "$app_commit" --arg llamaCommit "$LLAMA_COMMIT" \
  --argjson maxTokens "$MAX_TOKENS" --argjson repeats "$REPEATS" \
  '{date: $date, manufacturer: $manufacturer, model: $model, soc: $soc, android: $android, sdk: $sdk,
    abi: $abi, ramGb: $ramGb, appCommit: $appCommit, llamaCommit: $llamaCommit,
    maxTokens: $maxTokens, repeats: $repeats}' > "$OUT/device.json"

jq -n --argjson s "$(local_size "$MODELS_DIR/$MODEL_SMALL")" --arg sn "$MODEL_SMALL" \
      --argjson l "$( [[ -f $MODELS_DIR/$MODEL_LARGE ]] && local_size "$MODELS_DIR/$MODEL_LARGE" || echo null)" \
      --arg ln "$MODEL_LARGE" '{($sn): $s, ($ln): $l}' > "$OUT/model-sizes.json"

# ---------------------------------------------------------------- experiments

add_run() {   # <runs file> <experiment> <model> <threads> <prompt label> <repeat>
  jq -nc --arg exp "$2" --arg model "$3" --argjson threads "$4" --arg plabel "$5" --argjson rep "$6" \
    --rawfile prompt "$PROMPTS_DIR/$5.txt" --argjson maxTokens "$MAX_TOKENS" \
    '{id: "\($exp)-\($model | sub("-instruct.*"; ""))-t\($threads)-\($plabel)-r\($rep)",
      experiment: $exp, model: $model, threads: $threads, promptLabel: $plabel,
      prompt: ($prompt | sub("\\s+$"; "")), maxTokens: $maxTokens, repeat: $rep}' >> "$1"
}

build_config() {   # <experiment> <config.json>
  local runs="$2.runs" r t p m
  : > "$runs"
  # Repeats are the outer loop so slow drift (heat) spreads over every configuration.
  case $1 in
    e0) for r in $(seq 1 "$REPEATS"); do add_run "$runs" e0 "$MODEL_SMALL" "$DEFAULT_THREADS" $PROMPT_SIZE "$r"; done ;;
    e1) for r in $(seq 1 "$REPEATS"); do for t in 2 4 6 8; do add_run "$runs" e1 "$MODEL_SMALL" "$t" $PROMPT_SIZE "$r"; done; done ;;
    e2) for r in $(seq 1 "$REPEATS"); do for p in short medium long; do add_run "$runs" e2 "$MODEL_SMALL" "$DEFAULT_THREADS" "$p" "$r"; done; done ;;
    e3) for r in $(seq 1 "$REPEATS"); do for m in "$MODEL_SMALL" "$MODEL_LARGE"; do add_run "$runs" e3 "$m" "$DEFAULT_THREADS" $PROMPT_SIZE "$r"; done; done ;;
    e5) for r in $(seq 1 "$E5_RUNS"); do add_run "$runs" e5 "$MODEL_LARGE" "$DEFAULT_THREADS" $PROMPT_SIZE "$r"; done ;;
  esac
  jq -s '{runs: .}' "$runs" > "$2"
  rm -f "$runs"
}

battery() {   # <experiment> <before|after>
  sh_ dumpsys battery \
    | awk -F': *' '/^ *level:/ { l = $2 } /^ *temperature:/ { t = $2 } END { printf "{\"level\":%s,\"tempC\":%.1f}\n", (l == "" ? "null" : l), t / 10 }' \
    | jq -c --arg exp "$1" --arg when "$2" '. + {exp: $exp, when: $when}' >> "$OUT/battery.jsonl"
}

run_experiment() {   # <experiment>
  local exp=$1 config="$OUT/config-$1.json" total n start finished=0
  build_config "$exp" "$config"
  total=$(jq '.runs | length' "$config")
  log "Experiment $exp: $total runs"

  adb_ shell am force-stop "$APP_ID"
  runas rm -f files/bench_results.jsonl files/bench_done files/bench_config.json
  push_to_app "$config" bench_config.json
  battery "$exp" before
  adb_ logcat -c 2>/dev/null || true
  adb_ shell input keyevent KEYCODE_WAKEUP
  adb_ shell monkey -p "$APP_ID" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1

  start=$SECONDS
  while (( SECONDS - start < TIMEOUT )); do
    sleep 5
    if runas test -f files/bench_done 2>/dev/null; then finished=1; break; fi
    n=$(runas cat files/bench_results.jsonl 2>/dev/null | grep -c . || true)
    printf '\r  %s/%s runs done (%ss)  ' "$n" "$total" "$((SECONDS - start))"
    if ! adb_ shell pidof "$APP_ID" >/dev/null 2>&1; then echo; warn "app process is gone (crash? see logcat-$exp.txt)"; break; fi
  done
  echo

  adb_ exec-out run-as "$APP_ID" cat files/bench_results.jsonl > "$OUT/results-$exp.jsonl" 2>/dev/null || true
  adb_ logcat -d > "$OUT/logcat-$exp.txt" 2>/dev/null || true
  battery "$exp" after

  n=$(grep -c . "$OUT/results-$exp.jsonl" || true)
  if [[ $finished -eq 1 ]]; then
    echo "  app: $(runas cat files/bench_done | tr -d '\r')"
  else
    warn "$exp did not finish ($n/$total results, timeout ${TIMEOUT}s or crash)"
    adb_ shell am force-stop "$APP_ID"
  fi
}

for i in "${!EXPS[@]}"; do
  if [[ $i -gt 0 && $COOLDOWN -gt 0 ]]; then
    echo "  cooling down ${COOLDOWN}s…"
    sleep "$COOLDOWN"
  fi
  run_experiment "${EXPS[$i]}"
done

log "Report"
write_report "$OUT"
