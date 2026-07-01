#!/bin/bash
# PreToolUse(Edit/Write/MultiEdit) hook: 書込先がプロジェクト(git管理ルート)内か判定する。
#   - プロジェクト内 → 通す (allow)
#   - プロジェクト外 → ask (ユーザ承認を求める)
#   - 判定不能(cwd 不明・symlink 解決失敗・想定外入力) → ask
# settings.json の Edit/Write/MultiEdit allow が `/**` の全域許可になっているため、
# その allow を絞らない代わりに本 hook で「プロジェクト外への書込みは必ず人間に確認」を担保する。
# rm-project-scope-guard と対称設計(同じ resolve_project_root / 物理パス解決 / 内外判定)。
#
# allow 例外(以下は素通り):
#   1. $HOME/.claude/ 配下: Claude Code 自身の運用ディレクトリ (memory / docs / skills 出力等)
#   2. $TMPDIR / /tmp / /private/tmp 配下: AutoMode 中の一時ファイル・中間生成物
#   3. cwd が git 管理外の場合: cwd ツリー配下なら allow (試作ディレクトリでの作業を許容)
#
# 出力: hookSpecificOutput.permissionDecision に "ask" を返す。プロジェクト内なら何も返さず素通り。
# 異常時(JSON不正/jq不在/grep異常)は安全側 ask に倒す(fail-closed)。

. "$HOME/.claude/hooks/lib/log.sh"
. "$HOME/.claude/hooks/lib/path-resolve.sh"

input=$(cat)

fallback_ask() {  # $1=理由(固定文字列)
  hooks_log "write-project-scope-guard" "ask" "" "$1"
  printf '%s' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"ask","permissionDecisionReason":"write-project-scope-guard: '"$1"'"}}'
  exit 0
}

if ! command -v jq >/dev/null 2>&1 || ! printf '%s' '{}' | jq -e . >/dev/null 2>&1; then
  fallback_ask "jq が見つからない/正常動作しないため安全側で確認を求めます。"
fi

if ! printf '%s' "$input" | jq -e . >/dev/null 2>&1; then
  fallback_ask "hook入力の解析に失敗しました。安全側で確認を求めます。"
fi

# 入力構造の検証。tool_input.file_path が文字列であること(Edit/Write/MultiEdit いずれも file_path)。
if ! printf '%s' "$input" | jq -e '
      type == "object"
      and ((.tool_input | type) == "object")
      and ((.tool_input.file_path | type) == "string")
    ' >/dev/null 2>&1; then
  # file_path が無い MultiEdit のバリエーションや想定外スキーマ。安全側 ask。
  fallback_ask "hook入力の構造が想定と異なる(tool_input.file_pathが文字列でない)ため安全側で確認を求めます。"
fi

file_path=$(printf '%s' "$input" | jq -r '.tool_input.file_path' 2>/dev/null)
cwd=$(printf '%s' "$input" | jq -r '.cwd // ""' 2>/dev/null)

emit_ask() {  # $1=reason
  local out
  out=$(jq -cn --arg r "$1" \
    '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"ask",permissionDecisionReason:$r}}' 2>/dev/null)
  [ -z "$out" ] && fallback_ask "判定出力の生成に失敗したため安全側で確認を求めます。"
  hooks_log "write-project-scope-guard" "ask" "$file_path" "$1"
  printf '%s' "$out"
  exit 0
}

# 相対パスは cwd 必須。
case "$file_path" in
  /*) : ;;
  *)  [ -z "$cwd" ] && emit_ask "cwd不明で相対パスの書込先を解決できないため安全側で確認を求めます。" ;;
esac

phys=$(resolve_target_physical "$file_path" "$cwd")
[ -z "$phys" ] && emit_ask "書込先の実体パスを解決できない(symlink等)ため安全側で確認を求めます。"

# allow 例外1: Claude Code 自身の運用ディレクトリ ($HOME/.claude/) は素通り。
# 他リポ作業中(cwd=他プロジェクト or git非管理ディレクトリ)に Claude Code のメモリ・docs 等への
# 書込みが project_root 不明で ask 化すると、自身の CLAUDE.md が推奨するワークフローを自身の
# ガードが止める構造矛盾になる。機微情報(認証トークン等)は settings.json deny 側で別途遮断済み
# のため、ここで allow しても新たなセキュリティホールにはならない。
# 物理パス(symlink解決後)で判定するため、~/.claude が別ディレクトリへのシンボリックリンクでも
# 安全に判定できる(共通の物理実体に正規化される)。
claude_home_phys=$(cd "$HOME/.claude" 2>/dev/null && pwd -P 2>/dev/null || true)
if [ -n "$claude_home_phys" ]; then
  case "$phys" in
    "$claude_home_phys"|"$claude_home_phys"/*) exit 0 ;;
  esac
fi

# allow 例外2: $TMPDIR / /tmp 配下は素通り。AutoMode 中の一時ファイル・中間生成物・
# /visualize の中継ファイル等で頻繁に書込みが発生する。/tmp は本来書込んで問題ない領域で、
# 機微情報は settings.json deny の機微パターン(.env / *.pem 等)で別途遮断済み。
# macOS の $TMPDIR は /var/folders/... で、物理パスは /private/var/folders/... に解決される。
tmpdir_phys=""
if [ -n "${TMPDIR:-}" ]; then
  tmpdir_phys=$(cd "$TMPDIR" 2>/dev/null && pwd -P 2>/dev/null || true)
fi
tmp_phys=$(cd /tmp 2>/dev/null && pwd -P 2>/dev/null || true)
for allow_dir in "$tmpdir_phys" "$tmp_phys"; do
  [ -z "$allow_dir" ] && continue
  case "$phys" in
    "$allow_dir"|"$allow_dir"/*) exit 0 ;;
  esac
done

project_root=$(resolve_project_root)

# allow 例外3: project_root が特定できない場合(cwd が git管理外の試作ディレクトリ等)、
# cwd ツリー配下の書込みは allow に倒す。cwd は path-resolve の浅すぎ除外で守られないが、
# ユーザの「開いているディレクトリ内は自由」要件を尊重する。
# cwd 自体が空 or 解決不能なら ask にフォールバック。
if [ -z "$project_root" ] && [ -n "$cwd" ]; then
  cwd_phys=$(cd "$cwd" 2>/dev/null && pwd -P 2>/dev/null || true)
  # 浅すぎ cwd(/ や /Users 等) は cwd ツリーが広大になり危険なので、ここでも除外する。
  # $HOME 自体(例: /Users/a.kobayashi)もホーム全域 allow 化を避けるため除外する。
  home_phys=$(cd "$HOME" 2>/dev/null && pwd -P 2>/dev/null || true)
  case "$cwd_phys" in
    ''|/|/Users|/home|/var|/tmp|/private|/private/tmp|/opt|/Library|/System|/Applications|/Volumes)
      cwd_phys="" ;;
  esac
  if [ -n "$cwd_phys" ] && [ -n "$home_phys" ] && [ "$cwd_phys" = "$home_phys" ]; then
    cwd_phys=""
  fi
  if [ -n "$cwd_phys" ]; then
    case "$phys" in
      "$cwd_phys"|"$cwd_phys"/*) exit 0 ;;
    esac
  fi
fi

[ -z "$project_root" ] && emit_ask "git管理下のプロジェクトルートが特定できず、cwdツリー外への書込みのため安全側で確認を求めます。対象: $phys"

if ! is_inside_root "$phys" "$project_root"; then
  emit_ask "書込先がプロジェクト($project_root)の外です。意図した操作か確認してください。対象: $phys"
fi

# プロジェクト内 → 何も返さず素通り(allow)
exit 0
