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

# Match OpenBubbles/rustpush/.github/workflows/build.yml for open builds without
# bundling Apple FairPlay activation keys. Pass FAIRPLAY_CERTS_DIR=/path/to/keys
# locally when building for live Apple activation.
if [ -n "${FAIRPLAY_CERTS_DIR:-}" ] && [ -d "${FAIRPLAY_CERTS_DIR}" ]; then
  mkdir -p "${TARGET_DIR}/certs/fairplay"
  cp -f "${FAIRPLAY_CERTS_DIR}"/*.pem "${TARGET_DIR}/certs/fairplay/"
  cp -f "${FAIRPLAY_CERTS_DIR}"/*.crt "${TARGET_DIR}/certs/fairplay/"
  echo "Installed custom FairPlay certs from ${FAIRPLAY_CERTS_DIR}"
elif [ -d "${TARGET_DIR}/certs/legacy-fairplay" ]; then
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
  echo "Note: using legacy CI placeholder FairPlay certs (set FAIRPLAY_CERTS_DIR for live registration)."
fi

echo "rustpush ready at ${TARGET_DIR} (${RUSTPUSH_COMMIT})"
