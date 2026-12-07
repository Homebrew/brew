#!/bin/bash
# `Stop` hook for Claude Code and Codex: when `./bin/brew lgtm` fails, tell the
# agent once per turn to fix the failures rather than stop.

# `</dev/null` keeps the hook's JSON input on stdin for `grep` below.
cd "$(dirname "$0")/../.." && ./bin/brew lgtm </dev/null >&2 && exit 0

# Both agents set `stop_hook_active` once the agent has been told to continue:
# only fail then so that failures it cannot fix do not loop forever.
[[ ! -t 0 ]] && grep --quiet '"stop_hook_active": *true' && exit 1

# Not exit status 2 with the output on stderr: Claude Code takes "No such file"
# there to mean that this script is missing and lets the agent stop.
printf '%s\n' '{"decision":"block","reason":"./bin/brew lgtm failed. Run it, fix the failures and repeat until it passes before stopping."}'
