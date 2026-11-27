if [[ ! -o interactive ]]; then
  path=($PATH_DIRECTORIES /opt/homebrew/bin /opt/homebrew/sbin $path)
  export PATH
fi

[[ -f "$HOME/.zprofile_local" ]] && source "$HOME/.zprofile_local"
