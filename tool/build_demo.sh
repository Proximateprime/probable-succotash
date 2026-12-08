#!/usr/bin/env bash
# Builds the public CoverTrack web demo (no sign-in, sample data) and zips
# it for Netlify Drop.
#
#   tool/build_demo.sh [output.zip]
set -euo pipefail
cd "$(dirname "$0")/.."

out="${1:-build/covertrack-demo-web.zip}"

# The demo keeps its data in the page, so it gets no real backend address
# or key: these placeholders keep the live project's out of the build.
flutter build web --release -t lib/main_demo.dart --base-href / --no-tree-shake-icons --no-wasm-dry-run \
  --dart-define=SUPABASE_URL=https://demo.invalid \
  --dart-define=SUPABASE_ANON_KEY=demo-no-backend

# The demo's own page: the intro, and the hook the app waits on to start.
cp web_demo/index.html build/web/index.html
python3 - <<'PY'
import json, pathlib
p = pathlib.Path('build/web/manifest.json')
m = json.loads(p.read_text())
m.update(name='CoverTrack demo', short_name='CoverTrack',
         background_color='#07080d', theme_color='#07080d')
p.write_text(json.dumps(m, indent=2))
PY


mkdir -p "$(dirname "$out")"
rm -f "$out"
(cd build/web && zip -qr - .) > "$out"
echo "Demo zip: $out"
