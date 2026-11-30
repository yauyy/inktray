#!/bin/zsh
set -euo pipefail
project_dir="$(cd "$(dirname "$0")/.." && pwd)"
scratch_dir="${INKTRAY_BUILD_CACHE:-$HOME/Library/Caches/Inktray/SwiftBuild}"
swift run --package-path "$project_dir" --scratch-path "$scratch_dir" InktrayCoreChecks
zsh "$project_dir/scripts/build.sh"
"$project_dir/build/Inktray.app/Contents/MacOS/Inktray" --self-test --output "${1:-$project_dir/docs/acceptance/local-self-check}"
