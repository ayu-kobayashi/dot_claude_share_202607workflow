#!/bin/bash
# PreToolUse(Bash) hook: gh api 経由の書き込み系操作を ask に倒す。
# `git push` を hard_deny で「リモートへの反映は人間」と宣言しているのに、
# gh api 経由ならブランチ削除・branch protection 解除・PR 一括 close 等が無検査で通る
# 設計の非対称を埋める。
#
# 検出対象(ask):
#   - gh api -X (POST|PUT|PATCH|DELETE) ...    : 明示 mutation メソッド
#   - gh api --method (POST|PUT|PATCH|DELETE) ... : 同上
#   - gh api graphql ... mutation ...          : GraphQL mutation (`mutation {` / `mutation(` 形式)
#   - gh api <REST endpoint> -f|-F key=value ... : graphql 以外で field 指定あり → REST POST 扱い
#
# 検査対象外(allow):
#   - gh api -X GET ... (明示 GET)
#   - gh api /endpoint ... (デフォルトGET、引数なし)
#   - gh api graphql -f query='query ...' (mutation キーワードなしの GraphQL query)
#     → securityVulnerabilities 引き等の正規 read-only クエリは AutoMode で頻発するため素通し
#
# 異常時(JSON不正/grep異常)は安全側 ask。

. "$HOME/.claude/hooks/lib/log.sh"

input=$(cat)

if ! printf '%s' "$input" | jq -e . >/dev/null 2>&1; then
  hooks_log "gh-api-write-guard" "ask" "" "hook入力の解析に失敗"
  printf '%s' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"ask","permissionDecisionReason":"gh-api-write-guard: hook入力の解析に失敗しました。安全側で確認を求めます。"}}'
  exit 0
fi

cmd=$(printf '%s' "$input" | jq -r '.tool_input.command // ""' 2>/dev/null)

ask() {
  hooks_log "gh-api-write-guard" "ask" "$cmd" "$1"
  printf '%s' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"ask","permissionDecisionReason":"'"$1"'"}}'
  exit 0
}

# `gh api` が含まれていなければ素通り
printf '%s' "$cmd" | grep -qiE '(^|[^a-z])gh[[:space:]]+api([[:space:]]|$)'
rc=$?
case "$rc" in
  0) : ;;  # gh api あり → 次の検査へ
  1) exit 0 ;;  # gh api なし → 素通り
  *) ask "gh-api-write-guard: gh api 検査が異常終了しました(grep rc=$rc)。安全側で確認を求めます。" ;;
esac

# まず graphql 経由かどうかで判定ロジックを分岐する。
# graphql の場合: mutation キーワード(mutation {} / mutation() / mutation foo) があれば ask、なければ allow。
#   `-f query='query ...'` のような read-only クエリは素通し (AutoMode の脆弱性チェック等で頻発)。
# graphql 以外の場合: -X/--method の (POST|PUT|PATCH|DELETE) または -f/-F の field 指定で ask。
is_graphql=false
if printf '%s' "$cmd" | grep -qiE '(^|[^a-z])gh[[:space:]]+api[[:space:]]+graphql([[:space:]]|$)'; then
  is_graphql=true
fi

if [ "$is_graphql" = "true" ]; then
  # graphql の場合: mutation キーワード検出のみで ask。
  # 真の GraphQL mutation は構文上以下のいずれか:
  #   - `mutation { ... }`              (匿名 mutation、{ または ( で開始)
  #   - `mutation(...) { ... }`         (variables 付き匿名 mutation)
  #   - `mutation NameXxx { ... }`      (named mutation、識別子の直後に空白を挟んで { または ()
  #   - `mutation NameXxx(...) { ... }` (named mutation、識別子の直後に ()
  # 自然文 `# describes mutation behavior` のような GraphQL コメント・引数のない名前付きキーワード
  # 単独出現を誤検出しないよう、識別子の直後に `{` または `(` が来ることを強制する。
  printf '%s' "$cmd" | grep -qiE 'mutation[[:space:]]*[{(]|mutation[[:space:]]+[a-zA-Z][a-zA-Z0-9_]*[[:space:]]*[({]'
  rc2=$?
  case "$rc2" in
    0) ask "gh api graphql の mutation 操作を検出しました。GitHub への変更はリモートへの反映と同等なので、ユーザ承認の上で実行してください。" ;;
    1) : ;;  # mutation なし → read-only クエリとして素通り
    *) ask "gh-api-write-guard: graphql mutation 検査が異常終了しました(grep rc=$rc2)。安全側で確認を求めます。" ;;
  esac
else
  # graphql 以外の REST API: 書込メソッド検出
  printf '%s' "$cmd" | grep -qiE '(-X|--method)[[:space:]]+(POST|PUT|PATCH|DELETE)|[[:space:]]-[fF][[:space:]]'
  rc2=$?
  case "$rc2" in
    0) ask "gh api 経由の書込系操作(POST/PUT/PATCH/DELETE / -f / -F)を検出しました。GitHub への変更(ブランチ削除・PR操作・collaborator変更等)はリモートへの反映と同等なので、ユーザ承認の上で実行してください。" ;;
    1) : ;;  # 書込パターンなし → 素通り (GET系として扱う)
    *) ask "gh-api-write-guard: メソッド検査が異常終了しました(grep rc=$rc2)。安全側で確認を求めます。" ;;
  esac
fi

exit 0
