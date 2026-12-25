#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RUST_DIR="${REPO_ROOT}/rust"
OUT_DIR="${REPO_ROOT}/android/app/src/main/jniLibs"
ABIS="${1:-arm64-v8a}"
API_LEVEL="${ANDROID_API_LEVEL:-26}"

if [ -z "${ANDROID_NDK_HOME:-}" ]; then
  if [ -d "${ANDROID_HOME:-}/ndk/28.2.13676358" ]; then
    export ANDROID_NDK_HOME="${ANDROID_HOME}/ndk/28.2.13676358"
  elif [ -d "/opt/android-sdk/ndk/28.2.13676358" ]; then
    export ANDROID_NDK_HOME="/opt/android-sdk/ndk/28.2.13676358"
  else
    echo "ANDROID_NDK_HOME is not set and NDK 28.2.13676358 was not found" >&2
    exit 1
  fi
fi

if [ ! -d "${REPO_ROOT}/third_party/rustpush" ]; then
  "${REPO_ROOT}/scripts/fetch_rustpush.sh"
fi

IFS=',' read -ra TARGET_ABIS <<< "${ABIS}"
mkdir -p "${OUT_DIR}"

ARGS=()
for abi in "${TARGET_ABIS[@]}"; do
  ARGS+=(-t "${abi}")
done

(cd "${RUST_DIR}" && cargo ndk "${ARGS[@]}" -P "${API_LEVEL}" -o "${OUT_DIR}" \
  build --release --lib)

echo "Built libunitedbubbles_rustpush.so for [${ABIS}] into ${OUT_DIR}"
