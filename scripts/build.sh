#!/bin/zsh
set -euo pipefail
project_dir="$(cd "$(dirname "$0")/.." && pwd)"
scratch_dir="${INKTRAY_BUILD_CACHE:-$HOME/Library/Caches/Inktray/SwiftBuild}"
mode=development
if [[ "${1:-}" == --release ]]; then
  mode=release
  shift
fi
if [[ $# -gt 1 || "${1:-}" == --* ]]; then
  print -u2 '用法：zsh scripts/build.sh [--release] [输出目录]'
  exit 1
fi
destination="${1:-$project_dir/build}"
swift build --package-path "$project_dir" --scratch-path "$scratch_dir" -c release
binary_dir="$(swift build --package-path "$project_dir" --scratch-path "$scratch_dir" -c release --show-bin-path)"
mkdir -p "$destination"
staging="$(mktemp -d "$destination/.inktray-build.XXXXXX")"
installed=false
cleanup() {
  if [[ "$installed" != true && -e "$staging/previous.app" ]]; then
    print -u2 "安装未完成，旧应用备份保留在：$staging/previous.app"
  else
    rm -rf "$staging"
  fi
}
trap cleanup EXIT
staged_bundle="$staging/Inktray.app"
bundle="$destination/Inktray.app"
mkdir -p "$staged_bundle/Contents/MacOS" "$staged_bundle/Contents/Resources"
cp "$binary_dir/Inktray" "$staged_bundle/Contents/MacOS/Inktray"
staged_plist="$staged_bundle/Contents/Info.plist"
cp "$project_dir/Resources/Info.plist" "$staged_plist"
if [[ "$mode" == development ]]; then
  /usr/bin/plutil -replace CFBundleIdentifier -string app.inktray.desktop.development "$staged_plist"
  /usr/bin/plutil -replace CFBundleDisplayName -string 'InkTray Development' "$staged_plist"
  /usr/bin/plutil -replace CFBundleName -string 'InkTray Development' "$staged_plist"
fi
cp "$project_dir/Resources/AppIcon.icns" "$staged_bundle/Contents/Resources/AppIcon.icns"
cp -R "$project_dir/Resources/Skins" "$staged_bundle/Contents/Resources/Skins"
cp -R "$project_dir/Resources/Pronunciation" "$staged_bundle/Contents/Resources/Pronunciation"
python3 "$project_dir/scripts/local_signing.py" sign "$staged_bundle"
python3 - "$staged_bundle" "$bundle" <<'PY'
from pathlib import Path
import fcntl
import sys
source, target = map(Path, sys.argv[1:])
backup = source.parent / "previous.app"
with (target.parent / ".inktray-install.lock").open("w") as lock:
    fcntl.flock(lock, fcntl.LOCK_EX)
    if target.exists():
        target.rename(backup)
    try:
        source.rename(target)
    except Exception:
        if backup.exists():
            backup.rename(target)
        raise
PY
installed=true
echo "$bundle"
