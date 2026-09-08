#!/bin/bash

check_bot() {
  local bot=$1
  if nc -z localhost 4222 >/dev/null 2>&1 && nats request --server nats://localhost:4222 "bot.${bot}.health" '{}' --timeout 1s >/dev/null 2>&1; then
    echo "🟢"
  else
    echo "🔴"
  fi
}

# Connectivity Lights
AN_LIGHT=$(nc -z localhost 4222 >/dev/null 2>&1 && echo "🟢" || echo "🔴")
MN_LIGHT=$(nc -z mini 4222 >/dev/null 2>&1 && echo "🟢" || echo "🔴")
AD_LIGHT=$(nc -z localhost 35432 >/dev/null 2>&1 && echo "🟢" || echo "🔴")
MD_LIGHT=$(nc -z localhost 30003 >/dev/null 2>&1 && echo "🟢" || echo "🔴")

# Bot Lights
LLM_LIGHT=$(check_bot llm)
GTD_LIGHT=$(check_bot gtd)
SYN_LIGHT=$(check_bot synapse)
PARA_LIGHT=$(check_bot para)
BRIDGE_LIGHT=$(check_bot bridge)

echo "AN:${AN_LIGHT} MN:${MN_LIGHT} AD:${AD_LIGHT} MD:${MD_LIGHT} L:${LLM_LIGHT} G:${GTD_LIGHT} S:${SYN_LIGHT} P:${PARA_LIGHT} B:${BRIDGE_LIGHT}"
