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
  local lat=$(perl -MTime::HiRes=time -e '
    $s = time();
    system("nats request --server nats://localhost:4222 bridge.health \"{}\" --timeout 1s > /dev/null 2>&1");
    printf("%.0f", (time() - $s) * 1000);
  ' 2>/dev/null)
  if [[ -z "$lat" || "$lat" == "0" ]]; then echo "🔴"; else echo "🟢 ${lat}ms"; fi
}

get_streak() {
  local last_ts=$(tail -n 1 .cache/wrong_turns/tally.jsonl 2>/dev/null | grep -o '"ts": "[^"]*"' | cut -d'"' -f4)
  if [[ -z "$last_ts" ]]; then echo "∞"; return; fi
  local last_sec=$(date -j -f "%Y-%m-%dT%H:%M:%S%z" "$last_ts" "+%s" 2>/dev/null || date -d "$last_ts" "+%s" 2>/dev/null)
  local now_sec=$(date +%s)
  local diff=$(( (now_sec - last_sec) / 86400 ))
  echo "$diff"
}

get_system_event_message() {
  # Check for real system events and provide motivation based on them
  # Motivational messages tied to actual accomplishments (dopamine hits!)

  # Check if a task was just completed (recent in bridge)
  local recent_task=$(nats request --server nats://localhost:4222 'bridge.task.list' '{}' --timeout 1s 2>/dev/null | \
    jq '.data.tasks[]? | select(.status == "completed") | .updated_at' 2>/dev/null | sort -r | head -1)
  if [[ -n "$recent_task" ]]; then
    local task_ts=$(echo "$recent_task" | tr -d '"')
    local task_sec=$(date -j -f "%Y-%m-%dT%H:%M:%S%z" "$task_ts" "+%s" 2>/dev/null || date -d "$task_ts" "+%s" 2>/dev/null || echo 0)
    local now_sec=$(date +%s)
    local diff=$((now_sec - task_sec))
    if [[ $diff -lt 300 ]]; then  # Within last 5 minutes
      # Varied motivational messages
      local msgs=(
        "🎉 Done! That's a win"
        "✅ Task crushed"
        "💪 Momentum building"
        "🚀 You're on fire"
        "⭐ Another one down"
      )
      local idx=$((RANDOM % ${#msgs[@]}))
      echo "${msgs[$idx]}"
      return 0
    fi
  fi

  # Check if a project was just started or moved (recent change)
  local recent_project=$(nats request --server nats://localhost:4222 'bridge.project.list' '{}' --timeout 1s 2>/dev/null | \
    jq '.data.projects[]? | .updated_at' 2>/dev/null | sort -r | head -1)
  if [[ -n "$recent_project" ]]; then
    local proj_ts=$(echo "$recent_project" | tr -d '"')
    local proj_sec=$(date -j -f "%Y-%m-%dT%H:%M:%S%z" "$proj_ts" "+%s" 2>/dev/null || date -d "$proj_ts" "+%s" 2>/dev/null || echo 0)
    local now_sec=$(date +%s)
    local diff=$((now_sec - proj_sec))
    if [[ $diff -lt 600 ]]; then  # Within last 10 minutes
      echo "🎯 Project shifted → forward motion"
      return 0
    fi
  fi

  # Check for recent companion reflections (autonomous system thinking about you)
  local recent_obs=$(find ~/.cache/companion_observations -type f -mmin -30 2>/dev/null | head -1)
  if [[ -n "$recent_obs" ]]; then
    echo "🧠 Companion reflected — you're being seen"
    return 0
  fi

  # Check if wrong turns count has decreased (improvement)
  local tally_file=".cache/wrong_turns/tally.jsonl"
  local prev_count_file="/tmp/tally_prev_count"
  if [[ -f "$tally_file" ]]; then
    local current=$(wc -l < "$tally_file" 2>/dev/null | tr -d ' ')
    if [[ -f "$prev_count_file" ]]; then
      local prev=$(cat "$prev_count_file" 2>/dev/null)
      if [[ $current -lt $prev ]]; then
        local reduction=$((prev - current))
        echo "🎉 Fixed $reduction wrong turns — learning faster"
        echo "$current" > "$prev_count_file"
        return 0
      fi
    fi
    echo "$current" > "$prev_count_file"
  fi

  # Check for recent bot deployment success (from ecosystem snapshot)
  local snapshot_file="config/ecosystem_versions.toml"
  if [[ -f "$snapshot_file" ]]; then
    local snapshot_ts=$(stat -f %m "$snapshot_file" 2>/dev/null || stat -c %Y "$snapshot_file" 2>/dev/null)
    local now_sec=$(date +%s)
    local diff=$((now_sec - snapshot_ts))
    if [[ $diff -lt 600 ]]; then  # Within last 10 minutes
      echo "⚙️ Deploy succeeded → system updated"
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
