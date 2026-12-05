#!/usr/bin/env bash
# Download the exact wheels the VM installs (Debian 13 = CPython 3.13, x86_64, glibc 2.41) into infra/main/wheelhouse/.
# pip --require-hashes refuses any file whose sha256 is not in files/*requirements.txt (compiled with
# `uv pip compile --generate-hashes`), so the wheelhouse is byte-identical on every machine. The VM checks the
# same hashes again before installing. Re-run after changing a requirements file.
set -euo pipefail
cd "$(dirname "$0")"
rm -rf wheelhouse && mkdir wheelhouse
for req in files/requirements.txt files/uv-requirements.txt; do
  uvx --from 'pip==25.3' pip download --quiet --disable-pip-version-check --no-deps --only-binary=:all: \
    --implementation cp --python-version 3.13 --abi cp313 --abi abi3 --abi none \
    --platform manylinux_2_28_x86_64 --platform manylinux_2_17_x86_64 --platform manylinux2014_x86_64 \
    --platform manylinux_2_5_x86_64 --platform manylinux1_x86_64 --platform any \
    --require-hashes -r "$req" -d wheelhouse
done
n=$(find wheelhouse -name '*.whl' | wc -l)
want=$(grep -cE '^[a-z0-9]' files/requirements.txt files/uv-requirements.txt | awk -F: '{s+=$2} END {print s}')
echo "wheelhouse: $n wheels (expected $want)"
test "$n" -eq "$want"
