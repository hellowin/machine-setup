#!/usr/bin/env bash

reset_shell_integration() {
  local rc=$1 temporary
  [ -f "$rc" ] || return 0
  if ! grep -Fxq -e '# machine-setup: mise tools and environment' -e '# machine-setup: Oh My Zsh' "$rc"; then
    return 0
  fi
  temporary=$(mktemp "$rc.clean.XXXXXX")
  if ! awk '
    /^# machine-setup: (mise tools and environment|Oh My Zsh)$/ {
      if (pending && previous != "") print previous
      pending=0
      managed=1
      next
    }
    managed {
      managed=0
      if (/^eval "[^"]*\$\(.*mise.* activate (bash|zsh)\)"$/ ||
          /^source .*\/config\/oh-my-zsh\.zsh$/) next
    }
    { if (pending) print previous; previous=$0; pending=1 }
    END { if (pending) print previous }
  ' "$rc" > "$temporary"; then
    rm -f "$temporary"
    return 1
  fi
  backup_setup_path "$rc"
  mv -- "$temporary" "$rc"
}

reset_setup_config() {
  local config_home=${XDG_CONFIG_HOME:-"$HOME/.config"}
  local path omz_dir=$HOME/.oh-my-zsh
  reset_shell_integration "$HOME/.bashrc"
  reset_shell_integration "${ZDOTDIR:-$HOME}/.zshrc"
  read_oh_my_zsh_config
  if [ "$omz_mode" != existing ]; then
    if [ -e "$omz_dir" ] || [ -L "$omz_dir" ]; then backup_setup_path "$omz_dir"; fi
  fi

  path=$config_home/mise/conf.d/machine-setup.toml
  if [ -e "$path" ] || [ -L "$path" ]; then
    if [ ! -L "$path" ] || [ "$(readlink "$path")" != "$setup_dir/config/tools.toml" ]; then
      backup_setup_path "$path"
    fi
  fi
  path=$config_home/machine-setup/git
  if [ -e "$path" ] || [ -L "$path" ]; then backup_setup_path "$path"; fi
}
