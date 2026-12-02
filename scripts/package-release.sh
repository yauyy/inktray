#!/bin/zsh
set -euo pipefail

if [[ $# != 2 || "$1" != arm64 ]]; then
  print -u2 '用法：zsh scripts/package-release.sh arm64 <输出目录>（仅打包 Apple 芯片版本）'
  exit 1
fi

arch="$1"
host_arch="$(uname -m)"
if [[ "$arch" != "$host_arch" ]]; then
  print -u2 "构建 $arch 需要对应架构的运行器，当前架构为 $host_arch。"
  exit 1
fi

project_dir="$(cd "$(dirname "$0")/.." && pwd)"
source_plist="$project_dir/Resources/Info.plist"
version="$(plutil -extract CFBundleShortVersionString raw "$source_plist")"
if [[ ! "$version" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]]; then
  print -u2 "应用版本号需要使用三段式数字，当前为 $version。"
  exit 1
fi

mkdir -p "$2"
output_dir="$(cd "$2" && pwd -P)"
work_dir="$(mktemp -d "$output_dir/.inktray-package.XXXXXX")"
mount_dir="$work_dir/mounted"
attached=false
cleanup() {
  if [[ "$attached" == true ]] && ! hdiutil detach "$mount_dir" >/dev/null; then
    print -u2 "磁盘映像仍挂载在 $mount_dir。"
    return 1
  fi
  rm -rf "$work_dir"
}
trap cleanup EXIT

zsh "$project_dir/scripts/build.sh" --release "$work_dir/build"
bundle="$work_dir/build/Inktray.app"
stage="$work_dir/stage"
mkdir -p "$stage" "$mount_dir"
ditto "$bundle" "$stage/Inktray.app"
ln -s /Applications "$stage/Applications"

dmg_name="Inktray-$version-macOS-$arch.dmg"
dmg="$work_dir/$dmg_name"
hdiutil create -volname "InkTray $version" -srcfolder "$stage" -fs HFS+ -format UDZO "$dmg"
hdiutil verify "$dmg"
hdiutil attach "$dmg" -readonly -nobrowse -noautoopen -mountpoint "$mount_dir"
attached=true

test "$(readlink "$mount_dir/Applications")" = /Applications
installed_app="$work_dir/installed/Inktray.app"
ditto "$mount_dir/Inktray.app" "$installed_app"
cmp "$source_plist" "$installed_app/Contents/Info.plist"
binary="$installed_app/Contents/MacOS/Inktray"
binary_arch="$(lipo -archs "$binary")"
if [[ "$binary_arch" != "$arch" ]]; then
  print -u2 "DMG 中应用的架构为 $binary_arch，预期为 $arch。"
  exit 1
fi
cmp "$bundle/Contents/MacOS/Inktray" "$binary"
codesign --verify --deep --strict "$installed_app"
hdiutil detach "$mount_dir"
attached=false

mv -f "$dmg" "$output_dir/$dmg_name"
shasum -a 256 "$output_dir/$dmg_name"
