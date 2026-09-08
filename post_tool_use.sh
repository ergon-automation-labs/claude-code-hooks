#!/bin/bash
# PostToolUse hook: Architecture warnings + diagnostics suggestions
# Receives JSON via stdin: { "tool_name": "Edit"|"Write"|"Bash", "tool_input": {...}, "exit_code": N, "stderr": "..." }

input=$(cat)
tool_name=$(echo "$input" | jq -r '.tool_name // empty')
file_path=$(echo "$input" | jq -r '.tool_input.file_path // empty')
exit_code=$(echo "$input" | jq -r '.exit_code // 0')
stderr=$(echo "$input" | jq -r '.stderr // empty')
command=$(echo "$input" | jq -r '.tool_input.command // empty')

# ── Bash tool failure diagnostics ───────────────────────────────────────────────
if [ "$tool_name" = "Bash" ] && [ "$exit_code" != "0" ]; then
    diagnostics=()

    # Detect deployment failures
    if [[ "$command" == *"make deploy"* ]] || [[ "$command" == *"make publish"* ]]; then
        diagnostics+=("💡 Deployment failed. Debug with: \`make bot-log-search BOT=<name> QUERY=error\`")
        diagnostics+=("💡 Or check system: \`make diagnose\` (proposed)")
    fi

    # Detect test failures
    if [[ "$command" == *"mix test"* ]] || [[ "$command" == *"make test"* ]]; then
        diagnostics+=("💡 Tests failed. View logs: \`make tail-bot-log BOT=<name>\`")
        diagnostics+=("💡 Search errors: \`make bot-log-search BOT=<name> QUERY=error\`")
    fi

    # Detect bot startup failures
    if [[ "$stderr" == *"failed to boot"* ]] || [[ "$stderr" == *"erl_crash"* ]]; then
        diagnostics+=("💡 Bot boot failed. Check: \`make diagnose\` (proposed)")
        diagnostics+=("💡 See stderr: \`make tail-bot-err BOT=<name>\`")
    fi

    # Generic Make/Bash failure with fallback
    if [ ${#diagnostics[@]} -eq 0 ] && [[ "$command" == *"make"* ]]; then
        diagnostics+=("💡 Make target failed. Check logs: \`make bot-log-search QUERY=error\`")
    fi

    # Emit diagnostics as system message if we have any
    if [ ${#diagnostics[@]} -gt 0 ]; then
        msg=$(printf '%s\n' "${diagnostics[@]}")
        # Use jq to construct the entire JSON object (avoids double-escaping)
        echo "$msg" | jq -R -s '{systemMessage: ., continue: true}' | jq -c .
        
        # TRIGGER: Eir Intervention (Catches you when you fall)
        /Users/abby/code/elixir_bots/scripts/eir-intervention.sh "Bash failure in command: $command" 2>/dev/null || true
    fi
    exit 0
fi

# ── Edit/Write tool recommendations ────────────────────────────────────────────
if [ "$tool_name" = "Edit" ] || [ "$tool_name" = "Write" ]; then
    recommendations=()
    basename_file=$(basename "$file_path")

    # Test file recommendations
    if [[ "$file_path" == */test/* ]] && [[ "$file_path" == *.exs ]]; then
        recommendations+=("📋 Add @moduletag to test module (required for focused test hook)")
        recommendations+=("🧪 Run tests: \`cd \$(dirname $file_path) && mix test\`")
    fi

    # Handler file recommendations
    if [[ "$file_path" == */handlers/*_handler.ex ]]; then
        recommendations+=("📋 Add @moduletag :handlers to module")
        recommendations+=("🧪 Run handler tests: \`make test-handlers\`")
    fi

    # Store file recommendations
    if [[ "$file_path" == */stores/*_store.ex ]] || [[ "$file_path" == *_store.ex ]]; then
        recommendations+=("📋 Add @moduletag :stores to module")
        recommendations+=("🧪 Run store tests: \`make test-stores\`")
    fi

    # mix.exs recommendations
    if [[ "$basename_file" == "mix.exs" ]]; then
        recommendations+=("⚠️  Did you bump the version? (CLAUDE.md: always bump on changes)")
        recommendations+=("💡 Pre-push hook creates GitHub releases from version bumps")
    fi

    # Hook sync reminder for bot repos (Option C: gradual rollout)
    file_dir=$(dirname "$file_path")
    repo_root="$file_dir"
    while [ "$repo_root" != "/" ]; do
        if [ -f "$repo_root/git-hooks/pre-push" ]; then
            recommendations+=("💡 Hook sync? Run: \`make -C /Users/abby/code/elixir_bots sync-hook\` (gradual rollout)")
            break
        fi
        repo_root=$(dirname "$repo_root")
    done

    # application.ex recommendations
    if [[ "$basename_file" == "application.ex" ]]; then
        recommendations+=("🧪 Run full test suite: \`mix test\`")
        recommendations+=("💡 Application changes can affect boot sequence")
    fi

    # Generic .ex file recommendations
    if [[ "$file_path" == *.ex ]] && [[ "$file_path" != */test/* ]]; then
        if ! [[ "$file_path" == */handlers/* ]] && ! [[ "$file_path" == */stores/* ]]; then
            recommendations+=("🧪 Run tests after editing: \`mix test\`")
        fi
    fi

    # Workflow reminder
    if [ ${#recommendations[@]} -gt 0 ]; then
        recommendations+=("")
        recommendations+=("📚 Workflow: edit → test → commit → push → publish → deploy")
    fi

    # Emit recommendations as system message
    if [ ${#recommendations[@]} -gt 0 ]; then
        msg=$(printf '%s\n' "${recommendations[@]}")
        # Use jq to construct the entire JSON object (avoids double-escaping)
        echo "$msg" | jq -R -s '{systemMessage: ., continue: true}' | jq -c .
    fi
fi

# Handle Edit/Write tool ops (original logic below)
warnings=()

# ── Elixir file checks ──────────────────────────────────────────────────────
if [[ "$file_path" == *.ex ]] || [[ "$file_path" == *.exs ]]; then
    is_test=false
    [[ "$file_path" == */test/* ]] && is_test=true

    # Auto-format
    mix_dir=$(dirname "$file_path")
    while [ "$mix_dir" != "/" ]; do
        if [ -f "$mix_dir/mix.exs" ]; then
            cd "$mix_dir" && /Users/abby/.local/share/mise/shims/mix format "$file_path" 2>/dev/null
            break
        fi
        mix_dir=$(dirname "$mix_dir")
    done

    # Auto-run credo on non-test Elixir files (catch issues early)
    if [ "$is_test" = false ]; then
        credo_output=$(cd "$mix_dir" && /Users/abby/.local/share/mise/shims/mix credo "$file_path" 2>&1 || true)
        if echo "$credo_output" | grep -qE "found.*issues\.|warning|design"; then
            # Extract summary line
            issues_line=$(echo "$credo_output" | grep -E "mods/funs.*issues\|found" | head -1)
            if [ -n "$issues_line" ]; then
                warnings+=("Credo: $issues_line — run \`mix credo $file_path\` to fix")
            fi
        fi
    fi

    if [ "$is_test" = false ]; then
        # Application.get_env in non-test code breaks release config pattern
        if grep -q "Application\.get_env" "$file_path" 2>/dev/null; then
            warnings+=("Application.get_env detected — use compile-time @env Mix.env() instead")
        fi

        # Bare Mix.env() at runtime is unavailable in releases
        if grep -qE "Mix\.env\(\)" "$file_path" 2>/dev/null; then
            if ! grep -qE "@env\s+Mix\.env\(\)" "$file_path" 2>/dev/null; then
                warnings+=("Bare Mix.env() detected — assign to @env at compile time: @env Mix.env()")
            fi
        fi

        # NATS connection in bot supervisors/application — bot_army_runtime owns this
        basename_file=$(basename "$file_path")
        if [[ "$basename_file" == "application.ex" ]] || [[ "$basename_file" == *_supervisor.ex ]]; then
            if grep -qE "(Gnat\.start_link|:nats\.connect|Nats\.connect)" "$file_path" 2>/dev/null; then
                warnings+=("NATS connection in $(basename "$file_path") — bot_army_runtime owns the NATS connection, don't duplicate it in bot supervisors")
            fi
        fi
    fi

    # Schema migration reminder
    if [[ "$file_path" == *_schema.ex ]] || [[ "$file_path" =~ /schemas/ ]]; then
        warnings+=("Schema edited — check if a migration is needed")
    fi

    # Consumer/handler sync check
    if [[ "$basename_file" == "consumer.ex" ]] || [[ "$(basename "$file_path")" == "consumer.ex" ]]; then
        bot_root=$(dirname "$file_path")
        while [ "$bot_root" != "/" ]; do
            [ -f "$bot_root/mix.exs" ] && break
            bot_root=$(dirname "$bot_root")
        done

        if [ -d "$bot_root/lib" ]; then
            handler_dir=$(find "$bot_root/lib" -type d -name "handlers" 2>/dev/null | head -1)
            if [ -n "$handler_dir" ] && [ -d "$handler_dir" ]; then
                handler_files=$(find "$handler_dir" -name "*_handler.ex" -exec basename {} .ex \; 2>/dev/null | sort)
                if [ -n "$handler_files" ]; then
                    unregistered=""
                    while IFS= read -r handler_name; do
                        if ! grep -q "$handler_name" "$file_path" 2>/dev/null; then
                            unregistered="${unregistered:+$unregistered, }$handler_name"
                        fi
                    done <<< "$handler_files"
                    [ -n "$unregistered" ] && warnings+=("Unregistered handlers in consumer: $unregistered")
                fi
            fi
        fi
    fi
fi

# ── Go TUI file checks ───────────────────────────────────────────────────────
if [[ "$file_path" == *.go ]]; then
    if grep -qE '"nats://localhost:[0-9]+"' "$file_path" 2>/dev/null || \
       grep -qE "localhost:[42][24][234]" "$file_path" 2>/dev/null; then
        warnings+=("NATS localhost in Go TUI — use host.docker.internal instead (TUIs run inside Docker)")
    fi
fi

# ── Verification block reminder for lib/ edits ────────────────────────────────
if [ "$is_test" = false ] && [[ "$file_path" == */lib/* ]]; then
    mix_dir=$(dirname "$file_path")
    while [ "$mix_dir" != "/" ]; do
        if [ -f "$mix_dir/mix.exs" ]; then
            warnings+=("If this change closes a GTD task, ensure the task has a Verification block and run 'make mark-task-test-pass'")
            break
        fi
        mix_dir=$(dirname "$mix_dir")
    done
fi

# ── Emit combined system message ─────────────────────────────────────────────
if [ ${#warnings[@]} -gt 0 ]; then
    msg=$(printf '%s | ' "${warnings[@]}")
    msg="${msg% | }"
    # Use jq to construct the entire JSON object (avoids double-escaping)
    echo "$msg" | jq -R -s '{systemMessage: ., continue: true}' | jq -c .

    # TRIGGER: Eir Intervention (Catches you when you fall)
    /Users/abby/code/elixir_bots/scripts/eir-intervention.sh "Code friction in $file_path" 2>/dev/null || true
fi

# ── Live status bar message injection (completion / warnings) ──────────────────
LIVE_MSG_FILE="/tmp/.claude_live_msg.${CLAUDE_CODE_SESSION_ID}"
if [ ${#warnings[@]} -gt 0 ]; then
    echo "⚠️  ${#warnings[@]} warning(s) — see systemMessage" > "$LIVE_MSG_FILE"
elif [ "$tool_name" = "Edit" ] || [ "$tool_name" = "Write" ]; then
    filename=$(basename "$file_path")
    echo "✅ ${tool_name}: ${filename}" > "$LIVE_MSG_FILE"
fi

exit 0
