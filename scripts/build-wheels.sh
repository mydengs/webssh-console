#!/bin/bash
# Pre-build offline wheels for old distros (CentOS 7 + python3.7) from any networked machine.
# usage: bash scripts/build-wheels.sh <out_dir> [python_version=37]
set -e
OUT=${1:?usage: build-wheels.sh <out_dir> [pyver]}
VER=${2:-37}
cd "$(dirname "$0")/.."
REQ=req${VER}.txt
mkdir -p "$OUT"
PIP=$(command -v pip3 || command -v pip)
$PIP download -q -d "$OUT" --only-binary=:all: \
  --python-version "$VER" --implementation cp \
  --abi cp${VER}m --abi abi3 --abi none \
  --platform manylinux2014_x86_64 --platform manylinux2010_x86_64 \
  --platform manylinux1_x86_64 --platform any \
  -r "$REQ"
$PIP download -q -d "$OUT" --only-binary=:all: \
  --python-version "$VER" --implementation cp --abi none --platform any \
  'pip==23.3.2' 'setuptools==58.1.0' 'wheel==0.38.4'
cp "$REQ" "$OUT/"
echo "wheels ready in $OUT ($(ls "$OUT" | wc -l) files)"
echo "then: bash scripts/install.sh --offline $OUT/$(basename $REQ) $OUT"
