#!/bin/bash
# PreToolUse(Bash) hook: パッケージ導入コマンド(npm/pnpm/yarn/composer/pip/brew/go の
# install|add|require|update|get 系。build|test|run は対象外)を検知して ask に倒す。
# 実際のWeb確認(リリース1ヶ月経過&サプライチェーン侵害有無)はメインClaudeが行い承認前に提示する。
# 異常時(JSON不正/grep異常)も安全側 ask。
#
# 例外(allow): `npm ci` / `yarn ci` のみ素通り。これらは pkg 引数を取らない再現専用コマンドで
#   AutoMode 自走中の lockfile 整合チェックで頻発するため、毎回 ask で止めると詰まる。
#   その他の install (引数なし npm install 含む) は ask に倒す。複合コマンド(`npm install x && npm install` 等)
#   や `-g`/`--save-dev` 混入での bypass 事故を防ぐため、シンプルな allowlist に絞る。

. "$HOME/.claude/hooks/lib/log.sh"

input=$(cat)

if ! printf '%s' "$input" | jq -e . >/dev/null 2>&1; then
  hooks_log "package-install-guard" "ask" "" "hook入力の解析に失敗"
  printf '%s' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"ask","permissionDecisionReason":"package-install-guard: hook入力の解析に失敗しました。安全側で確認を求めます。"}}'
  exit 0
fi

cmd=$(printf '%s' "$input" | jq -r '.tool_input.command // ""' 2>/dev/null)

ask() {
  hooks_log "package-install-guard" "ask" "$cmd" "$1"
  printf '%s' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"ask","permissionDecisionReason":"'"$1"'"}}'
  exit 0
}

# パッケージ導入系コマンドを検出（単語境界を意識）。
# npm i は "npm i" の後に空白を要求し install と区別。go は get/install のみ（build/test/run除外）。
# npm ci / yarn ci は pkg を取らない再現専用なので install/i 系から分離して allow に倒す:
#   "ci" 単独形は本検査の正規表現に含めない。
# grep の終了コードを 3値で判定: 0=マッチ→ask / 1=非マッチ→通す / 2以上=grep異常→安全側ask。
printf '%s' "$cmd" | grep -qiE '(^|[^a-z])(npm[[:space:]]+(install|i|add|update)|pnpm[[:space:]]+(add|install|i|update)|yarn[[:space:]]+(add|install|upgrade)|composer[[:space:]]+(require|install|update)|pip3?[[:space:]]+install|brew[[:space:]]+install|go[[:space:]]+(get|install))([[:space:]]|$)'
rc=$?
case "$rc" in
  0) ask "パッケージ導入コマンドです。承認前に、対象パッケージ/バージョンが (1)リリースから1ヶ月以上経過しているか (2)サプライチェーン侵害の報告がないか を WebSearch/WebFetch で確認し、結果をチャットで提示してから承認してください。" ;;
  1) : ;;  # 非マッチ → 通す
  *) ask "package-install-guard: パターン検査が異常終了しました(grep rc=$rc)。安全側で確認を求めます。" ;;
esac

exit 0
