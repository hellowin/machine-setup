#!/usr/bin/env bash
set -euo pipefail

# Kept in the downloaded entrypoint so privilege selection needs no dependencies.
# bootstrap_main loads setup.sh after reading YAML and selecting privileges.
read_setup_config() {
  setup_config=$HOME/.machine-setup.yml
  saved_sudo=''
  if [ -L "$setup_config" ] || { [ -e "$setup_config" ] && [ ! -f "$setup_config" ]; }; then
    printf 'Expected a regular file at %s.\n' "$setup_config" >&2
    return 1
  fi
  if [ -f "$setup_config" ]; then
    saved_sudo=$(awk '
      /^[[:space:]]*(#.*)?$/ { next }
      /^sudoEnabled:/ {
        count++; value=$0
        sub(/^sudoEnabled:[[:space:]]*/, "", value)
        sub(/[[:space:]]+#.*$/, "", value)
        sub(/[[:space:]]*$/, "", value)
        if (value != "true" && value != "false" && value != "null") bad=1
      }
      END {
        if (count > 1 || bad) exit 1
        if (count == 1 && value != "null") print value
      }
    ' "$setup_config") || {
      printf 'Invalid sudo configuration in %s; use sudoEnabled: true or false.\n' "$setup_config" >&2
      return 1
    }
  fi
}

choose_setup_sudo() {
  local answer
  read_setup_config
  sudo_enabled=$saved_sudo
  if [ -f "$setup_config" ]; then
    case "$sudo_enabled" in true|false) ;; *)
      printf 'Set sudoEnabled to true or false in %s before running setup.\n' "$setup_config" >&2
      return 1 ;;
    esac
  else
    while :; do
      printf 'Do you have access to sudo? [y/n]: ' >&2
      if ! IFS= read -r answer; then
        echo 'No answer received. Rerun interactively or create ~/.machine-setup.yml with sudoEnabled: true or false.' >&2
        return 1
      fi
      case "$answer" in
        y|Y|yes|YES) sudo_enabled=true; break ;;
        n|N|no|NO) sudo_enabled=false; break ;;
        *) echo 'Please answer yes or no.' >&2 ;;
      esac
    done
  fi
  case "$sudo_enabled" in true|false) ;; *) echo 'Invalid sudo choice.' >&2; return 1 ;; esac
  printf 'Sudo enabled: %s\n' "$sudo_enabled"
}

save_setup_config() {
  local source_config temporary
  if [ -f "$setup_config" ] && ! "${clean_setup:-false}"; then return 0; fi
  source_config=$setup_dir/.machine-setup.yml
  temporary=$(mktemp "$HOME/.machine-setup.yml.XXXXXX")
  if ! awk -v enabled="$sudo_enabled" '
    /^sudoEnabled:/ {
      found=1
      sub(/sudoEnabled:[[:space:]]*[^[:space:]#]+/, "sudoEnabled: " enabled); print; next
    }
    { print }
    END { if (!found) print "\nsudoEnabled: " enabled }
  ' "$source_config" > "$temporary"; then
    rm -f "$temporary"
    return 1
  fi
  if [ -f "$setup_config" ]; then
    if cmp -s "$temporary" "$setup_config"; then
      rm -f "$temporary"
      return
    fi
    backup_setup_path "$setup_config"
  fi
  mv "$temporary" "$setup_config"
}

usage() {
  cat <<'HELP'
Usage: bash bootstrap.sh [--clean] [--dry-run] [--repo HTTPS_URL] [--ref REF]
Local:  bash bootstrap.sh --dry-run
Remote: bash -c "$(curl -fsSL https://raw.githubusercontent.com/hellowin/machine-setup/main/bootstrap.sh)"
--clean replaces the managed checkout and resets setup configuration with .bak backups.
Environment: MACHINE_SETUP_DIR overrides the remote checkout destination.
HELP
}

backup_setup_path() {
  local path=$1 backup=$1.bak number=1
  while [ -e "$backup" ] || [ -L "$backup" ]; do
    backup=$path.$number.bak
    number=$((number + 1))
  done
  mv -- "$path" "$backup"
  backup_destination=$backup
  printf 'Backed up %s to %s\n' "$path" "$backup"
}

clone_clean_checkout() (
  stage=$(mktemp -d "$setup_dir.clean.XXXXXX")
  trap 'rm -rf -- "$stage"' EXIT
  git clone --branch "$ref" --single-branch "$repo" "$stage/checkout"
  [ -f "$stage/checkout/scripts/setup.sh" ] || {
    echo 'Missing scripts/setup.sh in replacement checkout.' >&2
    exit 1
  }
  backup_destination=''
  if [ -d "$setup_dir" ]; then backup_setup_path "$setup_dir"; fi
  if [ ! -e "$setup_dir" ] && [ ! -L "$setup_dir" ] && mv -- "$stage/checkout" "$setup_dir"; then
    exit 0
  fi
  if [ -n "$backup_destination" ] && [ ! -e "$setup_dir" ] && [ ! -L "$setup_dir" ]; then
    mv -- "$backup_destination" "$setup_dir"
  fi
  printf 'Could not install replacement checkout at %s\n' "$setup_dir" >&2
  exit 1
)

# Compare stored repository identities, without applying Git insteadOf rewrites.
repository_identity() {
  local identity=$1
  case "$identity" in
    https://github.com/*) identity=${identity#https://github.com/} ;;
    git@github.com:*) identity=${identity#git@github.com:} ;;
    ssh://git@github.com/*) identity=${identity#ssh://git@github.com/} ;;
    *) printf '%s\n' "$identity"; return ;;
  esac
  identity=${identity%/}
  identity=${identity%.git}
  printf 'github.com/%s\n' "$identity"
}

bootstrap_main() {
  repo=''
  ref=main
  dry_run=false
  clean_setup=false
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --dry-run) dry_run=true; shift ;;
      --clean) clean_setup=true; shift ;;
      --repo|--ref)
        [ "$#" -ge 2 ] || { usage >&2; exit 2; }
        if [ "$1" = --repo ]; then repo=$2; else ref=$2; fi
        shift 2 ;;
      -h|--help) usage; exit 0 ;;
      *) printf 'Unknown argument: %s\n' "$1" >&2; usage >&2; exit 2 ;;
    esac
  done

  # Clean setup always starts from a remote ref. A regular local run applies
  # the checkout's current files.
  source_file=${BASH_SOURCE[0]:-}
  local_dir=''
  if [ -z "$repo" ]; then
    if ! "$clean_setup" && [ -n "$source_file" ] && [ -f "$source_file" ]; then
      candidate_dir=$(cd "$(dirname "$source_file")" && pwd)
      if [ -f "$candidate_dir/scripts/setup.sh" ]; then
        local_dir=$candidate_dir
      fi
    fi
    if [ -z "$local_dir" ]; then
      repo=https://github.com/hellowin/machine-setup.git
    fi
  fi

  case "$(uname -s)" in
    Linux)
      [ -f /etc/os-release ] || { echo 'Cannot identify Linux distribution.' >&2; exit 1; }
      . /etc/os-release
      [ "$ID" = ubuntu ] || { echo 'This starter supports Ubuntu and macOS.' >&2; exit 1; }
      platform=ubuntu ;;
    Darwin) platform=macos ;;
    *) echo 'This starter supports Ubuntu and macOS.' >&2; exit 1 ;;
  esac

  if ! "$dry_run"; then choose_setup_sudo; fi

  if [ -n "$repo" ]; then
    case "$repo" in https://*) ;; *) echo '--repo must be an HTTPS Git URL.' >&2; exit 2 ;; esac
    setup_dir=${MACHINE_SETUP_DIR:-"$HOME/.local/share/machine-setup"}
    if "$dry_run"; then
      if "$clean_setup"; then
        printf 'Would clone %s at %s into %s and back up any previous managed checkout.\n' "$repo" "$ref" "$setup_dir"
        printf 'Would check %s prerequisites, reset setup configuration with .bak backups, and apply setup.\n' "$platform"
      else
        printf 'Would check %s prerequisites, clone/update %s at %s into %s, then apply setup.\n' "$platform" "$repo" "$ref" "$setup_dir"
      fi
      exit 0
    fi
    # The remote entrypoint has no other repository files available yet.
    if [ "$platform" = ubuntu ]; then
      # Only acquire Git if missing; package upgrades happen after fetching setup.
      # Do not reinstall or downgrade an existing prerequisite to obtain the repo.
      if ! command -v git >/dev/null 2>&1; then
        if [ "$sudo_enabled" = false ]; then
          echo 'Git is required to fetch setup. Install it yourself or ask an administrator: sudo apt-get update && sudo apt-get install -y --no-remove git' >&2
          exit 1
        fi
        sudo apt-get update
        sudo apt-get install -y --no-remove git
      fi
    else
      if ! xcode-select -p >/dev/null 2>&1; then
        echo 'macOS requires existing Command Line Tools. Install them manually (xcode-select --install) or ask IT to provision them, then rerun.' >&2
        exit 1
      fi
    fi
    if "$clean_setup"; then
      while [ "$setup_dir" != / ] && [ "${setup_dir%/}" != "$setup_dir" ]; do
        setup_dir=${setup_dir%/}
      done
      case "$setup_dir" in /*) ;; *) setup_dir=$PWD/$setup_dir ;; esac
      case "$setup_dir" in
        /|*/.|*/..) printf 'Expected a named checkout directory: %s\n' "$setup_dir" >&2; exit 1 ;;
      esac
      if [ -L "$setup_dir" ]; then
        printf 'Clean setup requires a non-symlink checkout destination: %s\n' "$setup_dir" >&2
        exit 1
      fi
      mkdir -p "$(dirname "$setup_dir")"
      clean_lock=$setup_dir.clean.lock
      if ! mkdir "$clean_lock"; then
        printf 'Could not acquire clean setup lock at %s\n' "$clean_lock" >&2
        exit 1
      fi
      trap 'rmdir "$clean_lock"' EXIT
    fi
    if [ -e "$setup_dir" ]; then
      [ -d "$setup_dir/.git" ] || { echo 'Checkout destination exists and is not a Git repository.' >&2; exit 1; }
      stored_origin=$(git -C "$setup_dir" config --get remote.origin.url) || {
        echo 'Existing checkout has no readable origin URL.' >&2; exit 1;
      }
      [ "$(repository_identity "$stored_origin")" = "$(repository_identity "$repo")" ] || {
        printf 'Existing checkout has a different origin. Inspect: git -C %q config --get remote.origin.url\n' "$setup_dir" >&2
        exit 1
      }
    fi
    if "$clean_setup"; then
      clone_clean_checkout
    elif [ -e "$setup_dir" ]; then
      status=$(git -C "$setup_dir" status --porcelain)
      [ -z "$status" ] || { echo 'Commit or stash checkout changes before updating.' >&2; exit 1; }
      git -C "$setup_dir" fetch origin "$ref"
      # Fast-forward only; never discard local commits or switch branches silently.
      git -C "$setup_dir" merge --ff-only FETCH_HEAD
    else
      mkdir -p "$(dirname "$setup_dir")"
      git clone --branch "$ref" --single-branch "$repo" "$setup_dir"
    fi
  else
    setup_dir=$local_dir
  fi

  [ -f "$setup_dir/scripts/setup.sh" ] || { echo 'Missing scripts/setup.sh in checkout.' >&2; exit 1; }
  . "$setup_dir/scripts/setup.sh"
  setup_main
}

if [ "${BASH_SOURCE[0]:-}" = "$0" ] || [ -z "${BASH_SOURCE[0]:-}" ]; then
  bootstrap_main "$@"
fi
