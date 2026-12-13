# PSReadLine-style ListView: history suggestions listed below the prompt while typing.
#
#   up / down   move through the list; past either end returns to the typed text
#   enter       run the selected command (or the typed text if nothing is selected)
#   F2          switch between the list and zsh-autosuggestions' inline ghost text
#
# Matches come from histdb: prefix matches first, then matches anywhere in the
# command; within each, commands run in this directory and successful ones lead.
#
# Source after zsh-autosuggestions, zsh-histdb and common_functions.sh.
# Settings: SUGGESTION_VIEW=list|inline, SUGGESTION_LIST_MAX (rows).

(( $+functions[_zsh_autosuggest_start] && $+commands[sqlite3] )) || return 0

typeset -g  SUGGESTION_VIEW=${SUGGESTION_VIEW:-list}
typeset -gi SUGGESTION_LIST_MAX=${SUGGESTION_LIST_MAX:-10}

typeset -ga _suggest_items _suggest_highlights
typeset -gi _suggest_index=0      # 0 = the typed text, 1.. = list entry
typeset -g  _suggest_query=       # typed text the list belongs to
typeset -g  _suggest_buffer=      # buffer as of the last redraw
typeset -g  _suggest_fd=

# Autosuggestions wraps every widget and clears and redraws its ghost text each
# time. Skip that in list mode; it would flicker the list or accept it as text.
() {
  local action
  for action in clear modify accept partial_accept execute; do
    functions -c _zsh_autosuggest_widget_$action _suggest_inline_$action
    eval "_zsh_autosuggest_widget_$action() {
      if [[ \$SUGGESTION_VIEW == list ]]; then
        _zsh_autosuggest_invoke_original_widget \"\$@\"
      else
        _suggest_inline_$action \"\$@\"
      fi
    }"
  done
  functions -c _zsh_autosuggest_widget_suggest _suggest_inline_suggest
  _zsh_autosuggest_widget_suggest() {
    [[ $SUGGESTION_VIEW == list ]] || _suggest_inline_suggest "$@"
  }
}

_suggest_cancel() {
  [[ -n $_suggest_fd ]] || return 0
  zle -F $_suggest_fd
  exec {_suggest_fd}<&-
  _suggest_fd=
}

_suggest_reset() {
  _suggest_cancel
  _suggest_items=()
  _suggest_index=0
  _suggest_query=
}

# Start an async lookup for the text $1
_suggest_request() {
  emulate -L zsh
  _suggest_cancel
  _suggest_query=$1

  # escape LIKE wildcards, then quotes
  local like=${1//\\/\\\\}
  like=${like//\%/\\%}
  like=${like//_/\\_}
  like=${like//\'/\'\'}
  local dir=${PWD//\'/\'\'} self=${1//\'/\'\'}

  # one command per line: backslashes and newlines are encoded, undone with (g::)
  local sql="SELECT replace(replace(commands.argv, '\\', '\\\\'), char(10), '\\n')
    FROM history
    JOIN commands ON history.command_id = commands.id
    LEFT JOIN places ON history.place_id = places.id
    WHERE commands.argv LIKE '%$like%' ESCAPE '\\' AND commands.argv <> '$self'
    GROUP BY commands.argv
    ORDER BY commands.argv NOT LIKE '$like%' ESCAPE '\\',
      MIN($(_histdb_here_sortkey "$dir"))
    LIMIT $SUGGESTION_LIST_MAX"

  exec {_suggest_fd}< <(exec sqlite3 -batch -noheader -cmd '.timeout 1000' \
    "${HISTDB_FILE:-$HOME/.histdb/zsh-history.db}" "$sql" 2>/dev/null)
  zle -F -w $_suggest_fd _suggest_response
}

_suggest_response() {
  emulate -L zsh
  local fd=$1 data
  IFS= read -rd '' -u $fd data
  _suggest_cancel
  [[ $SUGGESTION_VIEW == list ]] || return 0

  _suggest_items=()
  _suggest_index=0
  local line
  for line in ${(f)data}; do
    _suggest_items+=("${(g::)line}")
  done
  _suggest_render
  zle -R
}
zle -N _suggest_response

_suggest_unhighlight() {
  (( $#_suggest_highlights )) || return 0
  region_highlight=(${region_highlight:|_suggest_highlights})
  _suggest_highlights=()
}

_suggest_render() {
  emulate -L zsh -o extended_glob
  _suggest_unhighlight

  # keep most of a short terminal for the prompt and earlier output
  local -i rows=$(( LINES / 2 )) width=$(( COLUMNS - 1 )) i
  (( rows > $#_suggest_items )) && rows=$#_suggest_items
  (( width > 100 )) && width=100
  if (( rows < 1 || width < 30 )); then
    POSTDISPLAY=
    return 0
  fi

  local tag=' [History]' out= text shown before bg
  local -i textwidth=$(( width - 2 - $#tag )) base=$#BUFFER start at
  for (( i = 1; i <= rows; i++ )); do
    # flatten whitespace and control characters to keep each entry on one row
    text=${_suggest_items[i]//[[:cntrl:]]/ }
    if (( ${(m)#text} > textwidth )); then
      shown=${(mr:textwidth - 1:)text}…
    else
      shown=${(mr:textwidth:)text}
    fi

    out+=$'\n'
    start=$(( base + $#out ))
    out+="> $shown$tag"

    bg=
    (( i == _suggest_index )) && bg=,bg=238
    [[ -n $bg ]] && _suggest_highlights+=("$start $(( base + $#out )) bg=238")
    _suggest_highlights+=(
      "$start $(( start + 1 )) fg=yellow$bg"
      "$(( base + $#out - $#tag )) $(( base + $#out )) fg=yellow$bg"
    )
    before=${(L)shown}
    before=${before%%"${(L)_suggest_query}"*}
    at=$(( start + 2 + $#before ))
    (( $#before < $#shown )) &&
      _suggest_highlights+=("$at $(( at + $#_suggest_query )) fg=cyan,bold$bg")
  done

  POSTDISPLAY=$out
  region_highlight+=($_suggest_highlights)
}

# Runs before every redraw: look up new text, keep the list on screen
_suggest_pre_redraw() {
  [[ $SUGGESTION_VIEW == list && $CONTEXT == start ]] || return 0
  # more input is already waiting (paste, key repeat)
  (( PENDING || KEYS_QUEUED_COUNT )) && return 0

  if [[ $BUFFER != "$_suggest_buffer" ]]; then
    _suggest_buffer=$BUFFER
    if [[ $BUFFER == *[^[:space:]]* && $BUFFER != *$'\n'* ]]; then
      _suggest_index=0
      _suggest_request "$BUFFER"
    else
      _suggest_reset
    fi
  fi
  _suggest_render
}

_suggest_line_finish() {
  [[ $SUGGESTION_VIEW == list ]] || return 0
  _suggest_reset
  _suggest_buffer=
  _suggest_unhighlight
  POSTDISPLAY=
}
zle -N _suggest_line_finish

autoload -Uz add-zle-hook-widget
add-zle-hook-widget line-pre-redraw _suggest_pre_redraw
add-zle-hook-widget line-finish _suggest_line_finish

# ^C skips line-finish and would leave the list in the scrollback
TRAPINT() {
  zle && { zle _suggest_line_finish; zle -R }
  return $(( 128 + $1 ))
}

# $1 = 1 for down, -1 for up
_suggest_move() {
  local -i rows=$(( LINES / 2 ))
  (( rows > $#_suggest_items )) && rows=$#_suggest_items
  _suggest_cancel
  _suggest_index=$(( (_suggest_index + $1 + rows + 1) % (rows + 1) ))
  if (( _suggest_index )); then
    BUFFER=$_suggest_items[_suggest_index]
  else
    BUFFER=$_suggest_query
  fi
  CURSOR=$#BUFFER
  _suggest_buffer=$BUFFER   # not an edit: keep the list
}

# These keep the stock widget names because history-search-end derives its
# behaviour from $WIDGET and $LASTWIDGET.
_suggest_history_search() {
  local -i step=1 ret
  [[ $WIDGET == *backward* ]] && step=-1
  if [[ $SUGGESTION_VIEW == list && -n $POSTDISPLAY ]] && (( $#_suggest_items )); then
    _suggest_move $step
    return 0
  fi
  history-search-end "$@"
  ret=$?
  # a recalled line is not typed text: no list until it is edited
  _suggest_reset
  _suggest_buffer=$BUFFER
  return ret
}
autoload -Uz history-search-end
zle -N history-beginning-search-backward-end _suggest_history_search
zle -N history-beginning-search-forward-end  _suggest_history_search

_suggest_toggle_view() {
  if [[ $SUGGESTION_VIEW == list ]]; then
    _suggest_line_finish
    SUGGESTION_VIEW=inline
    (( $#BUFFER )) && zle autosuggest-fetch
  else
    zle autosuggest-clear
    SUGGESTION_VIEW=list
    _suggest_buffer=
  fi
  return 0
}
zle -N toggle-suggestion-view _suggest_toggle_view
bindkey '\eOQ' toggle-suggestion-view
bindkey '\e[12~' toggle-suggestion-view
