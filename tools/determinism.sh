#!/bin/sh
# Bit-identity check (Linux, macOS): unwraps every case of
# tools/determinism_cases.txt with --uv-hash and writes one line per hash to
# out/determinism/hashes-<label>.txt. Run tools/determinism.ps1 on Windows,
# then compare the two lists:  diff hashes-windows.txt hashes-linux.txt
#   tools/determinism.sh [EXE] [LABEL]   (default: out/OzoneUV, the OS name)
# Run from the repository folder. Models must be byte-identical copies
# (git checkout; check with sha256sum samples/*.obj).
set -u
EXE=${1:-out/OzoneUV}
LABEL=${2:-$(uname -s | tr 'A-Z' 'a-z')}
DIR=out/determinism
mkdir -p "$DIR"
LIST="$DIR/hashes-$LABEL.txt"
: > "$LIST"
sha() { if command -v sha256sum >/dev/null; then sha256sum "$1" | cut -d' ' -f1; else shasum -a 256 "$1" | cut -d' ' -f1; fi; }
for m in samples/*.obj; do echo "model $(basename "$m") $(sha "$m")" >> "$LIST"; done
grep -v '^#' tools/determinism_cases.txt | grep -v '^ *$' | while IFS='|' read -r name model ext opts; do
	name=$(echo $name); model=$(echo $model); ext=$(echo $ext)
	out="$DIR/$name.$ext"
	rm -f "$out"
	# shellcheck disable=SC2086 # options are split on purpose
	if ! log=$("$EXE" "$model" "$out" $opts --uv-hash 2>&1); then
		echo "$name FAILED" >> "$LIST"
		echo "$name: FAILED"; echo "$log" | tail -3
		continue
	fi
	echo "$log" | grep '^uv-hash ' | while read -r _ what h; do echo "$name $what $h" >> "$LIST"; done
	echo "$name file.$ext $(sha "$out")" >> "$LIST"
	echo "$name: done"
done
echo "wrote $LIST"
