#!/bin/bash
# PreToolUse(Bash) hook: curl|sh / wget|bash / bash <(curl ...) などのリモートコード
# 取得→即実行パターンを deny する。lockfile を持つパッケージマネージャ経由のインス
# トールに誘導するため deny 固定。
# 異常時(JSON不正/grep異常)は安全側 ask(既存ガードと同じフェイルセーフ方針)。
#
# カバー範囲(canonical real-world install pattern を網羅):
#   1. curl|sh         : curl ... | sh / wget ... | bash 等
#                        中間 pipe (tee/sudo 等)も含むが、`;` `&` `&&` `||` `#` で
#                        区切られた別コマンド・pipe target が shell 以外(jq / python -m
#                        json.tool / node -e 等)の場合は false-positive 回避のため検査対象外
#   2. bash <(curl)    : bash <(curl ...) / sh <(wget ...) のプロセス置換実行
#   3. bash -c "$(...)": Homebrew "/bin/bash -c \"$(curl ...)\"" / oh-my-zsh "sh -c \"$(curl ...)\""
#                        / python3 -c "$(curl ...)" / pwsh -c "$(curl ...)" の -c フラグ形式
#   4. eval/source/.   : eval "$(curl ...)" / source <(curl ...) / . <(curl ...)
#   5. interpreter経由 : python/perl/ruby/node/pwsh/lua/php の <(curl) / -c $(curl) 形式
#   6. 行継続バイパス  : `curl ... \<newline>| sh` を1行に正規化してから検査
# 既知の out-of-scope(本ガードでは検出しない):
#   - 二段階(curl -o /tmp/x && sh /tmp/x): 表面に curl|sh の直接共起が無いため。
#     rm/db ガードと組み合わせた多層防御に委ねる。
#   - base64 デコード→sh: 表面コマンドに curl が無いため対象外。
#   - 絶対パス /usr/bin/curl 経由 / command/exec ビルトイン経由 / -o pipefail 等の bare
#     フラグ引数を持つ bash -c: regex 複雑化を避けるため未対応。real-world 発生頻度 vs
#     保守性のトレードオフで out-of-scope 化。
#   - CRLF 行継続 / heredoc 経由: 同上、low frequency のため未対応。
#   - php -r / ruby -e / perl -e / node -e 経由(-c フラグでない言語固有 eval フラグ):
#     real-world 頻度低のため out-of-scope。-c フラグはカバー済。
#   - BSD fetch(1): `git fetch | bash` 等の日常コマンドへの false-positive 回避を優先し、
#     裸の fetch キーワードは検査しない。curl/wget のみカバー(攻撃面の大半をカバー)。

. "$HOME/.claude/hooks/lib/log.sh"

input=$(cat)

if ! printf '%s' "$input" | jq -e . >/dev/null 2>&1; then
  hooks_log "curl-pipe-shell-guard" "ask" "" "hook入力の解析に失敗"
  printf '%s' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"ask","permissionDecisionReason":"curl-pipe-shell-guard: hook入力の解析に失敗しました。安全側で確認を求めます。"}}'
  exit 0
fi

cmd=$(printf '%s' "$input" | jq -r '.tool_input.command // ""' 2>/dev/null)

# 行継続(backslash + newline)を空白1つに正規化してから regex に掛ける。
# これにより `curl ... \<改行> | sh` 等のコピペバイパスを潰す。
normalized=$(printf '%s' "$cmd" | awk 'BEGIN{ORS=""} {gsub(/\\$/," "); print $0 " "}')

deny() {
  # 注: reason 文字列は固定リテラルのみ($cmd を埋め込まない)。
  # ユーザ入力を含めると JSON injection 余地が生まれるため意図的に避ける。
  hooks_log "curl-pipe-shell-guard" "deny" "$cmd" "$1"
  printf '%s' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"'"$1"'"}}'
  exit 0
}
ask() {
  hooks_log "curl-pipe-shell-guard" "ask" "$cmd" "$1"
  printf '%s' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"ask","permissionDecisionReason":"'"$1"'"}}'
  exit 0
}

DENY_MSG="curl|sh 系のリモートコード取得→即実行パターンです。lockfileを持つパッケージマネージャ(brew/apt/npm/composer 等)経由でインストールしてください。どうしても必要な場合はユーザが手動実行してください。"

# パターン1: 直接 pipe (curl|sh / curl|bash / curl|python など) — 中間 pipe (tee/sudo 等)も含む
# パターン2: プロセス置換実行 (bash <(curl ...) / sh <(wget ...) / python <(curl ...) など)
# パターン3: コマンド置換実行 (bash -c "$(curl ...)" / sh -c "$(wget ...)" - Homebrew/oh-my-zsh canonical)
# パターン4: eval / source / dot-source 経由 (eval "$(curl ...)" / source <(curl ...) / . <(curl ...))
# パターン5: interpreter (python/perl/ruby/node/pwsh/lua/php) の -c $(curl ...) 形式
printf '%s' "$normalized" | grep -qiE \
'\b(curl|wget)[[:space:]][^|;&#]*\|[^;&#]*\b(ba|z|k|da)?sh\b|\b(ba|z|k|da)?sh[[:space:]]+(-[^[:space:]]+[[:space:]]+)*<\([[:space:]]*(curl|wget)\b|\b(python3?|perl|ruby|node|pwsh|lua|php)[[:space:]]+(-[^[:space:]]+[[:space:]]+)*<\([[:space:]]*(curl|wget)\b|\b(ba|z|k|da)?sh[[:space:]]+(-[^[:space:]]+[[:space:]]+)*-c[[:space:]]+["'\'']?[^"'\'']*\$\([[:space:]]*(curl|wget)\b|\b(python3?|perl|ruby|node|pwsh|lua|php)[[:space:]]+(-[^[:space:]]+[[:space:]]+)*-c[[:space:]]+["'\'']?[^"'\'']*\$\([[:space:]]*(curl|wget)\b|\b(eval|source|\.)[[:space:]]+["'\'']?\$\([[:space:]]*(curl|wget)\b|\b(eval|source|\.)[[:space:]]+<\([[:space:]]*(curl|wget)\b'
rc=$?
case "$rc" in
  0) deny "$DENY_MSG" ;;
  1) : ;;  # 非マッチ → 通す
  *) ask "curl-pipe-shell-guard: パターン検査が異常終了しました(grep rc=$rc)。安全側で確認を求めます。" ;;
esac

exit 0
