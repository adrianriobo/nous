#!/usr/bin/env bash
# Guards that the skills-builder stage is identical in the pi and OCE
# Containerfiles. The stage is duplicated on purpose (each file must be
# self-contained for podman and for external consumers); this test fails
# the build when one file drifts from the other.
set -euo pipefail

cd "$(dirname "$0")/.."

block() {
  awk '/^# ── Skills builder/{f=1} f && /^# ── (RTK builder|nous-oce:)/{f=0} f' "$1"
}

pi_block=$(block Containerfile.nous)
oce_block=$(block Containerfile.nous-oce)

if [ -z "$pi_block" ]; then
  echo "check-containerfile-shared: no skills-builder block in Containerfile.nous" >&2
  exit 1
fi
if [ -z "$oce_block" ]; then
  echo "check-containerfile-shared: no skills-builder block in Containerfile.nous-oce" >&2
  exit 1
fi

if [ "$pi_block" != "$oce_block" ]; then
  echo "check-containerfile-shared: skills-builder differs between the two files:" >&2
  diff <(printf '%s\n' "$pi_block") <(printf '%s\n' "$oce_block") >&2 || true
  echo "Fix one file, or extract the change on purpose in both." >&2
  exit 1
fi

echo "check-containerfile-shared: skills-builder is identical in both files"
