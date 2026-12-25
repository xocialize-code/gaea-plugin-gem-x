#!/bin/zsh
# gaea-plugin-gem-x through a real headless Gaea (MES Motion 0.1's motion.capture), against gem-x-inproc. AB-P-0022, step 8.
#
#   tools/acceptance-gem-x.sh <evidence dir> <part>
#
# The parts, each a run of its own (acceptance-gem-x.py says what each checks):
#   first    from a new Gaea and an EMPTY models folder: refused until it is turned on, refused until its terms are
#            accepted, then downloads 7.1 GB from NVIDIA's page, converts and runs. Start here.
#   asks     each parameter, each warning, and one bar of progress
#   refusals each error, cancelling in each stage, and that the same worker goes on
#   same     the 14 films and ten real clips of the trial: the same clips as gem-x-inproc's
#   minute   a minute of 1080p video: time, memory, the bar, and cancelling in the middle
#   suite    MES's own conformance suite
#
# The plugin comes from this repo's dist/ (scripts/build-plugin.sh) through gaea-mes-media-server's release stand-in, so it
# needn't be released; with REPO_FROM=github it is the released one, from GitHub. Gaea has a home and a port of its own: the operator's running Gaea isn't touched.
# Needs GAEA_SPEC_ROOT (a gaea-mes-media-server checkout with dist/Gaea.app 1.18.0 or later), MODELS (the models folder),
# TRIAL (the GEM-X trial's folder, for its videos), and MES_CONFORMANCE for `suite`.
set -uo pipefail
ROOT=${0:A:h:h}; OUT=${1:?evidence dir}; PART=${2:?part: first, asks, refusals, same, minute or suite}; mkdir -p "$OUT/$PART"; OUT=${OUT:A}/$PART
SPEC=${GAEA_SPEC_ROOT:?a gaea-mes-media-server checkout}; APP=${APP:-$SPEC/dist/Gaea.app}; GAEA="$APP/Contents/MacOS/Gaea"; CLI="$APP/Contents/Helpers/gaea"
MODELS=${MODELS:?the models folder}; export TRIAL=${TRIAL:?the folder with the test videos} MODELS
export INPROC=${GEMX_INPROC:-$ROOT/.build/release/gem-x-inproc} CLI
WORK=${WORK:-/tmp/gx}; export GAEA_HOME=$WORK/home; P=${PORT:-17791}
LOG="$OUT/acceptance.log"; : > "$LOG"; export PYTHONUNBUFFERED=1
say() { print -r -- "$*" | tee -a "$LOG" }
finish() { pkill -TERM -f "$GAEA --headless --port $P"; [[ -n ${STANDIN:-} ]] && kill $STANDIN 2>/dev/null; for _ in {1..50}; do pgrep -f "$GAEA --headless --port $P" > /dev/null || break; sleep 0.2; done }
trap finish EXIT INT TERM
unset GAEA_GITHUB_TOKEN GH_TOKEN GITHUB_TOKEN HF_TOKEN
V=$(python3 -c "import json; print(json.load(open('$ROOT/dist/manifest.json'))['version'])")
if [[ $PART == first ]]; then
  [[ -z $(ls -A "$MODELS" 2>/dev/null) ]] || { say "FAIL  $MODELS isn't empty"; exit 1 }
  rm -rf "$WORK"; mkdir -p "$WORK" "$MODELS"
fi
rm -f $GAEA_HOME/Logs/sessions/*.gpp(N)
if [[ ${REPO_FROM:-} == github ]]; then unset GAEA_GITHUB_API; FROM="from GitHub"; else
FROM=$(cut -c1-12 $ROOT/dist/gem-x-$V.gaeaplugin.zip.sha256)
R=$WORK/standin/xocialize-code/gaea-plugin-gem-x/v$V; mkdir -p $R; cp $ROOT/dist/gem-x-$V.gaeaplugin.zip $ROOT/dist/gem-x-$V.gaeaplugin.zip.sha256 $ROOT/dist/manifest.json $R/
python3 $SPEC/tools/release-standin.py $WORK/standin --port $((P + 1000)) > $WORK/standin.out 2>&1 & STANDIN=$!
sleep 1; export GAEA_GITHUB_API=http://127.0.0.1:$((P + 1000))
fi
say "# GEM-X $V ($FROM) through Gaea $(defaults read "$APP/Contents/Info" CFBundleShortVersionString), part $PART, $(date -u +%FT%TZ), $(sysctl -n machdep.cpu.brand_string), macOS $(sw_vers -productVersion)"
"$GAEA" --headless --port $P --no-advertise --models-root $MODELS > $OUT/gaea.out 2>&1 &
for _ in {1..50}; do [[ -S $GAEA_HOME/operator.sock ]] && break; sleep 0.2; done
[[ $PART == first ]] || "$CLI" plugins remove com.xocialize.gaea.gem-x >> "$LOG" 2>&1   # so that it is this dist/ that runs
say "      $("$CLI" plugins add https://github.com/xocialize-code/gaea-plugin-gem-x 2>&1 | tail -1)"
[[ $PART == first ]] || say "      $("$CLI" models enable gem-x 2>&1 | tail -1)"
if [[ $PART == suite ]]; then
  ${MES_CONFORMANCE:?mes-conformance} engine http://127.0.0.1:$P/mes/v0 --max-ttl-wait 0 -o "$OUT/report" > "$OUT/conformance.txt" 2>&1
  grep -E "^❌|^✅ (MOTION|BASE-019)|^➖ MOTION" "$OUT/conformance.txt" | cut -c1-230 | tee -a "$LOG"; tail -2 "$OUT/conformance.txt" | head -1 | tee -a "$LOG"
else python3 $ROOT/tools/acceptance-gem-x.py http://127.0.0.1:$P $PART "$OUT" 2>&1 | tee -a "$LOG"; [[ ${pipestatus[1]} == 0 ]] || say "FAIL  the script stopped before its end"; fi
"$CLI" ledger > "$OUT/ledger.txt" 2>&1
finish; trap - EXIT
for s in $GAEA_HOME/Logs/sessions/*.gpp(N); do cp $s "$OUT/"; python3 $SPEC/tools/validate.py --transcript $s > "$OUT/validate.txt" 2>&1 && say "PASS  what Gaea and the worker said to each other follows GPP ($(basename $s))" || say "FAIL  the session $(basename $s): $(tail -1 "$OUT/validate.txt")"; done
say "$(grep -c '^PASS' "$LOG") passed, $(grep -c '^FAIL' "$LOG") failed"; ! grep -q '^FAIL' "$LOG"
