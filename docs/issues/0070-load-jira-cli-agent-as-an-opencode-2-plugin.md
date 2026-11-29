---
type: Issue
title: Load jira-cli-agent as an OpenCode 2 plugin
description: OpenCode 2.4.2 refused the v1-only export of jira-cli-agent; a v2 default definition now registers the jira-cli MCP server and the jira-ticket skill, keeping the v1 export for OpenCode 1.x.
status: closed
timestamp: 2026-11-29T01:49:31Z
---

## 0070. Load jira-cli-agent as an OpenCode 2 plugin

## Context

OpenCode 2.4.2 refuses the `jira-cli-agent` package at every start: `~/.local/share/opencode/log/opencode.log` shows "failed to load plugin target=jira-cli-agent ... Plugin must export a default definition with an id and an effect or setup function". The package's `packages/jira-cli-agent/index.ts` exports only the OpenCode 1.x factory `export const server`, whose `config` hook registers the `jira-cli` MCP server and the skills directory ([ADR 0032](/adr/0032-agent-plugins-for-four-harnesses-ship-from-this-repository.md)). The sibling se-project package fixed the same refusal in its commit 6068b04 with a v2 default definition using `ctx.mcp.transform`.

## Acceptance

- AC1: The default export is a v2 definition (`id` `jira-cli`, `setup`) whose setup registers the `jira-cli` MCP server through `ctx.mcp.transform` only when the user has no `jira-cli` entry, and registers the `jira-ticket` skill through `ctx.skill.transform` with the editor's `add` (name and description parsed from `SKILL.md`, its absolute path and content) only when the editor has no `jira-ticket` skill. (`verify_by: test`)
- AC2: The OpenCode 1.x `server` export keeps its behavior. (`verify_by: test`)
- AC3: OpenCode 2.4.2, given the package by local path in a temporary config, loads it with no "failed to load plugin" or "disabled plugin" line and lists the `jira-cli` MCP server and the `jira-ticket` skill. (`verify_by: command`)

## Decision

- Keep the v1 `export const server` beside the v2 default definition, so OpenCode 1.x keeps working (the se-configs guardrail-bridge plugin exports the same two shapes).
- On OpenCode 2.x the skill is registered whole through the skill editor's `add`: `setup` reads `skills/jira-ticket/SKILL.md`, parses its `name` and `description` frontmatter keys and passes them with the file's absolute path and content. The 2.4.2 skill editor has `list`, `get`, `add`, `update` and `remove` and no directory source; a `draft.source` call threw "draft.source is not a function" at load. Owner's choice, 2026-11-28. Not taken: a fixed name and description in `index.ts` (two homes for the description); no skill on 2.x (drops the feature).

## Plan

One slice: `packages/jira-cli-agent/index.ts`, its tests, the package README and `scripts/prove-plugins.sh` where its OpenCode checks need the 2.x form.

## Scope

In: `packages/jira-cli-agent/index.ts` (v2 default definition beside the v1 `server`), its tests, the package README, `scripts/prove-plugins.sh` (OpenCode proved on 2.x), and the OpenCode line of ADR 0032. Out: the Claude Code, Codex and Pi plugins; the other agent packages (active-collab-agent and siblings).

## Outcome

Delivered on branch `fix/ek-opencode-v2-plugin`. The default export `{ id: "jira-cli", server, setup }` loads in OpenCode 2.4.2: `scripts/prove-plugins.sh` prints `ok opencode` (the temporary log shows `loading plugin … jira-cli-agent` and `mcp connected server=jira-cli tools=3`, and `skill.list` returns `jira-ticket`), and the same script fails against the v1-only `index.ts` of origin/main ("failed to load plugin … Plugin must export a default definition"). `node --test 'packages/jira-cli-agent/*.test.ts'` runs 19 tests, including `default.server`, which OpenCode 1.19's loader reads. OpenCode 1.x support is inferred from its v1.19.0 loader source; no 1.x binary was run. The proof script's 1.x path (`opencode debug skill`) was dropped, since 2.4.2 lacks that command.
