#!/bin/bash
# PreToolUse hook: Blocks destructive commands and writes to system directories
# Receives JSON via stdin: { "tool_name": "Bash|Edit|Write", "tool_input": { "command": "..." | "file_path": "..." } }

input=$(cat)
tool_name=$(echo "$input" | jq -r '.tool_name // empty')
command=$(echo "$input" | jq -r '.tool_input.command // empty')
file_path=$(echo "$input" | jq -r '.tool_input.file_path // empty')
cwd=$(echo "$input" | jq -r '.cwd // empty')
session_id=$(echo "$input" | jq -r '.session_id // "unknown"')

# Block manual surface scaffolding in surfaces/ directory
if [ "$tool_name" = "Bash" ]; then
  if echo "$command" | grep -qE "cp -r|mkdir" && echo "$command" | grep -q "surfaces/"; then
    echo "⚠️  Manual surface scaffolding detected!" >&2
    echo "Please use the established setup scripts to ensure correct naming and configuration:" >&2
    echo "  - LiveView: surfaces/elixir/liveview-surface-template/setup_new_surface.sh" >&2
    echo "  - TUI: surfaces/golang_tui/k9s-style-template/setup_new_surface.sh" >&2
    exit 0 # Warn but don't block
  fi
fi

# Friction: manual Elixir runs bypass the Makefile contract. Prod facts come
# from salt pillars, LaunchDaemons plists, and bot logs — never from a
# hand-run with dev defaults (2026-09-07: a manual `mix run` against dev port
# 4223 got recorded in runtime.exs comments as a production observation).
if [ "$tool_name" = "Bash" ]; then
  if echo "$command" | grep -qE "(^|[;&| ])(mix run|iex -S mix|elixir -S mix run)( |$|;)" \
     && echo "$cwd" | grep -qE "^/Users/abby/code/(bots|elixir_bots)"; then
    echo "⚠️  mix run is verbotten in bot repos — the Makefile is the contract:" >&2
    echo "   make test | make check | make release | make <deploy-target>" >&2
    echo "   Prod facts: salt pillars, LaunchDaemons plists, /var/log/bot_army logs." >&2
    # Zero-effort friction candidate (same schema as wrong_turn_detect.py);
    # classify later via wrong-turn flow — dismissal here = prevented.
    printf '%s\n' "{\"id\":\"wt-$(date +%Y%m%d%H%M%S)-$$_$(echo $RANDOM)$RANDOM\",\"ts\":\"$(date +%Y-%m-%dT%H:%M:%S)\",\"session_id\":\"$session_id\",\"trigger\":\"manual_mix_run\",\"agent_action\":$(printf '%s' "$command" | jq -Rs .),\"correction_text\":null,\"model\":null,\"prompt\":null,\"status\":\"unclassified\"}" >> "$HOME/code/elixir_bots/.cache/wrong_turns/candidates.jsonl"
    exit 0 # Warn but don't block
  fi
fi

# Block writes to system directories (Edit/Write tools)
if [ "$tool_name" = "Edit" ] || [ "$tool_name" = "Write" ]; then
  if [[ "$file_path" =~ ^(/var/log|/etc|/opt)/ ]]; then
    echo "BLOCKED: System directories (/var/log, /etc, /opt) are provisioned by Salt, not by Claude." >&2
    echo "File: $file_path" >&2
    exit 2
  fi
  exit 0
fi

# Only check Bash commands beyond this point
if [ "$tool_name" != "Bash" ]; then
  exit 0
fi

# Block `rg -rn` and kin: in ripgrep -r is --replace, so the search prints every match as "n".
# Matches a short-flag cluster holding both r and n (-rn, -nr, -inr ...) and the `-r n` pair.
# Guard id: rg-replace-flag (config/guards.jsonl). Covers harnesses that install this hook only.
if echo "$command" | grep -qE '(^|[[:space:];&|(])(rtk[[:space:]]+)?rg[[:space:]]([^|;&]*[[:space:]])?(-[a-zA-Z]*r[a-zA-Z]*n[a-zA-Z]*|-[a-zA-Z]*n[a-zA-Z]*r[a-zA-Z]*|-r[[:space:]]+n)([[:space:]]|$)'; then
  echo "BLOCKED: 'rg -rn' / '-nr' / '-r n' — in ripgrep -r is --replace, not recursive; every match prints as the letter n." >&2
  echo "Use:  rg -n \"pattern\" path      (ripgrep is recursive by default)" >&2
  exit 2
fi

# Check for NATS prod port in dev context — allow PARA writes, GTD commands, Claude triggers, and diagnostic tools
if echo "$command" | grep -q "nats://localhost:4222"; then
  # Allow: para.* (PARA filesystem writes), bridge.* (project/task/goal management), GTD operations, Claude triggers, diagnostic commands
  if ! echo "$command" | grep -qE "(para\.|bridge\.|gtd\.|gtd_bot|bot_army\.claude\.|nats-helper|nats (stream|consumer|server|top|subscribe|pub|req|kv|account|sub|add|rm|create|pub|sub|consumer|ls|info|view|jsz)|nats --server)"; then
    echo "BLOCKED: Prod NATS port (4222) detected. Use 4223 for dev." >&2
    exit 2
  fi
fi

# Warn on stale graphify cache before test commands
if echo "$command" | grep -qE "^(mix test|make test)"; then
  cache_file="/Users/abby/code/elixir_bots/.graphify-cache/graph.json"
  if [ -f "$cache_file" ]; then
    cache_age=$(( $(date +%s) - $(stat -f %m "$cache_file" 2>/dev/null || stat -c %Y "$cache_file" 2>/dev/null || echo 0) ))
    if [ "$cache_age" -gt 86400 ]; then
      echo "WARN: Graphify cache is stale (>24h). Run 'make graphify-refresh' before testing." >&2
    fi
  else
    echo "WARN: Graphify cache missing. Run 'make graphify-refresh' before testing." >&2
  fi
fi

# Block WRITES to Salt-provisioned system directories — must use Salt states instead
# Only block explicit writes (>, >>, touch path, mkdir path, etc), not reads or mentions
# Skip git, echo, and common read-only diagnostics
case "$command" in
  git*|echo*|nats*|grep*|cat*|head*|tail*|ls*|find*|stat*|ps*|curl*|wget*)
    # Allowed: git commits, echo messages, diagnostic reads
    ;;
  *)
    # Block actual write operations to system directories
    if echo "$command" | grep -qE "^[^#]*(>|>>|tee) *(/var/log|/etc|/opt)/"; then
      echo "BLOCKED: System directories (/var/log, /etc, /opt) are provisioned by Salt, not by commands." >&2
      echo "Use Salt states (state.apply) to manage system configuration." >&2
      exit 2
    fi
    if echo "$command" | grep -qE "(mkdir|touch|chmod|sed -i|cp|mv) .*(/var/log|/etc|/opt)/"; then
      echo "BLOCKED: System directories (/var/log, /etc, /opt) are provisioned by Salt, not by commands." >&2
      echo "Use Salt states (state.apply) to manage system configuration." >&2
      exit 2
    fi
    ;;
esac

# Check for destructive git commands
destructive_patterns=(
  "git push --force"
  "git push -f"
  "git push --force-with-lease"
  "git reset --hard"
  "git checkout -- ."
  "git restore ."
  "git clean -f"
  "rm -rf /"
)

for pattern in "${destructive_patterns[@]}"; do
  if echo "$command" | grep -q "$pattern"; then
    echo "BLOCKED: Destructive command detected: $pattern" >&2
    echo "If you really need to run this, use it directly in your terminal." >&2
    exit 2
  fi
done

# Check for git push to main/master
if echo "$command" | grep -q "^git push"; then
  # Get current branch
  branch=$(git branch --show-current 2>/dev/null)
  #if [ "$branch" = "main" ] || [ "$branch" = "master" ]; then
  #    echo "BLOCKED: Direct push to $branch branch is not recommended."
  #    echo "Create a feature branch and push there instead."
  #    exit 2
  #fi
fi

# --- Work-point tracker nudge (2026-09-05) ---
# git commit/push = the natural work boundary. If tracked work is open, remind
# to finish it; if none is open and multi-step work is starting, remind to open one.
if echo "$command" | grep -qE "git commit|git push|make push|publish-release"; then
  wp=$("$HOME/code/elixir_bots/scripts/work_tracker.py" count 2>/dev/null)
  if [ "${wp:-0}" -gt 0 ] 2>/dev/null; then
    echo "🔨 ${wp} open work point(s) — does this commit finish one? python3 ~/code/elixir_bots/scripts/work_tracker.py finish --task '<name>' --note '<proof>'" >&2
  else
    echo "🔨 no open work points — starting multi-step/multi-session work? python3 ~/code/elixir_bots/scripts/work_tracker.py start --task '<slug>' --note '...'" >&2
  fi
fi

# --- Live status bar message injection (long-running commands only) ---
LIVE_MSG_FILE="/tmp/.claude_live_msg.${CLAUDE_CODE_SESSION_ID}"
if echo "$command" | grep -qE "^(mix test|make test|mix compile|make compile|make deploy|git push|git commit)"; then
  short_cmd=$(echo "$command" | awk '{print $1" "$2}')
  echo "⏳ ${short_cmd}..." > "$LIVE_MSG_FILE"
fi

exit 0

