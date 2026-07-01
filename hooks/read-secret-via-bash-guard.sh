#!/bin/bash
# PreToolUse(Bash) hook: Read tool に対する deny を Bash 経由の閲覧系コマンドで
# バイパスする経路を塞ぐ。settings.json の Read(**/.env) 等の deny は Read tool 向けであり、
# `cat ./app/.env` のような Bash 経由の読み取りは別途検査が必要。
#
# 検査対象コマンド(閲覧/抽出系を網羅):
#   cat / head / tail / tac / less / more / view / nl
#   grep / awk / sed / rg / bat / cut         (テキスト抽出系: stdout に秘密が流出)
#   od / xxd / hexdump / strings / file       (バイナリ閲覧系)
#
# 対象機密パス: settings.json の Read deny と同じパターン
#   .env系(.local/.production/.staging/.development/.test 等の実体ファイル)
#   *.pem / *.key / id_rsa / id_ed25519 / .ssh/** / credentials / credentials.json
#   secrets/** / *.token / .npmrc / .git-credentials / .netrc
#   *client_secret* / *service-account*.json / *adminsdk*.json
#
# 検査対象外(allow):
#   .env.example / .env.sample / .env.dist / .env.template
#   これらは settings.json で ask 領域として明示されたテンプレートファイルで、
#   AutoMode の初期セットアップ手順(README/docker-compose参照)で頻繁に閲覧される。
#
# 境界クラスは引用符(" '), プロセス置換 ), <, コマンド置換のバッククォートも含めて
# `cat "./app/.env"` 等の引用付き呼出しがバイパスしないようにする。
#
# 異常時(JSON不正/grep異常)は安全側 ask。

. "$HOME/.claude/hooks/lib/log.sh"

input=$(cat)

if ! printf '%s' "$input" | jq -e . >/dev/null 2>&1; then
  hooks_log "read-secret-via-bash-guard" "ask" "" "hook入力の解析に失敗"
  printf '%s' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"ask","permissionDecisionReason":"read-secret-via-bash-guard: hook入力の解析に失敗しました。安全側で確認を求めます。"}}'
  exit 0
fi

cmd=$(printf '%s' "$input" | jq -r '.tool_input.command // ""' 2>/dev/null)

deny() {
  hooks_log "read-secret-via-bash-guard" "deny" "$cmd" "$1"
  printf '%s' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"'"$1"'"}}'
  exit 0
}

# 1) 閲覧系コマンドが含まれるか先行チェック(高速 short-circuit)
# 単語境界で閲覧/抽出系コマンドを検出。終了境界に引用符・括弧・バッククォートも含め
# `cat "./..." | grep "..."` のような引用付き形式でも検出できるようにする。
printf '%s' "$cmd" | grep -qiE '(^|[^a-zA-Z0-9_])(cat|head|tail|tac|less|more|view|nl|grep|awk|sed|rg|bat|cut|od|xxd|hexdump|strings|file)([[:space:]]|$|"|'\''|`)'
rc=$?
case "$rc" in
  0) : ;;  # 閲覧系コマンドあり → 次の機密パス検査へ
  1) exit 0 ;;  # 閲覧系コマンドなし → 素通り
  *) deny "read-secret-via-bash-guard: 閲覧系コマンド検査が異常終了しました(grep rc=$rc)。安全側で禁止します。" ;;
esac

# 2) コマンド引数中に機密パスパターンが含まれるか検査
# 境界クラスに `"` `'` `)` `<` `\`` を追加し、引用符・プロセス置換・コマンド置換でのバイパスを塞ぐ。
# 先頭境界には空白を追加し、カレント直下ドットファイル(`cat .npmrc` 等)も検出。
#
# .env系: .env.example/.sample/.dist/.template (テンプレート系) は明示的に検出対象外。
# 実体ファイルは .env / .env.(local|production|prod|prd|staging|stg|development|dev|test)
# および多段サフィックス .env.(env名).local まで deny する(settings.json deny の **/.env.*.local と一致)。

# 境界定義(grep -E 互換、シェル変数で共通化して同期漏れを防ぐ):
#   LB (先頭境界) = 行頭 / 空白 / / / " / ' / ` / < / ( のいずれか
#   RB (末尾境界) = 行末 / 空白 / ; / & / | / " / ' / ` / ) / < / / のいずれか
LB='(^|[[:space:]]|/|"|'\''|`|<|\()'
RB='([[:space:]]|$|;|&|\||"|'\''|`|\)|<|/)'

# .env系の実体ファイル(テンプレートは除外)。多段 .env.<env>.local もカバー。
env_real="${LB}\.env(\.(local|production|prod|prd|staging|stg|development|dev|test)(\.local)?)?${RB}"

# その他機密パス。各パターンは LB / RB を共通化し、credentials / secrets / も
# カレント直下(LB境界)に拡張(他パターンと対称化)。
# service-account / adminsdk は中間ワイルドカード対応で settings.json glob(**/*service-account*.json) と整合。
other_secrets="\.pem${RB}|\.key${RB}|${LB}id_(rsa|ed25519)${RB}|/\.ssh/|${LB}credentials(\.json)?${RB}|${LB}secrets/|\.token${RB}|${LB}\.npmrc${RB}|${LB}\.git-credentials${RB}|${LB}\.netrc${RB}|client_secret|service-account[^[:space:]\"'\''\`)<|;&]*\.json|adminsdk[^[:space:]\"'\''\`)<|;&]*\.json"

printf '%s' "$cmd" | grep -qiE "$env_real|$other_secrets"
rc2=$?
case "$rc2" in
  0) deny "Bash経由での機密ファイル閲覧パターン(cat/head/tail/grep/awk/sed等で .env / *.pem / credentials / secrets/ 等を参照)を検出したため禁止しました。settings.json の Read deny と整合性を保つため、これらは Bash 経由でも閲覧できません。本当に必要なら手動で実行してください。" ;;
  1) : ;;  # 機密パスなし → 通す
  *) deny "read-secret-via-bash-guard: 機密パス検査が異常終了しました(grep rc=$rc2)。安全側で禁止します。" ;;
esac

exit 0
