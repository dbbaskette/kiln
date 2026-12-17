#!/usr/bin/env bash
# Adapted from macos-test-suite/scripts/tart-test-vm.sh for Kiln's two guest OSes.
# Retain the same argv, mount, result, cancellation and cleanup contract.
set -euo pipefail
export TART_NO_AUTO_PRUNE=1
command_pid=0

usage() {
  cat <<'EOF'
Usage: bash scripts/tart-test-vm.sh --project PATH --name SLUG --guest SCRIPT --base VM [--auto] [--keep] [--dry-run]

Clone a stopped Tart base VM, mount the project read-only and a persistent
results directory read-write, then open the clone. With --auto, run the guest
script through Tart Guest Agent and shut down the clone automatically. The guest
script must write PASS to the mounted results/result.txt on success.

Shut down the guest to finish. Disposable clones are stopped and deleted on
success, failure, and interruption. Logs remain on the host. --keep retains
this run's stopped clone for explicitly requested debugging.
EOF
}

base_name=""
project_path=""
suite_name=""
guest_script=""
keep=0
dry_run=0
auto=0
while (($#)); do
  case "$1" in
    --project)
      (($# >= 2)) || { usage >&2; exit 2; }
      project_path="$2"
      shift 2
      ;;
    --name)
      (($# >= 2)) || { usage >&2; exit 2; }
      suite_name="$2"
      shift 2
      ;;
    --guest)
      (($# >= 2)) || { usage >&2; exit 2; }
      guest_script="$2"
      shift 2
      ;;
    --base)
      (($# >= 2)) || { usage >&2; exit 2; }
      base_name="$2"
      shift 2
      ;;
    --keep) keep=1; shift ;;
    --auto) auto=1; shift ;;
    --dry-run) dry_run=1; shift ;;
    --help|-h) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
  esac
done

[[ -n "$project_path" && -n "$suite_name" && -n "$guest_script" && -n "$base_name" ]] || {
  usage >&2
  exit 2
}
[[ "$suite_name" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || {
  printf 'Invalid test suite name: %s\n' "$suite_name" >&2
  exit 2
}
base_pattern='^[A-Za-z0-9][A-Za-z0-9._ -]{0,90}$'
[[ "$base_name" =~ $base_pattern && "$base_name" != *" " && "$base_name" != *. ]] || {
  printf 'Invalid Tart base VM name: %s\n' "$base_name" >&2
  exit 2
}
[[ "$guest_script" =~ ^[A-Za-z0-9_./-]+$ && "$guest_script" != /* && "/$guest_script/" != */../* ]] || {
  printf 'Guest script must be a safe relative project path: %s\n' "$guest_script" >&2
  exit 2
}
[[ "$(uname -s)" == Darwin ]] || { printf 'Tart VM testing requires macOS.\n' >&2; exit 1; }
command -v tart >/dev/null || { printf 'Install Tart first.\n' >&2; exit 1; }
command -v node >/dev/null || { printf 'Install Node.js on the host first.\n' >&2; exit 1; }

project_root="$(cd "$project_path" && pwd -P)"
[[ "$project_root" != *:* ]] || { printf 'Project path cannot contain a colon for Tart sharing.\n' >&2; exit 1; }
[[ -f "$project_root/$guest_script" ]] || { printf 'Guest script not found: %s\n' "$project_root/$guest_script" >&2; exit 1; }
runs_root="${TART_TEST_RUNS_DIR:-$HOME/Library/Logs/MacOS Test Suite/$suite_name}"
[[ "$runs_root" == /* && "$runs_root" != *:* ]] || {
  printf 'Results directory must be an absolute path without a colon.\n' >&2
  exit 1
}
if ((dry_run)); then
  printf 'Base VM: %s\nRead-only source: %s\nGuest script: %s\nPersistent results: %s\n' "$base_name" "$project_root" "$guest_script" "$runs_root"
  if ((auto)); then
    printf 'Will clone the base, run the guest test headlessly, then stop and delete the guest (unless --keep).\n'
  else
    printf 'Will clone the base, mount source and results, and open the guest.\n'
  fi
  exit 0
fi

bounded_tart() {
  node - "$@" <<'JS' &
const {spawn} = require('node:child_process');
const [seconds, ...args] = process.argv.slice(2);
const child = spawn('tart', args, {stdio: ['ignore', 'inherit', 'inherit']});
let interrupted = 0, forced;
const timer = setTimeout(() => { interrupted = 124; child.kill('SIGKILL'); }, Number(seconds)*1000);
for (const [signal, code] of [['SIGINT',130], ['SIGTERM',143]]) {
  process.on(signal, () => {
    interrupted = code;
    child.kill(signal);
    forced ??= setTimeout(() => child.kill('SIGKILL'), 5000);
  });
}
child.on('error', error => { console.error(`Tart ${args[0]} failed: ${error.code}`); clearTimeout(timer); process.exit(1); });
child.on('exit', code => { clearTimeout(timer); clearTimeout(forced); process.exit(interrupted || code || (code === 0 ? 0 : 1)); });
JS
  command_pid=$!
  local command_status=0
  wait "$command_pid" || command_status=$?
  command_pid=0
  return "$command_status"
}

vm_state() {
  bounded_tart 15 get "$1" --format json | node -e '
  let json = "";
  process.stdin.on("data", chunk => { json += chunk; });
  process.stdin.on("end", () => {
    const vm = JSON.parse(json);
    if (typeof vm.Running !== "boolean") process.exit(1);
    process.stdout.write(vm.Running ? "running" : "stopped");
  });'
}

platform="${KILN_VM_PLATFORM:-macos}"
actual="$(bounded_tart 15 get "$base_name" --format json | node -pe 'JSON.parse(require("fs").readFileSync(0, "utf8")).OS')"
[[ "$actual:$platform" == darwin:macos || "$actual:$platform" == linux:linux-vm ]] || {
  printf 'Wrong guest OS for %s. Expected %s.\n' "$base_name" "$platform" >&2
  exit 1
}
base_state="$(vm_state "$base_name")"
[[ "$base_state" == stopped ]] || {
  printf 'Base VM %s must exist and be stopped (current state: %s).\n' "$base_name" "$base_state" >&2
  exit 1
}

vm_name="$suite_name-test-$(date -u +%Y%m%d%H%M%S)-$$-$(node -e 'process.stdout.write(require("node:crypto").randomBytes(4).toString("hex"))')"
umask 077
mkdir -p "$runs_root"
results_dir="$runs_root/$vm_name"
mkdir "$results_dir"
clone_created=0
run_pid=0

cleanup() {
  local exit_code=$? state cleanup_failed=0
  trap - EXIT INT TERM
  if ((command_pid)); then
    kill -TERM "$command_pid" 2>/dev/null || true
    wait "$command_pid" 2>/dev/null || true
  fi
  if ((clone_created)); then
    state=$(vm_state "$vm_name" 2>> "$results_dir/cleanup.log") || state=unknown
    if [[ "$state" != stopped ]]; then
      bounded_tart 30 stop "$vm_name" >> "$results_dir/cleanup.log" 2>&1 || true
      state=$(vm_state "$vm_name" 2>> "$results_dir/cleanup.log") || state=unknown
    fi
    if ((keep)); then
      if [[ "$state" == stopped ]]; then
        printf 'Retained stopped test VM (--keep): %s\n' "$vm_name"
      else
        cleanup_failed=1
      fi
    elif [[ "$state" != unknown || -e "${TART_HOME:-$HOME/.tart}/vms/$vm_name" ]]; then
      # Tart delete acquires the VM lock and refuses a still-running VM. It can
      # also remove incomplete disks for which `tart get` fails.
      if bounded_tart 30 delete "$vm_name" >> "$results_dir/cleanup.log" 2>&1 &&
         [[ ! -e "${TART_HOME:-$HOME/.tart}/vms/$vm_name" ]]; then
        printf 'Deleted test VM: %s\n' "$vm_name"
      else
        cleanup_failed=1
      fi
    fi
    if ((cleanup_failed)); then
      printf 'CLEANUP FAILED: %s may remain. See %s/cleanup.log\n' "$vm_name" "$results_dir" >&2
      ((exit_code != 0)) || exit_code=1
    fi
  fi
  # Never wait indefinitely after failed shutdown. The exact VM is recorded for recovery.
  if ((run_pid > 0)) && ! kill -0 "$run_pid" 2>/dev/null; then wait "$run_pid" 2>/dev/null || true; fi
  if ((exit_code == 0)); then printf 'PASS\n' > "$results_dir/success.txt"; fi
  printf '%s\n' "$exit_code" > "$results_dir/exit-code.txt"
  printf 'Test results: %s\n' "$results_dir"
  exit "$exit_code"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
if ((keep)); then touch "$results_dir/keep-clone"; fi

printf 'Project: %s\nTest suite: %s\nBase VM: %s\nTest VM: %s\n' \
  "$project_root" "$suite_name" "$base_name" "$vm_name" > "$results_dir/run.txt"
if git -C "$project_root" rev-parse HEAD >/dev/null 2>&1; then
  printf 'Source commit: %s\n' "$(git -C "$project_root" rev-parse HEAD)" >> "$results_dir/run.txt"
  git -C "$project_root" status --short >> "$results_dir/run.txt"
fi
printf 'Results directory: %s\n' "$results_dir"
[[ ! -e "${TART_HOME:-$HOME/.tart}/vms/$vm_name" && ! -L "${TART_HOME:-$HOME/.tart}/vms/$vm_name" ]] || exit 1
clone_created=1 # Own the unique destination even if cloning fails partway.
bounded_tart 120 clone "$base_name" "$vm_name"
vm_dir="${TART_HOME:-$HOME/.tart}/vms/$vm_name"
if [[ -d "$vm_dir" && ! -L "$vm_dir" ]]; then
  /usr/bin/xattr -w dev.kiln.clone-source "$(stat -f %i "$vm_dir"):$base_name" "$vm_dir"
fi
printf 'Clone of %s · APFS copy-on-write · automatic cleanup\n' "$base_name"
if ((auto)); then
  runtime=(--no-graphics --no-clipboard --no-audio)
  guest_timeout=1800
  if [[ "$platform" == linux-vm && "${KILN_BUILD_ARCH:-none}" != none ]]; then
    guest_timeout=7200
    resize=()
    if [[ -n "${KILN_BUILD_CPU:-}" ]]; then resize+=(--cpu "$KILN_BUILD_CPU"); fi
    if [[ -n "${KILN_BUILD_MEMORY:-}" ]]; then resize+=(--memory "$KILN_BUILD_MEMORY"); fi
    if [[ -n "${KILN_BUILD_DISK:-}" ]]; then resize+=(--disk-size "$KILN_BUILD_DISK"); fi
    if ((${#resize[@]})); then bounded_tart 60 set "$vm_name" "${resize[@]}"; fi
    if [[ "$KILN_BUILD_ARCH" == amd64 ]]; then runtime+=(--rosetta=rosetta); fi
  fi
  tart run "${runtime[@]}" \
    --dir="source:$project_root:ro" \
    --dir="results:$results_dir" \
    "$vm_name" > "$results_dir/tart-run.log" 2>&1 &
  run_pid=$!
  ready=0
  for ((attempt=1; attempt<=${KILN_READY_ATTEMPTS:-24}; attempt++)); do
    if bounded_tart 5 exec "$vm_name" /usr/bin/true >/dev/null 2>&1; then
      ready=1
      break
    fi
    if ! kill -0 "$run_pid" 2>/dev/null; then
      printf 'Tart exited before the guest agent became ready. See %s.\n' "$results_dir/tart-run.log" >&2
      exit 1
    fi
    sleep 2
  done
  ((ready)) || { printf 'Guest agent did not become ready. See %s.\n' "$results_dir/tart-run.log" >&2; exit 1; }
  if [[ "${KILN_BUILD_SECRETS:-}" == yes && "$platform" == linux-vm && "${KILN_BUILD_ARCH:-none}" != none ]]; then
    "$KILN_BUILD_HELPER" build-secrets "$KILN_BUILD_RUN" "$vm_name" || exit 1
  fi
  guest=(/bin/bash "/Volumes/My Shared Files/source/$guest_script")
  if [[ "$platform" == linux-vm ]]; then
    guest=(/bin/bash -ec 'mountpoint -q /mnt/kiln || sudo -n /usr/bin/mount -t virtiofs com.apple.virtio-fs.automount /mnt/kiln
      exec /bin/bash "/mnt/kiln/source/$1"' kiln "$guest_script")
  fi
  if ! bounded_tart "$guest_timeout" exec "$vm_name" "${guest[@]}" > "$results_dir/guest-console.log" 2>&1; then
    printf 'Guest checks failed; last output follows (full log: %s).\n' "$results_dir/guest-console.log" >&2
    tail -n 60 "$results_dir/guest-console.log" >&2
    exit 1
  fi
else
  printf '\nIn the guest, run:\n  bash "/Volumes/My Shared Files/source/%s"\n\n' "$guest_script"
  printf 'Shut down the guest when finished.\n'
  tart run \
    --dir="source:$project_root:ro" \
    --dir="results:$results_dir" \
    "$vm_name" 2>&1 | tee "$results_dir/tart-run.log"
fi
[[ -f "$results_dir/result.txt" && "$(cat "$results_dir/result.txt")" == PASS ]] || {
  printf 'Guest checks did not complete successfully for test VM %s.\n' "$vm_name" >&2
  exit 1
}
