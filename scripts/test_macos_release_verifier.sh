#!/bin/bash
set -euo pipefail

export PATH=/usr/bin:/bin:/usr/sbin:/sbin
root=$(cd -- "$(dirname -- "$0")/.." && pwd -P)
if [[ $(uname -s) != Darwin || $EUID -eq 0 ]]; then
  echo "Run this test as a normal user on a macOS builder." >&2
  exit 1
fi

scratch=$(mktemp -d "${TMPDIR:-/tmp}/chronos-macos-test.XXXXXXXX")
source_tree="$scratch/Source With Spaces"
release="$scratch/Release With Spaces"
blocked="$release/Unreadable Folder"
trap 'chmod 700 "$blocked" 2>/dev/null || true; rm -rf -- "$scratch"' EXIT

export HOME="$scratch/home" GIT_CONFIG_NOSYSTEM=1
mkdir -p "$HOME" "$source_tree/bin" "$release/bin" "$release/releases" \
  "$release/erts-1/bin" "$release/lib/chronos-3.2.0/priv/native" \
  "$release/lib/phoenix-1.7.0/priv/static" "$release/lib/phoenix_live_view-0.20.0/priv/static"

git -C "$root" ls-files -z -- priv/static/ > "$scratch/source-assets"
while IFS= read -r -d '' file; do
  mkdir -p "$source_tree/${file%/*}"
  cp "$root/$file" "$source_tree/$file"
done < "$scratch/source-assets"
cp "$root/bin/verify-macos-release" "$source_tree/bin/"
git -C "$source_tree" init -q
git -C "$source_tree" add -- priv/static
audit=("$source_tree/bin/verify-macos-release" --audit "$release")

printf '#!/bin/sh\nexit 99\n' > "$release/bin/chronos"
chmod +x "$release/bin/chronos"
printf '1 3.2.0' > "$release/releases/start_erl.data"
printf 'int main(void) { return 0; }\n' | clang -arch arm64 -x c - -o "$release/erts-1/bin/beam.smp"
nif="$release/lib/chronos-3.2.0/priv/native/chronos_dsp.so"
printf 'void fixture(void) {}\n' | clang -arch arm64 -dynamiclib -x c - \
  -install_name '@loader_path/chronos_dsp.so' -o "$nif"
printf 'synthetic phoenix\n' > "$release/lib/phoenix-1.7.0/priv/static/phoenix.js"
live_view="$release/lib/phoenix_live_view-0.20.0/priv/static/phoenix_live_view.js"
printf 'synthetic live view\n' > "$live_view"
studio="$release/lib/chronos-3.2.0/priv/static"
ditto "$source_tree/priv/static" "$studio"

expect_failure() {
  local diagnostic=$1
  if "${audit[@]}" > "$scratch/result" 2>&1; then
    printf 'Unexpected audit success; expected %s\n' "$diagnostic" >&2
    exit 1
  fi
  grep -Fq "$diagnostic" "$scratch/result" || { cat "$scratch/result" >&2; exit 1; }
  if grep -q '^PASS:' "$scratch/result"; then
    cat "$scratch/result" >&2
    exit 1
  fi
}

"${audit[@]}"
beam="$release/erts-1/bin/beam.smp"
cp "$beam" "$scratch/valid-beam"
cp "$nif" "$scratch/valid-nif"
cp "$nif" "$beam"
chmod +x "$beam"
expect_failure "ERTS is not an arm64 Mach-O executable."
cp "$scratch/valid-beam" "$beam"
cp "$beam" "$nif"
expect_failure "Rust DSP is not an arm64 Mach-O dylib or bundle."
cp "$scratch/valid-nif" "$nif"

printf 'unreadable fixture\n' > "$release/Unreadable File"
chmod 000 "$release/Unreadable File"
expect_failure "Staged release file is not readable: Unreadable File."
chmod 600 "$release/Unreadable File"
rm "$release/Unreadable File"

ln -s "$release" "$scratch/Root Link"
audit=("$source_tree/bin/verify-macos-release" --audit "$scratch/Root Link/")
expect_failure "Staged release root is a symlink."
audit=("$source_tree/bin/verify-macos-release" --audit "$release")

for asset in js/sim_canvas.js js/dsp_charts.js js/shared.js js/waterfall.js vendor/three.core.min.js; do
  mv "$studio/$asset" "$scratch/removed"
  expect_failure "Missing studio asset: $asset"
  mv "$scratch/removed" "$studio/$asset"
done
printf 'corrupt package\n' > "$studio/js/shared.js"
expect_failure "Packaged studio asset differs from source: js/shared.js"
cp "$source_tree/priv/static/js/shared.js" "$studio/js/shared.js"
rm "$source_tree/priv/static/js/shared.js"
expect_failure "Missing or empty source studio asset: js/shared.js"
cp "$studio/js/shared.js" "$source_tree/priv/static/js/shared.js"

mv "$live_view" "$scratch/removed"
expect_failure "Expected one bundled framework asset: phoenix_live_view.js"
mv "$scratch/removed" "$live_view"

mkdir "$blocked"
chmod 000 "$blocked"
expect_failure "Could not traverse the entire staged release."
chmod 700 "$blocked"
ln -s "$studio/app.js" "$blocked/Extra Link"
expect_failure "Staged release contains a symlink:"
audit=("$source_tree/bin/verify-macos-release" --smoke "$release")
expect_failure "Staged release contains a symlink:"
audit=("$source_tree/bin/verify-macos-release" --audit "$release")
rm "$blocked/Extra Link"
# Framework leaf names need not end in .dylib; validate the selected slice.
framework="$release/bin/Probe Framework.framework"
mkdir "$framework"
target="$framework/Probe Framework"
printf 'int probe(void) { return 0; }\n' > "$scratch/probe.c"
printf 'int probe(void); int main(void) { return probe(); }\n' > "$scratch/main.c"
clang -arch arm64 -dynamiclib "$scratch/probe.c" \
  -install_name '@loader_path/Probe Framework.framework/Probe Framework' -o "$target"
clang -arch arm64 "$scratch/main.c" "$target" -o "$release/bin/probe"
"${audit[@]}"

mv "$target" "$scratch/arm64"
printf 'not a library\n' > "$target"
wrong_kind='Expected bundled arm64 Mach-O dylib: bin/probe -> @loader_path/Probe Framework.framework/Probe Framework'
expect_failure "$wrong_kind"
cp "$release/erts-1/bin/beam.smp" "$target"
expect_failure "$wrong_kind"
clang -arch x86_64 -dynamiclib "$scratch/probe.c" -o "$target"
expect_failure "$wrong_kind"

mv "$target" "$scratch/x86_64"
lipo -create "$scratch/x86_64" "$scratch/arm64" -output "$target"
"${audit[@]}"
lipo -create "$scratch/x86_64" "$release/erts-1/bin/beam.smp" -output "$target"
expect_failure "$wrong_kind"
clang -arch arm64 -dynamiclib "$scratch/probe.c" \
  -install_name '/usr/lib/../lib/chronos-fixture.dylib' -o "$target"
clang -arch arm64 "$scratch/main.c" "$target" -o "$release/bin/probe"
expect_failure "External or unresolved load: bin/probe -> /usr/lib/../lib/chronos-fixture.dylib"
clang -arch arm64 -dynamiclib "$scratch/probe.c" \
  -install_name '@loader_path/Probe Framework.framework/Probe Framework' -o "$target"
clang -arch arm64 "$scratch/main.c" "$target" -Wl,-rpath,/opt/chronos-fixture -o "$release/bin/probe"
expect_failure "Unexpected runtime search path or embedded loader environment: bin/probe"
rm "$release/bin/probe"

bundle="$scratch/Chronos Studio.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
ditto "$release" "$bundle/Contents/Resources/chronos"
cp "$root/scripts/macos/Info.plist" "$bundle/Contents/Info.plist"
cp "$beam" "$bundle/Contents/MacOS/ChronosStudio"
audit=("$source_tree/bin/verify-macos-release" --audit "$bundle")
"${audit[@]}"
cp "$nif" "$bundle/Contents/MacOS/ChronosStudio"
expect_failure "Studio launcher is not an arm64 Mach-O executable."
cp "$beam" "$bundle/Contents/MacOS/ChronosStudio"
bundle_nif="$bundle/Contents/Resources/chronos/lib/chronos-3.2.0/priv/native/chronos_dsp.so"
printf 'void fixture(void) {}\n' | clang -arch arm64 -dynamiclib -x c - -o "$bundle_nif"
expect_failure "App NIF has a nonportable install ID."
cp "$nif" "$bundle_nif"
mkfifo "$bundle/Contents/Resources/Not An Asset"
expect_failure "Staged entry is not a regular file: Contents/Resources/Not An Asset."

echo "PASS: macOS release verifier checked missing, changed, inaccessible and wrong-kind dependencies."
