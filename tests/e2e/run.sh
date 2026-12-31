#!/bin/bash
# End-to-end Lightroom Classic -runLua runner isolated in /tmp.
set -euo pipefail

repo_root=$(cd "$(dirname "$0")/../.." && pwd -P)
lrc_app="${LRC_APP:-/Applications/Adobe Lightroom Classic/Adobe Lightroom Classic.app}"
lrc_bin="$lrc_app/Contents/MacOS/Adobe Lightroom Classic"
lrc_support_dir="$HOME/Library/Application Support/Adobe/Lightroom"
config_lua="$lrc_support_dir/config.lua"
pref_domain="com.adobe.LightroomClassicCC7"
crash_backup="/tmp/lrexportheic-prefs-crash-backup.plist"

! pgrep -x "Adobe Lightroom Classic" >/dev/null 2>&1 || {
  echo "error: Quit Adobe Lightroom Classic before running E2E tests." >&2
  exit 1
}
[[ -x "$lrc_bin" ]] || { echo "error: Missing $lrc_bin" >&2; exit 1; }
[[ ! -e "$crash_backup" ]] || { echo "error: Leftover $crash_backup exists" >&2; exit 1; }

plugin_path="${PLUGIN_PATH:-$repo_root/build-debug/ExportHEIC.lrdevplugin}"
tool_bin="${TOOL_BIN:-$repo_root/tests/TestImageTool/heic-test-tool}"
fixtures_dir="${FIXTURES_DIR:-$repo_root/tests/fixtures/e2e}"
for req in "$plugin_path" "$tool_bin" "$fixtures_dir/manifest.json"; do
  [[ -e "$req" ]] || { echo "error: Missing $req" >&2; exit 1; }
done
abs_path() {
  printf '%s/%s\n' "$(cd "$(dirname "$1")" && pwd -P)" "$(basename "$1")"
}
plugin_path=$(abs_path "$plugin_path")
tool_bin=$(abs_path "$tool_bin")
fixtures_dir=$(abs_path "$fixtures_dir")

work_dir=$(mktemp -d /tmp/lrexportheic-e2e.XXXXXX)
private_work_dir=$(cd "$work_dir" && pwd -P)
[[ "$private_work_dir" == /private/tmp/* ]] || { rm -rf "$work_dir"; exit 1; }

had_config=0
had_prefs=0
restored=0
lrc_pid=""
config_bak="$work_dir/config.lua.bak"
pref_bak="$work_dir/prefs.bak.plist"
pref_before="$work_dir/prefs_before.txt"

stop_lrc() {
  [[ -n "$lrc_pid" ]] || return 0
  if kill -0 "$lrc_pid" >/dev/null 2>&1; then
    kill -TERM "$lrc_pid" 2>/dev/null || true
    local j
    for ((j = 0; j < 25; j++)); do
      kill -0 "$lrc_pid" >/dev/null 2>&1 || break
      sleep 0.2
    done
    if kill -0 "$lrc_pid" >/dev/null 2>&1; then
      kill -KILL "$lrc_pid" 2>/dev/null || true
    fi
  fi
  wait "$lrc_pid" 2>/dev/null || true
  lrc_pid=""
}

restore_state() {
  [[ "$restored" -eq 1 ]] && return 0
  restored=1
  if [[ "$had_config" -eq 1 ]]; then
    cp -p "$config_bak" "$config_lua" && cmp -s "$config_bak" "$config_lua"
  else
    rm -f "$config_lua" && [[ ! -e "$config_lua" ]]
  fi
  if [[ "$had_prefs" -eq 1 ]]; then
    if [[ -s "$pref_bak" ]] && plutil -lint "$pref_bak" >/dev/null 2>&1; then
      defaults delete "$pref_domain" >/dev/null 2>&1 || true
      defaults import "$pref_domain" "$pref_bak"
      defaults read "$pref_domain" >"$work_dir/prefs_after.txt"
      diff -u "$pref_before" "$work_dir/prefs_after.txt" >&2 || return 1
      rm -f "$crash_backup"
    fi
  else
    defaults delete "$pref_domain" >/dev/null 2>&1 || true
  fi
}

cleanup() {
  local code=$?
  trap - EXIT INT TERM
  stop_lrc
  restore_state || code=1
  [[ "${KEEP_E2E_ARTIFACTS:-${KEEP_LRC_E2E_ARTIFACTS:-0}}" == "1" ]] || rm -rf "$work_dir"
  exit "$code"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

mkdir -p "$work_dir/sources" "$work_dir/catalog" "$lrc_support_dir"
cp -R "$fixtures_dir/." "$work_dir/sources/"
[[ -f "$config_lua" ]] && { had_config=1; cp -p "$config_lua" "$config_bak"; }
if defaults read "$pref_domain" >"$pref_before" 2>/dev/null; then
  had_prefs=1
  defaults export "$pref_domain" "$pref_bak" && plutil -lint "$pref_bak" >/dev/null
  cp -p "$pref_bak" "$crash_backup"
fi
defaults write "$pref_domain" shouldShowWhatsNew -bool false

cat >"$config_lua" <<'EOF'
atYourOwnRisk = { runLuaCLI = true }
startupOverrides = { forceCreateCatalogFromCommandLine = true }
locationModule = { enableReverseGeocodeService = false }
EOF

cat >"$work_dir/bootstrap.lua" <<EOF
_G.LRC_E2E_CONFIG = {
  repoRoot = [[$repo_root]], workDir = [[$work_dir]], privateWorkDir = [[$private_work_dir]],
  pluginPath = [[$plugin_path]], toolBin = [[$tool_bin]], lrcApp = [[$lrc_app]],
}
dofile([[$repo_root/tests/e2e/runner.lua]])
EOF

t0=$(date +%s)
"$lrc_bin" -noSplashScreenOnStartup -catalog "$work_dir/catalog/e2e.lrcat" \
  -runLua "dofile([[$work_dir/bootstrap.lua]])" \
  >"$work_dir/lrc_stdout.log" 2>"$work_dir/lrc_stderr.log" &
lrc_pid=$!

timed_out=0
for ((i = 0; i < ${E2E_TIMEOUT_SECONDS:-240}; i++)); do
  kill -0 "$lrc_pid" >/dev/null 2>&1 || break
  sleep 1
done
if kill -0 "$lrc_pid" >/dev/null 2>&1; then
  echo "error: Lightroom Classic E2E timed out after ${E2E_TIMEOUT_SECONDS:-240}s." >&2
  timed_out=1
  stop_lrc
  lrc_rc=124
else
  lrc_rc=0
  wait "$lrc_pid" || lrc_rc=$?
  lrc_pid=""
fi
echo "==> Lightroom Classic exited in $(($(date +%s) - t0))s (status $lrc_rc)."

[[ -f "$work_dir/suite.log" ]] && cat "$work_dir/suite.log"

suite_code=1
if [[ "$timed_out" -eq 0 && -f "$work_dir/exit_code" ]]; then
  suite_code=$(cat "$work_dir/exit_code")
fi
if [[ "$lrc_rc" -ne 0 && "$suite_code" -eq 0 ]]; then
  suite_code="$lrc_rc"
fi

if [[ "$suite_code" -ne 0 ]]; then
  for log_file in "$work_dir/lrc_stdout.log" "$work_dir/lrc_stderr.log"; do
    if [[ -s "$log_file" ]]; then
      echo "==> $(basename "$log_file"):" >&2
      cat "$log_file" >&2
    fi
  done
fi

restore_state && ! pgrep -x "Adobe Lightroom Classic" >/dev/null 2>&1
echo "==> Lightroom Classic preferences 100% restored and verified."
exit "$suite_code"
