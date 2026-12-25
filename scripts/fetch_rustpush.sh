#!/usr/bin/env bash
set -euo pipefail

RUSTPUSH_COMMIT="3d95df568f137bae4226ab21474db2d50e2a5379"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TARGET_DIR="${REPO_ROOT}/third_party/rustpush"

mkdir -p "${REPO_ROOT}/third_party"

if [ ! -d "${TARGET_DIR}/.git" ]; then
  git clone https://github.com/OpenBubbles/rustpush.git "${TARGET_DIR}"
fi

git -C "${TARGET_DIR}" fetch --depth 1 origin "${RUSTPUSH_COMMIT}"
git -C "${TARGET_DIR}" checkout "${RUSTPUSH_COMMIT}"
git -C "${TARGET_DIR}" -c url."https://github.com/".insteadOf="git@github.com:" submodule update --init --recursive --depth 1

# Match OpenBubbles/openbubbles-app/.github/workflows/build.yml: populate the
# compile-time certs/fairplay/* paths expected by rustpush/src/activation.rs
# from rustpush's own in-repo certs/legacy-fairplay/ directory.
# UnitedBubbles uses the relay-based flow and never asks users for cert files.
if [ -d "${TARGET_DIR}/certs/legacy-fairplay" ]; then
  mkdir -p "${TARGET_DIR}/certs/fairplay"
  cert_names=(
    "4056631661436364584235346952193"
    "4056631661436364584235346952194"
    "4056631661436364584235346952195"
    "4056631661436364584235346952196"
    "4056631661436364584235346952197"
    "4056631661436364584235346952198"
    "4056631661436364584235346952199"
    "4056631661436364584235346952200"
    "4056631661436364584235346952201"
    "4056631661436364584235346952208"
  )
  for name in "${cert_names[@]}"; do
    if [ ! -f "${TARGET_DIR}/certs/fairplay/${name}.pem" ]; then
      cp "${TARGET_DIR}/certs/legacy-fairplay/fairplay.pem" "${TARGET_DIR}/certs/fairplay/${name}.pem"
    fi
    if [ ! -f "${TARGET_DIR}/certs/fairplay/${name}.crt" ]; then
      cp "${TARGET_DIR}/certs/legacy-fairplay/fairplay.crt" "${TARGET_DIR}/certs/fairplay/${name}.crt"
    fi
  done
fi

echo "rustpush ready at ${TARGET_DIR} (${RUSTPUSH_COMMIT})"
