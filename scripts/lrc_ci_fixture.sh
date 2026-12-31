#!/bin/bash
# Pack or unpack the minimal encrypted Lightroom Classic runtime bundle needed
# to run `make test-lrc-lite` (`test-lua`, `test-bridge`, and `test-ui`) in CI.
#
# Passphrase must be supplied via the `LRC_CI_FIXTURE_KEY` environment variable.

set -o errexit
set -o nounset
set -o pipefail

readonly REQUIRED_PATHS=(
  "Contents/Info.plist"
  "Contents/PlugIns/Export.lrmodule"
  "Contents/Frameworks/AgKernel.framework"
  "Contents/Frameworks/AgNetClient.agtoolkit"
  "Contents/Frameworks/AgSubstrate.framework"
  "Contents/Frameworks/AgUI.framework"
  "Contents/Frameworks/LightroomSDK.framework"
  "Contents/Frameworks/WichitaFoundation.agtoolkit"
)

usage() {
  cat >&2 <<EOF
Usage:
  LRC_CI_FIXTURE_KEY=... $0 pack <LrC.app> <output.tar.zst.enc>
  LRC_CI_FIXTURE_KEY=... $0 unpack <input.tar.zst.enc> <dest-LrC.app>
EOF
  exit 2
}

require_key() {
  if [[ -z "${LRC_CI_FIXTURE_KEY:-}" ]]; then
    echo "Error: LRC_CI_FIXTURE_KEY environment variable must be set." >&2
    exit 1
  fi
}

cmd_pack() {
  local lrc_app="$1"
  local out_file="$2"
  require_key

  local rel
  for rel in "${REQUIRED_PATHS[@]}"; do
    if [[ ! -e "${lrc_app}/${rel}" ]]; then
      echo "Error: missing required path ${lrc_app}/${rel}" >&2
      exit 1
    fi
  done

  mkdir -p "$(dirname "$out_file")"
  local tmp_out="${out_file}.tmp.$$"
  trap 'rm -f "$tmp_out"' EXIT

  COPYFILE_DISABLE=1 tar -C "$lrc_app" -cf - "${REQUIRED_PATHS[@]}" \
    | zstd -19 -T0 -q -c \
    | openssl enc -aes-256-cbc -pbkdf2 -iter 600000 -md sha256 -salt \
        -pass env:LRC_CI_FIXTURE_KEY -out "$tmp_out"

  mv -f "$tmp_out" "$out_file"
  trap - EXIT
}

cmd_unpack() {
  local in_file="$1"
  local dest_app="$2"
  require_key

  if [[ ! -f "$in_file" ]]; then
    echo "Error: input archive not found: $in_file" >&2
    exit 1
  fi

  mkdir -p "$(dirname "$dest_app")"
  local tmp_dir="${dest_app}.tmp.$$"
  rm -rf "$tmp_dir"
  mkdir -p "$tmp_dir"
  trap 'rm -rf "$tmp_dir"' EXIT

  openssl enc -d -aes-256-cbc -pbkdf2 -iter 600000 -md sha256 \
      -pass env:LRC_CI_FIXTURE_KEY -in "$in_file" \
    | zstd -d -q -c \
    | tar -C "$tmp_dir" -xf -

  if [[ ! -f "${tmp_dir}/Contents/Info.plist" ]]; then
    echo "Error: unpacked bundle missing Contents/Info.plist" >&2
    exit 1
  fi

  rm -rf "$dest_app"
  mv "$tmp_dir" "$dest_app"
  trap - EXIT
}

if [[ $# -ne 3 ]]; then
  usage
fi

case "$1" in
  pack)
    cmd_pack "$2" "$3"
    ;;
  unpack)
    cmd_unpack "$2" "$3"
    ;;
  *)
    usage
    ;;
esac
