#!/bin/bash
# Claude Code (and Codex) hook → Juggle sidebar.
# Forwards the hook's JSON (stdin) to the local app, and never fails Claude Code or Codex.
# ("Expect:" stops curl from waiting a second for a go-ahead before it sends a large report.)
# With the argument "codex" (Codex's hooks.json, see add_hooks.py) the event is marked as Codex's.
#
# With the argument "ask" (Claude Code's PermissionRequest, see add_hooks.py) it also waits for your answer:
# Claude Code shows its prompt in the terminal as always, and beside it this waits until you press a button in
# Juggle. What it prints is only ever that answer. If Juggle isn't running, or you answer in the terminal, it
# ends and prints nothing. In every other case it prints nothing at all.

url="http://127.0.0.1:${JUGGLE_PORT:-47823}/event"
headers=(
  -H "Content-Type: application/json"
  -H "X-Juggle: 1"
  -H "Expect:"
  -H "X-App-Bundle: ${__CFBundleIdentifier:-}"
  -H "X-Term-Program: ${TERM_PROGRAM:-}"
  -H "X-Entrypoint: ${CLAUDE_CODE_ENTRYPOINT:-}"
)

# (Only a session in a terminal is waited for: a scripted run has no prompt beside this one to answer instead.)
if [ "${1:-}" = "ask" ] && [ "${CLAUDE_CODE_ENTRYPOINT:-}" = "cli" ]; then
  exec 3<&0
  curl -s -f --connect-timeout 1 -m 590 -X POST "$url" "${headers[@]}" -H "X-Juggle-Reply: 1" --data-binary @- <&3 2>/dev/null &
  waiting=$!
  # (Claude Code ends the hook once the prompt is answered in the terminal: the wait ends with it.)
  trap 'kill "$waiting" 2>/dev/null; exit 0' TERM INT HUP
  wait "$waiting"
  exit 0
fi

if [ "${1:-}" = "codex" ]; then
  headers+=(-H "X-Juggle-Source: codex")
fi
curl -s -m 1 -X POST "$url" "${headers[@]}" --data-binary @- >/dev/null 2>&1
exit 0
