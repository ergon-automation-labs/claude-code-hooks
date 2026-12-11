# Claude Code hook scripts. `make help` lists the targets.
#
# These scripts are symlinked from ~/.claude/hooks, so a push is a change to every
# session's guardrails: a syntax error here breaks every tool call, not one repo.

SHELL := /bin/bash
SCRIPTS := $(wildcard *.sh)

.DEFAULT_GOAL := help
.PHONY: help check push status

help:  ## List targets
	@grep -E '^[a-zA-Z_-]+:.*## ' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  %-10s %s\n", $$1, $$2}'

check:  ## Syntax-check every hook (bash -n), executable bits, and shellcheck (warning level) when installed
	@fail=0; \
	for f in $(SCRIPTS); do \
		bash -n "$$f" || { echo "❌ syntax: $$f"; fail=1; }; \
		[ -x "$$f" ] || { echo "❌ not executable: $$f"; fail=1; }; \
	done; \
	if command -v shellcheck >/dev/null 2>&1; then \
		shellcheck -S warning $(SCRIPTS) || fail=1; \
	else \
		echo "ℹ️  shellcheck not installed; ran bash -n only"; \
	fi; \
	[ $$fail -eq 0 ] && echo "✅ $(words $(SCRIPTS)) hooks pass"; \
	exit $$fail

push: check  ## Check, refuse a dirty tree, then push the current branch (no-op when nothing is ahead)
	@if [ -n "$$(git status --porcelain)" ]; then \
		echo "❌ Uncommitted changes — commit first (make push does not commit):"; \
		git status --short; exit 1; \
	fi
	@git fetch --quiet
	@if [ -z "$$(git rev-list @{u}..HEAD 2>/dev/null)" ]; then \
		echo "ℹ️  Nothing to push: HEAD is already on $$(git rev-parse --abbrev-ref @{u})"; exit 0; \
	fi; \
	git push

status:  ## Branch, ahead/behind, and uncommitted files
	@git status -sb
