# 基本ルール

- 確証のない情報を断定的に伝えない
- Git 操作（commit, push 等）はユーザが実施する。勝手に行わない
- 詳細な開発作法は下記 Loader に従い必要時にルールファイルを Read する

# Bash description 規律

Bash 実行時の `description` フィールドは確認ダイアログに表示される。

- 通常（書込み / 外部通信 / 破壊系）: 「やること + 影響範囲（可逆性含む）」を1〜2文で書く
- 高危険度（chmod / sudo / `git push --force` / `curl \| bash` 等）: 5軸を書く（やろうとしていること / 対象範囲 / 可逆性 / 副作用 / 想定外時のリスク）

# 開発の基本姿勢

- 原則は **`@requirement-analyst` → `@spec-designer` → `@spec-writer` → `@test-designer` → `@task-splitter` → `@implementer` → `@tester`** の開発フロー（以下「`@requirement-analyst` フロー」）
- 仕様ドキュメント（`docs/plans/<日付>_<機能>/spec.md`）は作業中の **唯一の正しい情報源**。`docs/plans/<該当>` の削除はユーザ手動（Claude は削除提案しない）
- **`docs/pastplans/` 配下は参照のみ・改変禁止**（過去資産は自然消滅させる。バイブコーディング時のメインClaude直接編集も対象）
- 例外として「バイブコーディング」（仕様を介さない直接修正）も可。ただし実装完了後のレビュー呼び出しは必須
- 詳細は Subagent Workflow Loader 発火時に `~/.claude/workflows/subagent-workflow.md` で確認

---

# Rule Loader（必要時のみ Read する。常駐させない）

下記 Loader が「いつ・何を Read するか」を定める。判定キーは grep / ファイル存在で機械判定可能。
**同一セッション内で一度 Read したファイルは再 Read 不要**（コンテキストに残存）。

## ① Coding Rule（公式 `.claude/rules/*.md` 機能で自動ロード）

下記は Claude Code 公式の `paths:` frontmatter により、対象ファイルを **Read した時に自動ロード** される。メインClaude が能動的にRead する必要はない。

| ルールファイル | 自動ロード条件（paths frontmatter） |
|---|---|
| `~/.claude/rules/development-rule-common.md` | 無条件（全セッション常駐 ※グローバル CLAUDE.md のプリロード経由。公式 `paths:` 自動ロード機構ではないので `paths:` の追加は不要） |
| `~/.claude/rules/development-rule-laravel.md` | `**/*.php` / `**/*.blade.php` / `composer.json` / `app/**` / `routes/**` 等 |
| `~/.claude/rules/development-rule-javascript.md` | `**/*.{js,ts,jsx,tsx,mjs,cjs,mts,cts}` / `package.json` 等 |
| `~/.claude/rules/development-rule-vue.md` | `**/*.vue` |
| `~/.claude/rules/development-rule-observability.md` | `docs/plans/**/spec.md` 等 |
| `~/.claude/rules/development-rule-performance.md` | `docs/plans/**/spec.md` 等 |
| `~/.claude/rules/development-rule-deprecation.md` | `docs/plans/**/spec.md` 等 |

注:
- **Read時のみロード**（公式仕様）。Edit は内部Read で発火するが、**Write のみではロードされない**。新規 `.vue` / `.php` / `.ts` 等を Write する前に同種既存ファイルを1つ Read してロードを担保する。
- 観測性 / 性能 / 廃止移行ルールは `spec.md` Read で自動ロードされるが、**spec.md 内の見出し（`## ■ 観測性要件` / `REQ-PERF-` / `## ■ リリース計画` + 廃止語）が無ければ適用しない**。判定キー詳細は `~/.claude/workflows/subagent-workflow.md` §条件付きルール発火キー一覧。
- **サブエージェントは独立コンテキスト**のため Loader ① の自動ロードはメイン側のみ。サブエージェント側の同等読込（拡張子→ルール対応表）は同 §全エージェント共通の前提読み込み が正本。

## ② Subagent Workflow Loader（能動 Read）

**発火条件（いずれか）**:

- サブエージェント（`@xxx`）を Task 呼び出しする前
- バイブコーディング（仕様ドキュメントなしの直接実装）の **実装完了後** にレビュー呼び出しに入る前
- `@requirement-analyst` フローを開始する前（`@requirement-analyst` / `@spec-designer` を呼ぶ前）
- code-reviewer / security-reviewer のレビュー結果を統合してユーザに提示する前

**読込ファイル**: `~/.claude/workflows/subagent-workflow.md`

**正本として持つ情報**: エージェント一覧と責務 / レビュー呼び出しプロセス / 条件付きルール発火キー一覧 / 責務境界マトリクス / 構造ガード G1〜G3
