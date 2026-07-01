#!/bin/bash
# hooks 共通: 構造化JSONロギング。各 hook が permissionDecision を出すたびに
# ~/.claude/logs/hooks.jsonl に1行追記する。配布物の false positive 分析・効き目検証用。
#
# 使い方(各 hook 側):
#   . "$HOME/.claude/hooks/lib/log.sh"
#   hooks_log "rm-project-scope-guard" "deny" "$cmd" "理由..."
#
# 設計方針:
#  - **副作用ゼロ**: ロギング失敗で hook 本体の判定が変わってはならない。jq 不在・
#    ログディレクトリ作成失敗・書込失敗は全て黙って無視(stderr出力もしない)。
#  - **追記専用**: append (>>) で書き、ローテーションはしない(運用で外部から消す前提)。
#    Claude Code の jsonl 文化(history.jsonl 等)と同じ。
#  - **PII最小化**: tool_input.command は配布相手のローカル機微パスを含みうるが、
#    hook の決定理由を後から追跡するには必須。配布版で困るなら HOOKS_LOG_DISABLE=1 で停止。

HOOKS_LOG_FILE="${HOOKS_LOG_FILE:-$HOME/.claude/logs/hooks.jsonl}"

hooks_log() {  # $1=hook名 $2=decision(deny/ask/allow) $3=コマンド本文 $4=reason
  [ "${HOOKS_LOG_DISABLE:-}" = "1" ] && return 0
  command -v jq >/dev/null 2>&1 || return 0

  local dir
  dir=$(dirname "$HOOKS_LOG_FILE")
  mkdir -p "$dir" 2>/dev/null || return 0

  local ts
  ts=$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null) || return 0

  jq -cn \
    --arg ts "$ts" \
    --arg hook "$1" \
    --arg decision "$2" \
    --arg cmd "$3" \
    --arg reason "$4" \
    '{ts:$ts, hook:$hook, decision:$decision, cmd:$cmd, reason:$reason}' \
    >> "$HOOKS_LOG_FILE" 2>/dev/null || true
}
