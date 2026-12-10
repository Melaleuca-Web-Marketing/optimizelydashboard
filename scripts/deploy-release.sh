#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

app=optimizely-dashboard
repo="$HOME/apps/optimizelydashboard"
releases="$HOME/optimizelydashboard-releases"
shared="$HOME/optimizelydashboard-shared"
loopback=http://127.0.0.1:17821/
public=https://usifhqtsagrqt01.melaleuca.net/campaign-monitor/

die() { printf '%s\n' "$*" >&2; exit 1; }
usage() {
  cat <<'EOF'
Usage:
  deploy-release.sh prepare <approved-main-commit>
  deploy-release.sh activate <prepared-release-path> --apply
  deploy-release.sh rollback <previous-path> --apply

Run as brand. This script does not change Nginx or save the shared PM2 list.
EOF
}

check_shared() {
  [[ -d "$shared/data" && -w "$shared/data" && -f "$shared/.env" && -r "$shared/.env" ]] ||
    die "Set up shared .env and writable data/ under $shared first."
  [[ $(stat -Lc '%a' "$shared/.env") == 600 ]] || die "Shared .env must have mode 600."
  env -u OPTIMIZELY_TOKEN node --env-file="$shared/.env" -e \
    'if (!process.env.OPTIMIZELY_TOKEN?.trim() || process.env.OPTIMIZELY_TOKEN.includes("your-token-here")) process.exit(1)' ||
    die "Set OPTIMIZELY_TOKEN privately in the shared .env."
}

prepare() {
  local sha target
  sha=$(git -C "$repo" rev-parse --verify --end-of-options "$1^{commit}") ||
    die "Select a fetched commit."
  git -C "$repo" merge-base --is-ancestor "$sha" refs/remotes/origin/main ||
    die "The approved commit must be in origin/main. Fetch first."
  target=$(mktemp -d "$releases/release.$(git -C "$repo" rev-parse --short=12 "$sha").XXXXXXXX")
  git -C "$repo" worktree add --detach "$target" "$sha"
  printf 'Testing candidate: %s\n' "$target"
  (
    cd "$target"
    npm test
    PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s test -p test_nginx.py
    ln -s -- "$shared/.env" .env
    ln -s -- "$shared/data" data
    printf '%s\n' "$sha" > .deploy-ready
  )
  printf 'Prepared release: %s\nThe running app has not changed.\n' "$target"
}

pm2_record() {
  pm2 jlist 9>&- | node -e '
    let body = "";
    process.stdin.on("data", chunk => body += chunk);
    process.stdin.on("end", () => {
      try {
        const matches = JSON.parse(body).filter(p => p.name === "optimizely-dashboard");
        if (matches.length > 1) throw Error();
        if (matches.length === 1) {
          const p = matches[0];
          const cwd = p.pm2_env?.pm_cwd;
          if (typeof cwd !== "string" || !cwd.startsWith("/") || /[\r\n\t]/.test(cwd)) throw Error();
          console.log([p.pm2_env.status, cwd, p.pid].join("\t"));
        }
      } catch { console.error("Cannot identify a unique dashboard process."); process.exitCode = 1; }
    });'
}

validate_target() {
  local target=$1 mode=$2 sha
  [[ -f "$target/ecosystem.config.cjs" && -f "$target/server.js" ]] || die "Not a dashboard checkout: $target"
  if [[ "$mode" == rollback && "$target" == "$repo" ]]; then
    [[ $(readlink -f -- "$target/.env") == "$(readlink -f -- "$shared/.env")" &&
       $(readlink -f -- "$target/data") == "$(readlink -f -- "$shared/data")" ]] ||
      die "The original checkout must use the shared .env and data/ for rollback."
    return
  fi
  [[ "$(dirname -- "$target")" == "$releases" && "$(basename -- "$target")" == release.* &&
     -f "$target/.deploy-ready" && -f "$target/scripts/check-health.js" ]] ||
    die "Expected a prepared release under $releases."
  sha=$(git -C "$target" rev-parse HEAD)
  [[ $(<"$target/.deploy-ready") == "$sha" &&
     -z $(git -C "$target" status --porcelain --untracked-files=no) ]] ||
    die "The candidate no longer matches its prepared revision."
  [[ $(readlink -f -- "$target/.env") == "$(readlink -f -- "$shared/.env")" &&
     $(readlink -f -- "$target/data") == "$(readlink -f -- "$shared/data")" ]] ||
    die "The release does not use the shared .env and data/."
}

start_target() {
  (cd "$1" && pm2 start ecosystem.config.cjs --only "$app" 9>&-)
}

switch_to() {
  local target=$1 record
  record=$(pm2_record) || return 1
  if [[ -n "$record" ]]; then pm2 delete "$app" 9>&- || return 1; fi
  start_target "$target"
}

wait_loopback() {
  local target=$1 checker=$2 attempt record status cwd pid
  for attempt in {1..20}; do
    if record=$(pm2_record); then
      IFS=$'\t' read -r status cwd pid <<< "$record"
      if [[ "$status" == online && "$cwd" == "$target" && "$pid" =~ ^[1-9][0-9]*$ ]] &&
         node "$checker" http "$loopback"; then return 0; fi
    fi
    sleep 1
  done
  return 1
}

wait_sync() {
  local checker=$1 attempt
  for attempt in {1..36}; do
    if node "$checker" sync "$loopback"; then return 0; fi
    sleep 5
  done
  return 1
}

switch_release() {
  local mode=$1 target record status previous pid checker
  target=$(realpath -e -- "$2") || die "The requested directory does not exist."
  validate_target "$target" "$mode"
  record=$(pm2_record) || die "Cannot determine the current dashboard release."
  IFS=$'\t' read -r status previous pid <<< "$record"
  [[ "$status" == online && "$pid" =~ ^[1-9][0-9]*$ ]] ||
    die "Expected one online dashboard in PM2; inspect it before switching."
  previous=$(realpath -e -- "$previous") || die "Cannot resolve the previous dashboard directory."
  validate_target "$previous" rollback
  [[ "$target" != "$previous" ]] || die "That directory is already active."
  checker="$target/scripts/check-health.js"
  if [[ ! -f "$checker" ]]; then checker="$previous/scripts/check-health.js"; fi
  [[ -f "$checker" ]] || die "No release health checker is available."

  restore_previous() {
    local exit_code=$1
    trap - EXIT
    trap '' INT TERM
    printf 'Switch failed. Restoring %s\n' "$previous" >&2
    if switch_to "$previous" && wait_loopback "$previous" "$checker"; then
      printf 'Previous release restored and verified on loopback. PM2 dump was not changed.\n' >&2
    else
      printf 'Automatic restore could not be verified. Inspect pm2 logs %s and HTTPS now.\n' "$app" >&2
    fi
    exit "$exit_code"
  }

  printf 'Switching %s from %s to %s\n' "$app" "$previous" "$target"
  trap 'restore_previous "$?"' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  switch_to "$target" || exit 1
  wait_loopback "$target" "$checker" || exit 1
  if [[ "$mode" == activate ]]; then
    wait_sync "$checker" || exit 1
    wait_loopback "$target" "$checker" || exit 1
  fi
  trap - EXIT INT TERM
  printf 'Verified dashboard on loopback.\nPrevious release: %s\n' "$previous"
  printf 'Verify %s in your browser and check pm2-brand before saving the PM2 list.\n' "$public"
}

if [[ $# == 1 && "$1" == --help ]]; then usage; exit 0; fi
case "${1:-}" in
  prepare) [[ $# == 2 ]] || { usage >&2; exit 2; } ;;
  activate|rollback) [[ $# == 3 && "$3" == --apply ]] || { usage >&2; exit 2; } ;;
  *) usage >&2; exit 2 ;;
esac
[[ $(id -un) == brand ]] || die "Run as brand, without sudo."
for command in git node flock realpath stat; do command -v "$command" >/dev/null || die "Missing $command."; done
node -e 'const [major,minor] = process.versions.node.split(".").map(Number); if (major < 22 || major === 22 && minor < 19) process.exit(1)' ||
  die "Node 22.19+ is required."
[[ -d "$repo/.git" ]] || die "Dashboard checkout not found at $repo."
check_shared
mkdir -p -- "$releases"
exec 9>"$releases/.deploy.lock"
flock -n 9 || die "Another dashboard deployment is running."

case "$1" in
  prepare)
    command -v npm >/dev/null && command -v python3 >/dev/null || die "Prepare needs npm and python3."
    prepare "$2"
    ;;
  activate|rollback)
    command -v pm2 >/dev/null || die "PM2 is required."
    switch_release "$1" "$2"
    ;;
esac
