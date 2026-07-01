#!/bin/bash
# PreToolUse(Bash) hook: 破壊的DB操作を環境別に判定する。
#   - prod接続(--env=production / APP_ENV=production) かつ 破壊系 → deny
#   - dev/test 接続(prod指定なし) の破壊系 → ask (ユーザに承認を求める)
#   - DROP / TRUNCATE は環境問わず deny (誤実行リスクが高すぎるため強ガード維持)
#
# 注: Laravel `--force` は「非対話プロンプトスキップ」フラグで prod接続の意味ではない。
# AutoMode 中の @tester が `migrate:fresh --env=testing --force` のような dev/test 非対話実行で
# is_prod=true 誤判定して deny になるのを避けるため、prod判定キーから除外する。
#
# docker exec 経由のSQLも文字列に含まれるためカバー。参照系SQLの誤検出は安全側に倒す。
# 異常時(JSON不正/grep異常)も安全側 deny。
#
# AutoMode 思想との整合: @implementer の migration / @tester の migrate:fresh --env=testing が
# 頻発するため、dev/test 接続では ask に倒し人間承認で進められるようにする。prod の事故防止
# (DROP/TRUNCATE/prod-flagged migrate破壊系) は強い deny を維持する。

. "$HOME/.claude/hooks/lib/log.sh"

input=$(cat)

if ! printf '%s' "$input" | jq -e . >/dev/null 2>&1; then
  hooks_log "db-destruction-guard" "deny" "" "hook入力の解析に失敗"
  printf '%s' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"db-destruction-guard: hook入力の解析に失敗しました。安全側で禁止します。手動で確認してください。"}}'
  exit 0
fi

cmd=$(printf '%s' "$input" | jq -r '.tool_input.command // ""' 2>/dev/null)

deny() {
  hooks_log "db-destruction-guard" "deny" "$cmd" "$1"
  printf '%s' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"'"$1"'"}}'
  exit 0
}

ask() {
  hooks_log "db-destruction-guard" "ask" "$cmd" "$1"
  printf '%s' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"ask","permissionDecisionReason":"'"$1"'"}}'
  exit 0
}

# prod接続の判定。--env=production または APP_ENV=production を含めば prod 扱い。
# (これらが含まれていない時は dev/test 接続として扱い、破壊系は ask に倒す)
# 左境界 `(^|[[:space:]]|;)` で単語先頭マッチに限定し、文字列中の偶発マッチを防ぐ。
is_prod=false
if printf '%s' "$cmd" | grep -qiE '(^|[[:space:]]|;)(--env=production|APP_ENV=production)([[:space:]]|$|;)'; then
  is_prod=true
fi

# grep終了コード3値判定: 0=マッチ / 1=非マッチ / 2+=異常
# 1a) DROP / TRUNCATE は環境問わず deny (誤実行リスクが極めて高い)
printf '%s' "$cmd" | grep -qiE 'DROP[[:space:]]+(DATABASE|TABLE|SCHEMA)|TRUNCATE[[:space:]]'
rc_drop=$?
case "$rc_drop" in
  0) deny "データ破壊的なDB操作(DROP/TRUNCATE)を検出したため禁止しました。必要なら手動で実行してください。" ;;
  1) : ;;
  *) deny "db-destruction-guard: パターン検査が異常終了しました(grep rc=$rc_drop)。安全側で禁止します。" ;;
esac

# 1b) Laravel migrate破壊系 / db:wipe は prod なら deny、dev/test なら ask
printf '%s' "$cmd" | grep -qiE 'migrate:(fresh|reset|rollback)|db:wipe'
rc_mig=$?
case "$rc_mig" in
  0)
    if [ "$is_prod" = "true" ]; then
      deny "prod環境(--env=production / APP_ENV=production)での破壊的DB操作(migrate:fresh等)を検出したため禁止しました。手動で慎重に実行してください。"
    else
      ask "破壊的DB操作(migrate:fresh / migrate:reset / migrate:rollback / db:wipe)を検出しました。dev/test環境前提なら承認してください。prod接続の可能性があれば取り消してください。"
    fi
    ;;
  1) : ;;
  *) deny "db-destruction-guard: migrate検査が異常終了しました(grep rc=$rc_mig)。安全側で禁止します。" ;;
esac

# SQLコメント除去(行ベース処理)。`--` から行末まで、`/* ... */` の複数行コメントを削る。
# 注: 旧実装 `sed 's/--[^\n]*//g'` は GNU/BSD いずれの sed でも `[^\n]` が改行をマッチさせる
#     ため複数SQL文を1行に潰してしまうバグがあった。awk で行単位処理に変える。
strip_sql_comments() {  # 標準入力 → コメント除去後を stdout
  awk '
    BEGIN { in_block = 0 }
    {
      line = $0
      out = ""
      i = 1
      while (i <= length(line)) {
        c = substr(line, i, 1)
        n = substr(line, i, 2)
        if (in_block) {
          if (n == "*/") { in_block = 0; i += 2; continue }
          i++; continue
        }
        if (n == "/*") { in_block = 1; i += 2; continue }
        if (n == "--") { break }   # 行コメント → 残り行を捨てる
        out = out c
        i++
      }
      print out
    }
  '
}

# 2) WHERE句なし DELETE FROM <table>(全行削除)。SQLコメントでWHEREを無効化する回避も防ぐため
#    コメント除去後に WHERE の有無を見る。prod接続時のみ deny、それ以外は ask に倒す。
printf '%s' "$cmd" | grep -qiE 'DELETE[[:space:]]+FROM[[:space:]]+[._`"'\''a-zA-Z0-9]+'
rc2=$?
case "$rc2" in
  0)
    stripped=$(printf '%s' "$cmd" | strip_sql_comments)
    printf '%s' "$stripped" | grep -qiE 'DELETE[[:space:]]+FROM[[:space:]]+[._`"'\''a-zA-Z0-9]+[[:space:]]+.*WHERE'
    rc3=$?
    case "$rc3" in
      0) : ;;  # WHERE あり → 部分削除として許可
      1)
        if [ "$is_prod" = "true" ]; then
          deny "prod環境でのWHERE句なしDELETE FROM(全行削除)を検出したため禁止しました。手動で慎重に実行してください。"
        else
          ask "WHERE句なしDELETE FROM(全行削除/コメントによるWHERE無効化を含む)を検出しました。dev/test環境前提なら承認してください。部分削除ならWHERE句を付けて再実行を推奨。"
        fi
        ;;
      *) deny "db-destruction-guard: DELETE検査が異常終了しました(grep rc=$rc3)。安全側で禁止します。" ;;
    esac
    ;;
  1) : ;;  # DELETE FROM なし → 対象外
  *) deny "db-destruction-guard: DELETE検査が異常終了しました(grep rc=$rc2)。安全側で禁止します。" ;;
esac

# 3) WHERE句なし UPDATE <table> SET ...(全行更新)。Laravel で `UPDATE users SET deleted_at=NOW()`
#    のような論理削除全行更新は DELETE 全行削除と同等の影響を持つため対称的に検出する。
#    AutoMode シナリオでは「全ユーザに status='active' 付与」等の正当な全行更新があるため、
#    prod接続時のみ deny、それ以外は ask に倒す。
printf '%s' "$cmd" | grep -qiE 'UPDATE[[:space:]]+[._`"'\''a-zA-Z0-9]+[[:space:]]+SET[[:space:]]'
rc4=$?
case "$rc4" in
  0)
    stripped_u=$(printf '%s' "$cmd" | strip_sql_comments)
    printf '%s' "$stripped_u" | grep -qiE 'UPDATE[[:space:]]+[._`"'\''a-zA-Z0-9]+[[:space:]]+SET[[:space:]]+.*WHERE'
    rc5=$?
    case "$rc5" in
      0) : ;;  # WHERE あり → 部分更新として許可
      1)
        if [ "$is_prod" = "true" ]; then
          deny "prod環境でのWHERE句なしUPDATE(全行更新)を検出したため禁止しました。手動で慎重に実行してください。"
        else
          ask "WHERE句なしUPDATE(全行更新/コメントによるWHERE無効化を含む)を検出しました。spec で明示された全行更新(backfill 等)なら承認してください。意図しない場合はWHERE句を付けて再実行を推奨。"
        fi
        ;;
      *) deny "db-destruction-guard: UPDATE検査が異常終了しました(grep rc=$rc5)。安全側で禁止します。" ;;
    esac
    ;;
  1) : ;;  # UPDATE 文なし → 対象外
  *) deny "db-destruction-guard: UPDATE検査が異常終了しました(grep rc=$rc4)。安全側で禁止します。" ;;
esac

exit 0
