export LANG=en_US.UTF-8

# telemetry and auto updates
export NO_ALBUMENTATIONS_UPDATE=1
export DOTNET_CLI_TELEMETRY_OPTOUT=1
export DOTNET_NOLOGO=1

# dotnet
export DOTNET_ROOT="$HOME/.dotnet"

# Gradle can reuse dependency artifacts from the older SSD cache.
GRADLE_SHARED_CACHE="/Volumes/data_ssd_mac/ml-server-caches/gradle-caches"
[[ -d "$GRADLE_SHARED_CACHE/modules-2" ]] && export GRADLE_RO_DEP_CACHE="$GRADLE_SHARED_CACHE"
unset GRADLE_SHARED_CACHE

# go
export GO111MODULE=on
export GOPATH="$HOME/.go"

# python
export PYTHONIOENCODING=UTF-8
export PYTHONUTF8=1

# homebrew
if [[ -d /opt/homebrew ]]; then
  export HOMEBREW_PREFIX=/opt/homebrew
  export HOMEBREW_CELLAR=/opt/homebrew/Cellar
  export HOMEBREW_REPOSITORY=/opt/homebrew
  [[ :$INFOPATH: == *:/opt/homebrew/share/info:* ]] || export INFOPATH="/opt/homebrew/share/info:${INFOPATH:-}"
fi

# path
typeset -U PATH path

PATH_DIRECTORIES=(
  "$HOME/.pyenv/shims"
  "/bin/local"
  "/usr/local/bin"
  "/snap/bin"
  "$HOME/bin"
  "$HOME/.local/bin"
  "$HOME/.cargo/bin"
  "$HOME/.krew/bin"
  "$HOME/.go/bin"
  "$HOME/.dotnet"
  "$HOME/.dotnet/tools"
  "$HOME/.maestro/bin"
  "$HOME/Library/pnpm"
)

path=($PATH_DIRECTORIES $path /opt/homebrew/bin /opt/homebrew/sbin)
export PATH

export ANDROID_HOME=/Volumes/data_ssd_mac/development/android/sdk
export ANDROID_AVD_HOME=/Volumes/data_ssd_mac/development/android/avd

export EKS_HARNESS_DATA_DIR=/Volumes/data_ssd_mac/development/harness/data
export EKS_HARNESS_CACHE_DIR=/Volumes/data_ssd_mac/mac-caches/eks-harness
export EKS_HARNESS_CACHE=/Volumes/data_ssd_mac/mac-caches/eksengold-harness
export PALAVR_HARNESS_CACHE=/Volumes/data_ssd_mac/mac-caches/palavr-harness

# gh: shells outside the GUI session cannot read the login keychain, so take the token from the launchd tmux server
if [[ $OSTYPE == darwin* ]] && (( $+commands[gh] && $+commands[tmux] )) \
  && ! security show-keychain-info "$HOME/Library/Keychains/login.keychain-db" >/dev/null 2>&1; then
  gh() {
    local token
    token=$(tmux run-shell 'gh auth token' 2>/dev/null)
    if [[ -n $token ]]; then
      GH_TOKEN=$token command gh "$@"
    else
      command gh "$@"
    fi
  }
fi
