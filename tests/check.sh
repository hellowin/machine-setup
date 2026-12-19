#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
for file in bootstrap.sh scripts/*.sh tests/*.sh; do
  bash -n "$file"
done
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
# CLI previews must not prompt or write anything, even without a host YAML file.
mkdir -p "$scratch/home"
HOME="$scratch/home" bash bootstrap.sh --dry-run > "$scratch/local-plan"
grep -q 'Would install mise' "$scratch/local-plan"
[ -z "$(ls -A "$scratch/home")" ]
for option in --sudo --no-sudo --unknown; do
  if HOME="$scratch/home" bash bootstrap.sh "$option" > /dev/null 2>&1; then
    echo "CLI argument unexpectedly accepted: $option" >&2; exit 1
  fi
  if HOME="$scratch/home" bash scripts/setup.sh ubuntu "$option" > /dev/null 2>&1; then
    echo "Setup argument unexpectedly accepted: $option" >&2; exit 1
  fi
done
HOME="$scratch/home" bash bootstrap.sh --help > "$scratch/help"
grep -q -- '--ref' "$scratch/help"
HOME="$scratch/home" MACHINE_SETUP_DIR="$scratch/checkout" bash bootstrap.sh --dry-run \
  --repo https://github.com/example/machine-setup.git --ref release > "$scratch/remote-plan"
grep -q "at release into $scratch/checkout" "$scratch/remote-plan"
[ ! -e "$scratch/checkout" ]
# The exact download-and-run form defaults to the public repository.
HOME="$scratch/home" bash -c "$(cat bootstrap.sh)" -- --dry-run > "$scratch/default-plan"
grep -q 'https://github.com/hellowin/machine-setup.git' "$scratch/default-plan"
HOME="$scratch/home" MACHINE_SETUP_DIR="$scratch/checkout" bash -c "$(cat bootstrap.sh)" -- \
  --clean --dry-run > "$scratch/clean-plan"
grep -q 'reset setup configuration with .bak backups' "$scratch/clean-plan"
[ ! -e "$scratch/checkout" ]
[ -z "$(ls -A "$scratch/home")" ]
run_setup() {
  bash scripts/setup.sh "$@"
}
for platform in ubuntu macos; do
  HOME="$scratch/home" run_setup "$platform" --dry-run > "$scratch/$platform-plan"
  grep -q 'git' "$scratch/$platform-plan"
  grep -q 'Would install or fast-forward update Oh My Zsh' "$scratch/$platform-plan"
  grep -q 'Would install or fast-forward update zsh-autosuggestions' "$scratch/$platform-plan"
  grep -q 'Would set Zsh as the account login shell' "$scratch/$platform-plan"
done
# Exercise actual setup control flow using isolated homes and fake installers.
mkdir -p "$scratch/bin"
cat > "$scratch/bin/sudo" <<'MOCK'
#!/usr/bin/env bash
[ "${MOCK_PLATFORM:-}" = ubuntu ] || { echo "Unexpected sudo on macOS." >&2; exit 1; }
[ "${1:-}" = apt-get ] || exit 1
MOCK
cat > "$scratch/bin/brew" <<'MOCK'
#!/usr/bin/env bash
case "${1:-}" in
  info) printf '{"formulae":[{"installed":[],"versions":{"stable":"1.0"}}]}\n' ;;
  update|install|upgrade) exit 0 ;;
  *) exit 1 ;;
esac
MOCK
cat > "$scratch/bin/ruby" <<'MOCK'
#!/usr/bin/env bash
cat >/dev/null
printf 'install\n'
MOCK
cat > "$scratch/bin/apt-mark" <<'MOCK'
#!/usr/bin/env bash
exit 0
MOCK
cat > "$scratch/bin/apt-cache" <<'MOCK'
#!/usr/bin/env bash
printf 'Installed: (none)\nCandidate: 1.0\n'
MOCK
cat > "$scratch/bin/xcode-select" <<'MOCK'
#!/usr/bin/env bash
[ "${1:-}" = -p ] || { echo "Unexpected CLT installer invocation." >&2; exit 1; }
MOCK
cat > "$scratch/bin/curl" <<'MOCK'
#!/usr/bin/env bash
echo 'Unexpected installer download in isolated check.' >&2
exit 1
MOCK
cat > "$scratch/bin/git" <<'MOCK'
#!/usr/bin/env bash
case "${1:-}" in
  clone)
    for arg in "$@"; do destination=$arg; done
    if [ -n "${CLEAN_CHECKOUT:-}" ] && [[ $destination == "$CLEAN_CHECKOUT".clean.*/checkout ]]; then
      "$REAL_GIT" clone --branch "$3" --single-branch "$CLEAN_SOURCE" "$destination" &&
        "$REAL_GIT" -C "$destination" remote set-url origin "$CLEAN_REPO"
      exit
    fi
    mkdir -p "$destination/.git"
    touch "$destination/oh-my-zsh.sh" "$destination/zsh-autosuggestions.zsh"
    ;;
  config)
    case "${3:-}" in --get-all) exit 1 ;; --add) exit 0 ;; *) exit 1 ;; esac
    ;;
  -C)
    if [ "$2" = "${CLEAN_CHECKOUT:-}" ]; then exec "$REAL_GIT" "$@"; fi
    case "${3:-}" in
      remote)
        case "$2" in
          */zsh-autosuggestions) echo 'https://github.com/zsh-users/zsh-autosuggestions.git' ;;
          *) echo 'https://github.com/ohmyzsh/ohmyzsh.git' ;;
        esac ;;
      symbolic-ref) echo master ;;
      status|fetch|merge-base|merge) exit 0 ;;
      *) exit 1 ;;
    esac ;;
  *) exit 1 ;;
esac
MOCK
cat > "$scratch/bin/zsh" <<'MOCK'
#!/usr/bin/env bash
exit 0
MOCK
cat > "$scratch/bin/vim" <<'MOCK'
#!/usr/bin/env bash
exit 0
MOCK
cat > "$scratch/bin/getent" <<'MOCK'
#!/usr/bin/env bash
printf '%s:x:1000:1000::/home/test:/bin/zsh\n' "$2"
MOCK
cat > "$scratch/bin/dscl" <<'MOCK'
#!/usr/bin/env bash
printf 'UserShell: /bin/zsh\n'
MOCK
cat > "$scratch/bin/chsh" <<'MOCK'
#!/usr/bin/env bash
echo 'Unexpected host shell change.' >&2
exit 1
MOCK
chmod +x "$scratch/bin/"*
for platform in ubuntu macos; do
  test_home=$scratch/home-$platform
  mkdir -p "$test_home/.local/bin"
  cat > "$test_home/.local/bin/mise" <<'MOCK'
#!/usr/bin/env bash
case "${1:-}" in trust|install|upgrade|self-update|exec|--version|ls) exit 0 ;; *) exit 1 ;; esac
MOCK
  chmod +x "$test_home/.local/bin/mise"
  printf '# Existing shell configuration\n' > "$test_home/.bashrc"
  sudo_choice=false
  if [ "$platform" = ubuntu ]; then sudo_choice=true; fi
  printf 'sudoEnabled: %s\n' "$sudo_choice" > "$test_home/.machine-setup.yml"
  for iteration in 1 2; do
    MOCK_PLATFORM="$platform" HOME="$test_home" XDG_CONFIG_HOME="$test_home/.config" PATH="$scratch/bin:$PATH" \
      run_setup "$platform" > "$scratch/$platform-apply"
  done
  [ "$(grep -c 'activate bash' "$test_home/.bashrc")" -eq 1 ]
  [ "$(grep -c 'activate zsh' "$test_home/.zshrc")" -eq 1 ]
  [ "$(grep -c 'machine-setup: Oh My Zsh' "$test_home/.zshrc")" -eq 1 ]
  [ -f "$test_home/.oh-my-zsh/oh-my-zsh.sh" ]
  [ -f "$test_home/.oh-my-zsh/custom/plugins/zsh-autosuggestions/zsh-autosuggestions.zsh" ]
  grep -q '# Existing shell configuration' "$test_home/.bashrc"
  [ -L "$test_home/.config/mise/conf.d/machine-setup.toml" ]
  rm "$test_home/.config/mise/conf.d/machine-setup.toml"
  printf 'existing config\n' > "$test_home/.config/mise/conf.d/machine-setup.toml"
  if MOCK_PLATFORM="$platform" HOME="$test_home" XDG_CONFIG_HOME="$test_home/.config" PATH="$scratch/bin:$PATH" \
    run_setup "$platform" > /dev/null 2>&1; then
    echo 'Conflicting config unexpectedly overwritten.' >&2; exit 1
  fi
  grep -qx 'existing config' "$test_home/.config/mise/conf.d/machine-setup.toml"
done
REAL_GIT=$(command -v git)
CLEAN_SOURCE=$scratch/clean-source
CLEAN_CHECKOUT=$scratch/managed
CLEAN_REPO=https://example.invalid/machine-setup.git
export REAL_GIT CLEAN_SOURCE CLEAN_CHECKOUT CLEAN_REPO
mkdir "$CLEAN_SOURCE"
cp -R bootstrap.sh config mise.toml scripts .machine-setup.yml "$CLEAN_SOURCE/"
"$REAL_GIT" init -q "$CLEAN_SOURCE"
"$REAL_GIT" -C "$CLEAN_SOURCE" checkout -qb release
"$REAL_GIT" -C "$CLEAN_SOURCE" add .
"$REAL_GIT" -C "$CLEAN_SOURCE" -c user.name=Test -c user.email=test@example.invalid \
  -c commit.gpgSign=false commit -qm pristine
"$REAL_GIT" clone -q "$CLEAN_SOURCE" "$CLEAN_CHECKOUT"
"$REAL_GIT" -C "$CLEAN_CHECKOUT" remote set-url origin "$CLEAN_REPO"
printf '# local changes\n' >> "$CLEAN_CHECKOUT/config/tools.toml"
mkdir "$CLEAN_CHECKOUT.bak"
printf 'existing backup\n' > "$CLEAN_CHECKOUT.bak/keep"
printf 'untracked\n' > "$CLEAN_CHECKOUT/untracked"

clean_home=$scratch/clean-home
mkdir -p "$clean_home/.local/bin" "$clean_home/zsh" "$clean_home/xdg/mise/conf.d" \
  "$clean_home/xdg/machine-setup/git" "$clean_home/.oh-my-zsh"
cp "$scratch/home-ubuntu/.local/bin/mise" "$clean_home/.local/bin/mise"
printf 'sudoEnabled: false\n# personalized\n' > "$clean_home/.machine-setup.yml"
printf '%s\n' '# keep my shell preferences' 'plugins=(git z gcloud)' \
  '# machine-setup: Oh My Zsh' "source $CLEAN_CHECKOUT/config/oh-my-zsh.zsh" \
  '# machine-setup: mise tools and environment' 'eval "$(old-mise activate zsh)"' > "$clean_home/zsh/.zshrc"
printf 'old mise config\n' > "$clean_home/xdg/mise/conf.d/machine-setup.toml"
printf 'old workspace state\n' > "$clean_home/xdg/machine-setup/git/state.json"
printf 'custom Zsh theme\n' > "$clean_home/.oh-my-zsh/custom-theme"

clean_setup() {
  HOME="$clean_home" ZDOTDIR="$clean_home/zsh" XDG_CONFIG_HOME="$clean_home/xdg" \
    MACHINE_SETUP_DIR="$CLEAN_CHECKOUT" PATH="$scratch/bin:$PATH" \
    bash -c "$(cat bootstrap.sh)" -- --clean --repo "$CLEAN_REPO" --ref release
}

# A failed clone leaves the old checkout and config in place.
mv "$CLEAN_SOURCE" "$CLEAN_SOURCE.hidden"
if clean_setup > "$scratch/clean-failure" 2>&1; then
  echo 'Clean setup unexpectedly succeeded without its source.' >&2; exit 1
fi
mv "$CLEAN_SOURCE.hidden" "$CLEAN_SOURCE"
[ -f "$CLEAN_CHECKOUT/untracked" ]
[ ! -e "$CLEAN_CHECKOUT.1.bak" ]
[ ! -e "$clean_home/.machine-setup.yml.bak" ]

clean_setup > "$scratch/clean-apply"
grep -q 'Setup complete' "$scratch/clean-apply"
grep -qx 'existing backup' "$CLEAN_CHECKOUT.bak/keep"
grep -qx '# local changes' "$CLEAN_CHECKOUT.1.bak/config/tools.toml"
grep -qx 'untracked' "$CLEAN_CHECKOUT.1.bak/untracked"
[ -z "$("$REAL_GIT" -C "$CLEAN_CHECKOUT" status --porcelain)" ]
grep -qx 'sudoEnabled: false' "$clean_home/.machine-setup.yml"
grep -qx '# personalized' "$clean_home/.machine-setup.yml.bak"
grep -qx 'old mise config' "$clean_home/xdg/mise/conf.d/machine-setup.toml.bak"
[ "$(readlink "$clean_home/xdg/mise/conf.d/machine-setup.toml")" = "$CLEAN_CHECKOUT/config/tools.toml" ]
grep -qx 'old workspace state' "$clean_home/xdg/machine-setup/git.bak/state.json"
grep -qx 'custom Zsh theme' "$clean_home/.oh-my-zsh.bak/custom-theme"
[ -f "$clean_home/.oh-my-zsh/oh-my-zsh.sh" ]
grep -qx 'plugins=(git z gcloud)' "$clean_home/zsh/.zshrc"
grep -q 'old-mise' "$clean_home/zsh/.zshrc.bak"
[ "$(grep -c 'activate zsh' "$clean_home/zsh/.zshrc")" -eq 1 ]
[ "$(grep -c 'machine-setup: Oh My Zsh' "$clean_home/zsh/.zshrc")" -eq 1 ]

cp "$clean_home/zsh/.zshrc" "$scratch/clean-zshrc"
clean_setup > "$scratch/clean-repeat"
cmp "$scratch/clean-zshrc" "$clean_home/zsh/.zshrc"
[ ! -e "$clean_home/.machine-setup.yml.1.bak" ]
[ ! -e "$clean_home/xdg/mise/conf.d/machine-setup.toml.1.bak" ]

# An independently configured Oh My Zsh remains active.
printf '%s\n' 'source "$HOME/.oh-my-zsh/oh-my-zsh.sh"' > "$clean_home/zsh/.zshrc"
printf 'independent config\n' > "$clean_home/.oh-my-zsh/custom-theme"
clean_setup > "$scratch/clean-independent"
grep -qx 'independent config' "$clean_home/.oh-my-zsh/custom-theme"
grep -qxF 'source "$HOME/.oh-my-zsh/oh-my-zsh.sh"' "$clean_home/zsh/.zshrc"
if grep -q 'machine-setup: Oh My Zsh' "$clean_home/zsh/.zshrc"; then
  echo 'Clean setup replaced independent Oh My Zsh configuration.' >&2; exit 1
fi

printf 'Syntax, previews, repeated setup, and configuration preservation checks passed.\n'

python3 tests/test_updates.py
python3 -B tests/test_oh_my_zsh.py
python3 -B tests/test_default_shell.py
python3 -B tests/test_workspaces.py
python3 -B tests/test_git_preferences.py
