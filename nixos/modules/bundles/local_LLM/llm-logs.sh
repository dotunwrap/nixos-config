#!/usr/bin/env bash
# Review the router's request log: files, per-model numbers, content search.
set -u

dir=$1
shift
cmd=${1:-ls}
shift || true

# Fills the `files` array with one day's log, or all of them; fails when there is none.
day_files() {
  local day=$1
  if [ -n "$day" ]; then
    files=("$dir/requests-$day.jsonl")
  else
    files=("$dir"/requests-*.jsonl)
  fi
  if [ ! -e "${files[0]}" ]; then
    echo "llm-logs: no log files in $dir" >&2
    exit 1
  fi
}

case "$cmd" in
ls)
  for f in "$dir"/requests-*.jsonl; do
    [ -e "$f" ] || continue
    printf '%s  %s records  %s\n' "${f##*/requests-}" "$(wc -l <"$f")" "$(du -h "$f" | cut -f1)"
  done
  ;;

stats)
  day_files "${1:-}"
  jq -sr '
      map(select(.model != null))
      | group_by(.model)[]
      | "\(.[0].model)\t\(length) reqs\tstreamed \(map(select(.stream)) | length)\tavg ttft \(map(.ttft_ms // 0) | add / length | round)ms\tavg total \(map(.ms // 0) | add / length | round)ms\tmax prompt \(map(.prompt.chars // 0) | max)\tcompletion tokens \(map(.reply.usage | (.completion_tokens // .output_tokens // 0)) | add // 0)"
    ' "${files[@]}"
  ;;

find)
  pattern=${1:?usage: llm-logs find PATTERN [DAY]}
  day_files "${2:-}"
  jq -r --arg p "$pattern" '
      select(((.reply.content // "") + " " + (.reply.reasoning // "") + " " + ((.request | tostring) // "")) | test($p; "i"))
      | "\(.ts)  \(.model)  \(.ms)ms  \((.reply.content // .reply.unparsed // "")[0:300])\n---"
    ' "${files[@]}"
  ;;

show)
  day=${1:?usage: llm-logs show DAY [MODEL]}
  model=${2:-}
  day_files "$day"
  jq -r --arg m "$model" 'select($m == "" or .model == $m) | "=== \(.ts)  \(.model)  \(.ms)ms\ntools: \(.prompt.tools)  prompt chars: \(.prompt.chars)\nuser: \((((.request.messages | arrays) // []) | map(select(.role == "user").content) | last) // .request.last_user // "" | tostring | .[0:2000])\nreasoning: \((.reply.reasoning // "")[0:2000])\nanswer: \((.reply.content // "")[0:4000])\ntool_calls: \(.reply.tool_calls | tostring | .[0:1000])\n"' \
    "${files[0]}"
  ;;

*)
  echo "usage: llm-logs [ls | stats [DAY] | find PATTERN [DAY] | show DAY [MODEL]]" >&2
  exit 2
  ;;
esac
