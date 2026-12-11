#!/bin/bash

# --- Helper for bot health ---
check_bot() {
  local bot=$1
  if nc -z localhost 4222 >/dev/null 2>&1 && nats request --server nats://localhost:4222 "bot.${bot}.health" '{}' --timeout 1s >/dev/null 2>&1; then
    echo "🟢"
  else
    echo "🔴"
  fi
}

get_bridge_latency() {
  # Measure NATS request latency in ms using perl for high-res timer on macOS
  local lat; lat=$(perl -MTime::HiRes=time -e '
    $s = time();
    system("nats request --server nats://localhost:4222 bridge.health \"{}\" --timeout 1s > /dev/null 2>&1");
    printf("%.0f", (time() - $s) * 1000);
  ' 2>/dev/null)
  if [[ -z "$lat" || "$lat" == "0" ]]; then echo "🔴"; else echo "🟢 ${lat}ms"; fi
}

get_streak() {
  local last_ts; last_ts=$(tail -n 1 .cache/wrong_turns/tally.jsonl 2>/dev/null | grep -o '"ts": "[^"]*"' | cut -d'"' -f4)
  if [[ -z "$last_ts" ]]; then echo "∞"; return; fi
  # The ledger writes "+00:00" (or "Z"); BSD date's %z only reads "+0000", so normalise first.
  # An unparsable stamp is "?", never an epoch-zero streak of 20,000 days.
  local stamp; stamp=$(echo "$last_ts" | sed -E 's/Z$/+0000/; s/([+-][0-9]{2}):([0-9]{2})$/\1\2/; s/\.[0-9]+([+-])/\1/')
  local last_sec; last_sec=$(date -j -f "%Y-%m-%dT%H:%M:%S%z" "$stamp" "+%s" 2>/dev/null || date -d "$last_ts" "+%s" 2>/dev/null)
  if [[ ! "$last_sec" =~ ^[0-9]+$ ]]; then echo "?"; return; fi
  local now_sec; now_sec=$(date +%s)
  echo $(( (now_sec - last_sec) / 86400 ))
}

get_system_event_message() {
  # Check for real system events and provide motivation with accountability
  # Show: What was accomplished + Who/What did it

  # Check if a task was just completed (recent in bridge)
  local task_response; task_response=$(nats request --server nats://localhost:4222 'bridge.task.list' '{}' --timeout 1s 2>/dev/null)
  local recent_task; recent_task=$(echo "$task_response" | jq '.data.tasks[]? | select(.status == "completed") | {title, updated_at, owner, assigned_to} | @json' 2>/dev/null | tail -1)

  if [[ -n "$recent_task" ]]; then
    local task_obj; task_obj=$(echo "$recent_task" | jq -r '.' 2>/dev/null)
    local task_ts; task_ts=$(echo "$task_obj" | jq -r '.updated_at // ""' 2>/dev/null)
    local task_title; task_title=$(echo "$task_obj" | jq -r '.title // "Task"' 2>/dev/null | cut -c1-40)
    local task_owner; task_owner=$(echo "$task_obj" | jq -r '.owner // .assigned_to // "system"' 2>/dev/null | cut -c1-20)

    if [[ -n "$task_ts" ]]; then
      local task_sec; task_sec=$(date -j -f "%Y-%m-%dT%H:%M:%S%z" "$task_ts" "+%s" 2>/dev/null || date -d "$task_ts" "+%s" 2>/dev/null || echo 0)
      local now_sec; now_sec=$(date +%s)
      local diff=$((now_sec - task_sec))
      if [[ $diff -lt 300 ]]; then  # Within last 5 minutes
        echo "✅ \"$task_title\" → done (by: $task_owner)"
        return 0
      fi
    fi
  fi

  # Check if a project was just started or moved (recent change with details)
  local project_response; project_response=$(nats request --server nats://localhost:4222 'bridge.project.list' '{}' --timeout 1s 2>/dev/null)
  local recent_project; recent_project=$(echo "$project_response" | jq '.data.projects[]? | {name, status, updated_at} | @json' 2>/dev/null | sort -r | head -1)

  if [[ -n "$recent_project" ]]; then
    local proj_obj; proj_obj=$(echo "$recent_project" | jq -r '.' 2>/dev/null)
    local proj_ts; proj_ts=$(echo "$proj_obj" | jq -r '.updated_at // ""' 2>/dev/null)
    local proj_name; proj_name=$(echo "$proj_obj" | jq -r '.name // "Project"' 2>/dev/null | cut -c1-35)
    local proj_status; proj_status=$(echo "$proj_obj" | jq -r '.status // "active"' 2>/dev/null)

    if [[ -n "$proj_ts" ]]; then
      local proj_sec; proj_sec=$(date -j -f "%Y-%m-%dT%H:%M:%S%z" "$proj_ts" "+%s" 2>/dev/null || date -d "$proj_ts" "+%s" 2>/dev/null || echo 0)
      local now_sec; now_sec=$(date +%s)
      local diff=$((now_sec - proj_sec))
      if [[ $diff -lt 600 ]]; then  # Within last 10 minutes
        echo "🎯 \"$proj_name\" → $proj_status (GTD bridge)"
        return 0
      fi
    fi
  fi

  # Check for recent companion reflections (autonomous system thinking about you)
  # Reflections written to PARA in ~/Documents/personal_os/areas/companion/reflections/
  local recent_obs; recent_obs=$(find ~/Documents/personal_os/areas/companion/reflections -type f -mmin -30 2>/dev/null | sort -r | head -1)
  if [[ -n "$recent_obs" ]]; then
    local obs_name; obs_name=$(basename "$recent_obs" | cut -c1-30)
    echo "🧠 Companion: $obs_name (autonomous reflection)"
    return 0
  fi

  # Check if wrong turns count has decreased (improvement with agent attribution)
  local tally_file=".cache/wrong_turns/tally.jsonl"
  local prev_count_file="/tmp/tally_prev_count"
  if [[ -f "$tally_file" ]]; then
    local current; current=$(wc -l < "$tally_file" 2>/dev/null | tr -d ' ')
    if [[ -f "$prev_count_file" ]]; then
      local prev; prev=$(cat "$prev_count_file" 2>/dev/null)
      if [[ $current -lt $prev ]]; then
        local reduction=$((prev - current))
        # Try to find which agent fixed these (from recent wrong-turn logs)
        local latest_fixed; latest_fixed=$(tail -n 1 "$tally_file" 2>/dev/null | jq -r '.agent // .classifier // "system"' 2>/dev/null)
        echo "🔧 Fixed $reduction wrong turns (agent: $latest_fixed → improving)"
        echo "$current" > "$prev_count_file"
        return 0
      fi
    fi
    echo "$current" > "$prev_count_file"
  fi

  # Check for recent bot deployment success (show which bot)
  local snapshot_file="config/ecosystem_versions.toml"
  if [[ -f "$snapshot_file" ]]; then
    local snapshot_ts; snapshot_ts=$(stat -f %m "$snapshot_file" 2>/dev/null || stat -c %Y "$snapshot_file" 2>/dev/null)
    local now_sec; now_sec=$(date +%s)
    local diff=$((now_sec - snapshot_ts))
    if [[ $diff -lt 600 ]]; then  # Within last 10 minutes
      # Find most recently updated bot from git log
      local latest_deployed; latest_deployed=$(git log --oneline -1 "$snapshot_file" 2>/dev/null | grep -o "bot_[a-z_]*\|v[0-9.]*" | head -1 || echo "system")
      echo "⚙️ Deploy: $latest_deployed → live (from: git+salt)"
      return 0
    fi
  fi

  # No event detected
  return 1
}

# Check for real-time system events first (dopamine hits from actual accomplishments)
EVENT_MSG=$(get_system_event_message)

# Pre-calculate values that don't need to be in the array to avoid eval/quoting hell
PUBLIC_IP=$(curl -4s icanhazip.com)
WIFI_DEV=$(networksetup -listallhardwareports | awk '/Wi-Fi/{getline; print $2}')
LOCAL_IP=$(ipconfig getifaddr ${WIFI_DEV:-en0})
VPN_IP=$(ifconfig | grep -E 'utun' -A 1 | grep 'inet ' | awk '{print $2}')
UPTIME_P=$(uptime | sed 's/.*up \([^,]*\), .*/\1/')

# --- Configuration ---
# If there's a real system event happening, show motivational message (priority display)
if [[ -n "$EVENT_MSG" ]]; then
  echo "$EVENT_MSG"
else
  # Use plain strings. The evaluator will run them.
  COMMANDS=(
    "echo \"🍅 Pomo: $(cat ~/.pomo_stat 2>/dev/null || echo 'No stat')\""
    "uptime | sed 's/.* load average: //'"
    "echo \"🌐 Public: $PUBLIC_IP\""
    "echo \"🌐 Local: $LOCAL_IP\""
    "echo \"🌐 VPN: $VPN_IP\""
    "echo \"⏱️ Uptime: $UPTIME_P\""
    "vm_stat | grep 'Pages free' | awk '{print \"Free: \" \$3 \" pages\"}'"
    "echo \"🔌 Infra: $(nc -z localhost 4222 >/dev/null 2>&1 && echo 'AN:🟢' || echo 'AN:🔴') $(nc -z mini 4222 >/dev/null 2>&1 && echo 'MN:🟢' || echo 'MN:🔴') $(nc -z localhost 35432 >/dev/null 2>&1 && echo 'AD:🟢' || echo 'AD:🔴') $(nc -z localhost 30003 >/dev/null 2>&1 && echo 'MD:🟢' || echo 'MD:🔴')\""
    "echo \"🤖 Bots: $(check_bot llm && echo -n 'L:🟢 ' || echo -n 'L:🔴 ') $(check_bot gtd && echo -n 'G:🟢 ' || echo -n 'G:🔴 ') $(check_bot synapse && echo -n 'S:🟢 ' || echo -n 'S:🔴 ') $(check_bot para && echo -n 'P:🟢 ' || echo -n 'P:🔴 ') $(check_bot bridge && echo -n 'B:🟢 ' || echo -n 'B:🔴 ')\""
    "echo \"📉 Bad Turns: $(wc -l < .cache/wrong_turns/tally.jsonl 2>/dev/null || echo 0) (Streak: $(get_streak)d)\""
    "echo \"🌉 Bridge Latency: $(get_bridge_latency)\""
  )

  INDEX=$(( ($(date +%s) / 10) % ${#COMMANDS[@]} ))
  eval "${COMMANDS[$INDEX]}"
fi
