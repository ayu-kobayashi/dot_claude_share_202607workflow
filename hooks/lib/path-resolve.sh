#!/bin/bash
# hooks 共通: プロジェクトルート解決 / 物理パス解決 / 内外判定。
# rm-project-scope-guard と write-project-scope-guard で共有する。
#
# 設計方針:
#  - **安全境界の一元管理**: 浅すぎルート除外リスト・symlink解決・未存在パス処理を1箇所に
#    集約することで、片方の hook だけ強化して非対称化(片側だけ攻撃面が残る)を防ぐ。
#  - **呼び出し側の責務**: $cwd 変数を予め設定すること(jq -r で .cwd を取り出した結果)。
#
# 提供する関数:
#   resolve_project_root      : CLAUDE_PROJECT_DIR or cwd から git ルートを物理パスで返す
#   normalize_abs_path        : 絶対パスの論理正規化(. と ..を解決)
#   resolve_target_physical   : 対象トークンを物理パスへ解決(symlink を実体まで辿る)
#   is_inside_root            : 対象パスがルート配下か判定(0=内, 1=外)

# プロジェクトルート取得（CLAUDE_PROJECT_DIR 優先、無ければ cwd から git ルート）。
# 取得できなければ空文字。内外判定の基準を揃えるため物理パス(pwd -P)へ正規化する
# (macOSの /tmp→/private/tmp 等のsymlinkで cwd と git ルートの表現が食い違い誤判定するのを防ぐ)。
resolve_project_root() {
  local root="${CLAUDE_PROJECT_DIR:-}"
  # CLAUDE_PROJECT_DIR は外部入力なので無検証採用しない。これが /Users 等の広い値だと内外判定の
  # 基準が広がり、他人のホーム等プロジェクト外の削除を「内」と誤判定し ask に化ける(境界の不正拡大)。
  # 採用条件: 実在し、git ルートとして妥当であること(その配下に .git を持つ)。妥当でなければ無視して
  # cwd 由来の git ルートにフォールバックする。
  if [ -n "$root" ]; then
    git -C "$root" rev-parse --show-toplevel >/dev/null 2>&1 || root=""
  fi
  if [ -z "$root" ] && [ -n "$cwd" ]; then
    root=$(cd "$cwd" 2>/dev/null && git rev-parse --show-toplevel 2>/dev/null || true)
  fi
  [ -z "$root" ] && { printf '%s' ""; return; }
  # 物理パスへ正規化（解決できなければ空にして安全側へ倒す）
  root=$(cd "$root" 2>/dev/null && pwd -P 2>/dev/null || true)
  # 浅すぎる(トップレベル)ルートは配下が広大で危険なため安全側で無効化する。
  case "$root" in
    /|/Users|/home|/var|/tmp|/private|/private/tmp|/opt|/Library|/System|/Applications|/Volumes)
      root="" ;;
  esac
  printf '%s' "$root"
}

# 絶対パスを論理正規化する(. と .. を解決)。realpath に依存しない純粋シェル実装。
# macOS の BSD realpath には GNU の -m が無く存在しないパスを正規化できないため自前で行う。
# 入力は先頭が / の絶対パス前提。出力も絶対パス。
normalize_abs_path() {
  local path="$1" out="" comp
  local IFS='/'
  for comp in $path; do
    case "$comp" in
      ''|'.') continue ;;                       # 空(連続スラッシュ)や . は無視
      '..')   out="${out%/*}" ;;                # 1階層上がる(ルートを超えたら空になり後で / に補正)
      *)      out="$out/$comp" ;;
    esac
  done
  printf '%s' "${out:-/}"
}

# 対象トークン 1 つを物理パスへ解決する。実在する祖先は symlink を実体まで辿り、
# 未存在の末尾部分は論理的に連結する(対象が未存在でも内外判定できるように)。
# これにより「プロジェクト内に置かれた外部向けsymlink経由の脱出」を防ぎつつ、
# 未存在パス(`rm -rf node_modules` で node_modules が無い等)も正しく内と判定できる。
# 祖先が辿れない等で実体特定が曖昧な場合は空文字を返し、呼び出し側で deny に倒す。
# $1=対象トークン(絶対 or cwd相対) / $2=基準cwd(物理パス)。
resolve_target_physical() {
  local tok="$1" base="$2" abs comp pending real
  case "$tok" in
    /*) abs="$tok" ;;
    *)  abs="${base%/}/$tok" ;;
  esac
  abs=$(normalize_abs_path "$abs")          # まず . と .. を論理解決(先頭//等も解消)
  # 実在する最深祖先を pwd -P で物理解決し、その先の未存在コンポーネントは論理連結する。
  real=""; pending=""
  local IFS='/'
  for comp in $abs; do
    [ -z "$comp" ] && continue
    if [ -z "$pending" ] && [ -d "$real/$comp" ] && [ ! -L "$real/$comp" ]; then
      # 実在する通常ディレクトリ＝物理側を1段降りる
      real=$(cd "$real/$comp" 2>/dev/null && pwd -P 2>/dev/null) || { printf '%s' ""; return; }
    elif [ -z "$pending" ] && [ -L "$real/$comp" ]; then
      # symlink＝実体を辿る(リンク先がプロジェクト外なら後段の内外判定で deny される)
      if [ -d "$real/$comp" ]; then
        real=$(cd "$real/$comp" 2>/dev/null && pwd -P 2>/dev/null) || { printf '%s' ""; return; }
      else
        # ファイルへのsymlink等。実体ディレクトリを解決して連結
        local lp
        lp=$(cd "$real" 2>/dev/null && pwd -P 2>/dev/null)/"$comp" || { printf '%s' ""; return; }
        printf '%s' "$lp"; return
      fi
    else
      # ここから先は未存在＝論理的に積む
      pending="$pending/$comp"
    fi
  done
  printf '%s' "${real}${pending}"
}

# 対象が root 自身もしくは root/ 配下にあるか。配下なら 0、外なら 1。
is_inside_root() {  # $1=判定対象(物理) $2=root(物理)
  local p="$1" root="${2%/}"
  [ -z "$root" ] && return 1                 # root 不明は内ではない
  [ "$p" = "$root" ] && return 0
  [ "${p#"$root"/}" != "$p" ] && return 0    # root/ で始まる＝配下
  return 1
}
