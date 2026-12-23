# Sourced by the scripts in the main directory: reads settings.env, exported variables take precedence
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
settings=${SETTINGS:-$root/settings.env}
if [ -f "$settings" ]; then
  exported=$(export -p | grep -v '^declare -[a-z]*r')      # read-only variables cannot be set again
  . "$settings"
  eval "$exported"
fi
require() { # NAME...
  local n missing=()
  for n in "$@"; do [ -n "${!n:-}" ] || missing+=("$n"); done
  [ ${#missing[@]} -eq 0 ] || { echo "Missing settings: ${missing[*]}. Copy settings.env.example to settings.env and enter your values." >&2; exit 1; }
}
tags() { # NAME TYPE..., prints the tag specifications as JSON
  local name=$1; shift
  jq -nc --arg n "$name" --arg c "$CREATED_BY" --arg p "$PURPOSE" --arg o "$OWNER" --arg x "${EXTRA_TAG:-}" '
    [{Key:"Name",Value:$n},{Key:"CREATED_BY",Value:$c},{Key:"PURPOSE",Value:$p},{Key:"OWNER",Value:$o}]
    + (if $x == "" then [] else [{Key:($x|split("=")[0]),Value:($x|split("=")[1:]|join("="))}] end)
    | . as $t | [$ARGS.positional[] | {ResourceType:.,Tags:$t}]' --args "$@"
}
