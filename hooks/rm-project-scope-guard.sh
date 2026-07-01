#!/bin/bash
# PreToolUse(Bash) hook: 削除コマンドを危険度別に判定する。
#   (1) システム破壊級(rm -rf / ~ ~/* /* など、--no-preserve-root含む) → 無条件 deny
#   (2) find -delete(再帰一括削除) → deny(内外問わず・手動で)
#   (3) 再帰強制削除(rm -rf 系: r系+f系フラグ併用) → 削除対象が全てプロジェクト(git root)内なら ask、
#       1つでもプロジェクト外/パス不明(変数展開・コマンド置換等)/project_root不明なら deny
#   (4) 単純な rm file → git管理下プロジェクト内なら ask、外なら deny
#   削除コマンドを含まなければ素通り。異常時(JSON不正/grep異常)は安全側 deny。
# rm を settings の deny に入れず本 hook に判定を一任する(deny は内外/危険度判定ができないため)。

. "$HOME/.claude/hooks/lib/log.sh"
. "$HOME/.claude/hooks/lib/path-resolve.sh"

input=$(cat)

# jq非依存の最終フォールバック deny。理由は固定文字列なのでエスケープ不要(JSONを壊さない)。
# 本hookの全判定出力は jq に依存するため、jq不在・異常時にこれで安全側(deny)へ倒し fail-open を防ぐ。
fallback_deny() {  # $1=理由(英数字想定。" や \ を含めないこと)
  hooks_log "rm-project-scope-guard" "deny" "${cmd:-}" "$1"
  printf '%s' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"rm-project-scope-guard: '"$1"'"}}'
  exit 0
}

# jq が無い/壊れている環境では全判定が空出力=fail-openに倒れるため、最初に存在と健全性を確認する。
if ! command -v jq >/dev/null 2>&1 || ! printf '%s' '{}' | jq -e . >/dev/null 2>&1; then
  fallback_deny "jq が見つからない/正常動作しないため安全側で禁止します。手動で確認してください。"
fi

if ! printf '%s' "$input" | jq -e . >/dev/null 2>&1; then
  fallback_deny "hook入力の解析に失敗しました。安全側で禁止します。手動で確認してください。"
fi

# 入力の構造を検証する。jq -e . はトップレベルが配列(例 [1,2,3])や文字列スカラ(例 "rm -rf /")でも
# valid として通すが、それらでは .tool_input.command が取れず空=非削除扱いで素通り(fail-open)になる。
# 正常な hook 入力は必ずトップレベルがオブジェクトで、command は文字列か不在。それ以外は異常 → deny。
if ! printf '%s' "$input" | jq -e '
      type == "object"
      and ((.tool_input | type) == "object" or has("tool_input") == false)
      and ((.tool_input.command | type) as $t | $t == "string" or $t == "null")
    ' >/dev/null 2>&1; then
  fallback_deny "hook入力の構造が想定と異なる(tool_input.commandが文字列でない)ため安全側で禁止します。手動で確認してください。"
fi

cmd=$(printf '%s' "$input" | jq -r '.tool_input.command // ""' 2>/dev/null)
cwd=$(printf '%s' "$input" | jq -r '.cwd // ""' 2>/dev/null)

# 判定結果のJSONを出力する。理由文字列は jq で安全にエスケープする
# (パスに " や \ を含むと素朴な文字列連結ではJSONが壊れ、hook出力無効化=fail-openに倒れるため)。
# jq が空出力(異常)を返した場合は fallback_deny で安全側(deny)へ倒す(fail-open防止の二段構え)。
emit() {  # $1=decision(deny/ask), $2=reason
  local out
  out=$(jq -cn --arg d "$1" --arg r "$2" \
    '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:$d,permissionDecisionReason:$r}}' 2>/dev/null)
  [ -z "$out" ] && fallback_deny "判定出力の生成に失敗したため安全側で禁止します。手動で確認してください。"
  hooks_log "rm-project-scope-guard" "$1" "$cmd" "$2"
  printf '%s' "$out"
  exit 0
}

deny() { emit deny "$1"; }
ask()  { emit ask  "$1"; }

# grep 検査ヘルパ: マッチ=0 / 非マッチ=1 を返す。grep異常(2+)はその場で安全側 deny。
match() {  # $1=pattern, $2=エラー時メッセージ
  printf '%s' "$cmd" | grep -qiE "$1"
  local rc=$?
  case "$rc" in
    0) return 0 ;;
    1) return 1 ;;
    *) deny "rm-project-scope-guard: $2(grep rc=$rc)。安全側で禁止します。" ;;
  esac
}

# rm の削除対象を抽出し、全てがプロジェクト内(実体パス)に収まるか判定して ask/deny で exit する。
# (3)再帰強制削除と(4)単純rmの両方から呼ぶ共通ロジック(DRY)。$1=判定種別の説明(メッセージ用)。
# 危険要素(変数展開/コマンド置換/複文/~/glob/.. /クォート)を含む、対象が解決不能、対象が0個、
# 1つでも外 → deny。全て内 → ask。グローバル $cmd / $cwd / $project_root を参照する。
decide_by_targets() {  # $1=種別ラベル(例: "再帰強制削除(rm -rf 系)")
  local kind="$1"
  # 対象を確定できない危険要素を含むなら deny
  #   $・` ・$( : 変数展開/コマンド置換  /  ; && || | : 複文  /  ~ : ホーム展開  /  * ? [ : glob
  #   .. : 親ディレクトリ脱出  /  ' " : クォート(語分割で対象を正しく特定できない)
  #   \ : バックスラッシュエスケープ。`rm -rf \/etc` のように hook は相対パス扱い(内)で
  #       解決するのにシェルは \ を除去して絶対パス(外)を削除する parser differential を防ぐ。
  #   < > : リダイレクト。`rm > out.txt foo.txt` のように記号と後続ファイル名が対象トークンに
  #       紛れ、削除対象を正しく特定できなくなる(記号自体は削除対象ではない)ため deny に倒す。
  if match "[\\\\\$\`<>]|\$\(|;|&&|\|\||[|]|~|[*?[]|\.\.|[\"']" "${kind}の対象パス解析(危険要素検出)が異常終了"; then
    deny "${kind}に変数展開・glob・複文・親ディレクトリ参照(..)・クォート・バックスラッシュ・リダイレクト等が含まれ、削除対象を特定できないため禁止しました。対象を確定して手動で実行してください。"
  fi

  # 対象トークン(rm とフラグ以外)を抽出し、全てがプロジェクト内(実体パス)に収まるか検査。
  # rm_only は「最初の rm 以降」を取り出す(前置 sudo/nice/FOO=bar/パス接頭辞は剥がす)。
  #   重要: 貪欲一致で「最後の rm 以降」を取ると、削除対象に rm/.../rm という名前のパスを
  #   1つ挟むだけで前方の対象(外部パス)が解析から脱落し、内外判定をすり抜けて ask に化ける
  #   (例: `rm -rf /外部 /tmp/rm 内部` が「内部」しか見ず ask)。これを防ぐため最短(最初のrm起点)で取る。
  #   実装: 最初の rm 境界(行頭 or 非英字の直後の RM/rm + 空白)の直前に改行を打ち(置換は最初の1回のみ。
  #   /g を付けない)、最終行(=最初の rm 以降)を取り出して先頭 RM を小文字 rm に正規化する。
  #   [Rr][Mm] で大文字 RM(macOSのcase-insensitive FSで実削除されうる)も拾い後段の rm 比較に乗せる。
  local rm_only targets_ok target_count seen_rm after_ddash tok abs phys
  rm_only=$(printf '%s' "$cmd" \
    | sed -E 's/(^|[^a-zA-Z])([Rr][Mm][[:space:]])/\1\'$'\n''\2/' \
    | sed -n '$p' \
    | sed -E 's/^[Rr][Mm]([[:space:]])/rm\1/')
  targets_ok=true; target_count=0; seen_rm=false; after_ddash=false
  set -f   # pathname展開(glob)を無効化。未クォート $rm_only 走査での意図せぬ再展開を防ぐ
  for tok in $rm_only; do
    if [ "$seen_rm" = false ]; then
      [ "$tok" = "rm" ] && seen_rm=true
      continue
    fi
    # -- 以降は全て対象(フラグ扱いしない)。それ以前のハイフン始まりはフラグとしてスキップ
    if [ "$after_ddash" = false ]; then
      case "$tok" in
        --) after_ddash=true; continue ;;
        -*) continue ;;
      esac
    fi
    target_count=$((target_count + 1))
    # 相対パスは cwd 必須。cwd 空なら基準不明 → 安全側 deny
    case "$tok" in
      /*) : ;;
      *)  [ -z "$cwd" ] && { set +f; deny "cwd不明で相対パスの削除対象を解決できないため禁止しました。手動で実行してください。"; } ;;
    esac
    # 物理パスへ解決(symlinkを実体まで辿る)。解決不能なら実体特定できず安全側 deny
    phys=$(resolve_target_physical "$tok" "$cwd")
    if [ -z "$phys" ]; then
      set +f
      deny "${kind}の対象パスを実体まで解決できない(symlink等)ため禁止しました。手動で確認してください。"
    fi
    if ! is_inside_root "$phys" "$project_root"; then
      targets_ok=false
      break
    fi
  done
  set +f

  if [ "$target_count" -eq 0 ]; then
    deny "${kind}の削除対象を特定できなかったため禁止しました。手動で実行してください。"
  fi
  if [ "$targets_ok" = true ]; then
    # 構造的限界(TOCTOU): 本 hook の判定時点と実際の rm 実行時点の間に symlink のリンク先や
    # 中間ディレクトリが外部へ差し替えられると、内判定(ask)後に外部を削除されうる。外部 hook
    # による静的解析の限界であり hook 単体では塞げない。ask はあくまで最終承認をユーザに委ねる
    # 前提の通知であり、自動承認(全許可)運用では symlink を含む対象に注意すること。
    ask "プロジェクト($project_root)内を対象とする${kind}です。削除対象を確認してください。"
  fi
  deny "${kind}の対象にプロジェクト外のパス(symlink先含む)が含まれるため禁止しました。誤削除リスクが高いため手動で実行してください。"
}

# --- 削除コマンドかどうか（rm か find -delete）。含まなければ素通り ---
# 【汎用スキップ方式】rm の前置コマンドを allowlist 列挙すると非網羅で、列挙漏れの前置
# (doas/nice/gtimeout/FOO=bar 等)経由の rm を取りこぼし fail-open(危険な削除が素通り)する。
# そこで「rm という語がコマンド語の位置に出現するか」だけを境界付きで近似判定する。
#   左境界 (^|[^a-zA-Z0-9_])      : 語頭。perm/charm/warm/alarm/arm-/firmware 等の語中rmを除外。
#   (\\)?                         : \rm (alias回避バイパス)を許容。grep -E では \\ が1個の \。
#   ([./[:alnum:]_-]*/)?          : /bin/ ./ /usr/bin/ 等のパス接頭辞(末尾/必須)を許容。
#   rm                            : 本体。match()=grep -i なので RM/Rm も拾う(macOSのcase-insensitive FS対策)。
#   ([^a-zA-Z0-9_./-]|$)          : 右境界。rmdir/rm.txt/rm-foo/rm_x を除外しつつ rm;/rm&/rm|/空白/行末を許容。
# 近似は常に fail-closed: 引数値中の bare rm(grep -r rm src/ 等)も is_rm=true になるが、それらは
# 後段で ask/deny になるだけで危険な素通りにはならない(誤検知は許容・fail-openは回避という方針)。
# ※ シングルクォート維持(ダブルクォートにすると \\ が壊れる)。
is_rm=false; is_find_delete=false
match '(^|[^a-zA-Z0-9_])(\\)?([./[:alnum:]_-]*/)?rm([^a-zA-Z0-9_./-]|$)' "rm検査が異常終了" && is_rm=true
$is_rm || { match '(^|[^a-zA-Z])find([^a-zA-Z].*)?[[:space:]]-delete([[:space:]]|$)' "find検査が異常終了" && is_find_delete=true; }
if [ "$is_rm" = false ] && [ "$is_find_delete" = false ]; then
  exit 0
fi

# --- (1) システム破壊級: 無条件 deny（プロジェクト内外を問わず最優先） ---
# rm -rf に続く対象が / ・~ ・~/* ・/* ・* 単独 ・. ・.. や、--no-preserve-root を含むもの。
# 末尾区切りに # を含めることでシェルコメント(rm -rf /# comment)による判定回避を防ぐ。
if [ "$is_rm" = true ]; then
  if match '(^|[^a-zA-Z])rm[[:space:]].*(--no-preserve-root)' "システム破壊級検査が異常終了" \
     || match '(^|[^a-zA-Z])rm[[:space:]]+(-[a-zA-Z]*[[:space:]]+)*(-{0,2}[a-zA-Z]*[[:space:]]+)*(/|~|/\*|~/\*|\*|\.|\.\.)([[:space:]]|;|#|$)' "システム破壊級検査が異常終了"; then
    deny "システム破壊級の削除(rm -rf / ~ /* 等)を検出したため禁止しました。絶対に自動実行しません。必要なら手動で慎重に実行してください。"
  fi
  # システムクリティカルなトップレベルディレクトリは後段の内外判定に頼らず無条件 deny(多層防御)。
  # 注意: /Users /Volumes /private 等はプロジェクトがその配下に存在し得るため含めない
  #       (それらは内外判定に委ねる)。ここでは OS 本体に属するディレクトリのみを対象とする。
  #
  # 2グループに分ける(配下に正当な領域を持つか否かで末尾区切りを変える):
  #  (A) 配下にプロジェクト/作業領域が存在しない純粋なOSディレクトリ
  #      → ディレクトリ自身も配下の深いパス(/etc/hosts 等)も全て deny。末尾区切りに / を含める。
  #  (B) var/opt/Library: 配下に $TMPDIR(/var/folders)・/opt/homebrew・~/Library 等の
  #      正当な作業領域が存在しうる → ディレクトリ"自身"の削除のみ deny し、配下の深いパスは
  #      内外判定に委ねる。末尾区切りから / を外す(末尾スラッシュ /var/ は再帰削除指定なので捕捉)。
  if match '(^|[^a-zA-Z])rm[[:space:]].*"?/(etc|usr|bin|sbin|lib|lib64|boot|root|dev|proc|sys|System|Applications)([[:space:]/";#]|$)' "システムディレクトリ検査が異常終了" \
     || match '(^|[^a-zA-Z])rm[[:space:]].*"?/(var|opt|Library)(/?)([[:space:]";#]|$)' "システムディレクトリ検査が異常終了"; then
    deny "システムクリティカルなディレクトリ(/etc, /usr, /System 等)への削除を検出したため禁止しました。絶対に自動実行しません。必要なら手動で慎重に実行してください。"
  fi
fi

# --- find -delete: deny（内外問わず手動で。パス特定が困難で危険なため緩和しない） ---
if [ "$is_find_delete" = true ]; then
  deny "find -delete(再帰的な一括削除)を検出したため禁止しました。誤削除リスクが高いため手動で実行してください。"
fi

# プロジェクトルートを取得（物理パス。以降の内外判定で共用）
project_root=$(resolve_project_root)

# project_root が / と判定された場合、配下判定が全パス一致になり危険なため一律 deny。
if [ "$project_root" = "/" ]; then
  deny "プロジェクトルートが / と判定されたため、安全のため削除を禁止しました。手動で実行してください。"
fi

# --- (3) 再帰強制削除(rm -rf 系): 削除対象が全てプロジェクト内なら ask、それ以外は deny ---
# rm に r系フラグ(r/R/recursive)と f系フラグ(f/force)の両方が付いているか。表記ゆれ(-rf/-fr/-r -f/--recursive --force)に対応。
# 重要: フラグ検出は「rm 直後〜最初の非フラグトークン (先頭が - でない引数) まで」の範囲に限定する。
# 従来の `.*(-[a-zA-Z]*[rR]|--recursive)` は貪欲マッチにより、コマンド末尾のファイル名
# (例: rm -f /tmp/tmp-prompt-abc.txt) の `-p...r...` を「-[a-zA-Z]*r」誤マッチさせ、
# `rm -f` のみでも has_r=true になる誤検出を招いていた。
# rm_flags_only は「rm と、その直後に続くフラグトークン列 (先頭 - のもの)」だけを抽出。
if [ "$is_rm" = true ]; then
  has_r=false; has_f=false
  # awk でトークン分解し、rm 以降の先頭 '-' 付きトークン (フラグ) のみを結合する。
  # rm 自体は除外。ファイル引数 (先頭が - でないトークン) 出現時点で停止。
  rm_flags_only=$(printf '%s' "$cmd" | awk '{
    for (i = 1; i <= NF; i++) {
      if (started) {
        if ($i ~ /^-/) { out = out " " $i } else { break }
      } else if ($i == "rm" || $i ~ /\/rm$/) { started = 1 }
    }
    print out
  }' 2>/dev/null)
  printf '%s' "$rm_flags_only" | grep -qE '(^| )(-[a-zA-Z]*[rR]|--recursive)( |$)' && has_r=true
  printf '%s' "$rm_flags_only" | grep -qE '(^| )(-[a-zA-Z]*f|--force)( |$)' && has_f=true
  if [ "$has_r" = true ] && [ "$has_f" = true ]; then
    # project_root が取れない場合は内外判定不能 → deny（安全側）
    [ -z "$project_root" ] && deny "再帰強制削除(rm -rf 系)を検出しましたが、git管理下のプロジェクト外(またはcwd不明)のため禁止しました。手動で実行してください。"
    # 削除対象を物理解決し、全てプロジェクト内なら ask / 外・不明なら deny（共通ロジック）
    decide_by_targets "再帰強制削除(rm -rf 系)"
  fi
fi

# --- (4) 単純な rm file: 削除対象が全てプロジェクト内なら ask、外/不明なら deny ---
# 注意: (3)を通過していない単純 rm もここに来る。project_root の有無だけで ask すると
#       rm /etc/hosts のような外部削除を「プロジェクト内」と誤認するため、(3)と同じく
#       対象パスを実体解決して内外判定する。
if [ -z "$project_root" ]; then
  # git 管理下でない（または cwd 不明）＝プロジェクト外とみなして禁止
  deny "git管理下のプロジェクト外(またはcwd不明)での削除は禁止です。手動で実行してください。"
fi
decide_by_targets "ファイル削除(rm)"
