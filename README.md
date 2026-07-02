# dot_claude_share_202607workflow

Claude Code で「変更要件を引き出して仕様化し、AutoMode で安全に実装する」ための設定・エージェント・hook 類の共有リポジトリです。

> [!IMPORTANT]
> **これは全員に使ってほしい推奨設定ではありません。**
>
> AI の設定ファイルや開発フローの「正解」は、開発者・チーム・技術スタック・レビュー文化・AI に任せたい範囲によって変わります。
>
> このリポジトリは、作者が自分の開発環境で実際に困ったことを起点に、少しずつ育ててきた **一例** です。
> 「そのまま使えば正解」ではなく、**自分の環境に合わせて調整するための参考例・たたき台** として捉えてください。

> [!WARNING]
> **動作確認は macOS のみ**です。hook（`osascript` によるデスクトップ通知）や sandbox 設定は macOS 前提。Linux / Windows(WSL) 環境では通知系 hook が動作しないなど差分が出ます。使う場合は各自の環境に合わせた調整が必要です。

---

## このリポジトリの位置づけ

- **推奨設定ではなく、作者環境で育てた参考例** です
- **そのまま使ってもよいですが、各自の環境に合わせて調整することを推奨** します
- AI の挙動や Claude Code 側の機能は日々変わっていきます。**一度作って終わりではなく、見直し続けることが大事**という前提でつくられています

自分専用のハーネスをつくるとっかかりが欲しい方の、たたき台としてどうぞ。

---

## 想定している環境・前提

このリポジトリは以下の環境で動くよう作られています。

**技術スタック**
- macOS
- Claude Code
- Git / GitHub を使う開発
- Bash / shell script ベースの hook が動くこと（`jq` が入っていれば OK）

**開発スタイル**
- AutoMode を活用して自走させたい
- 実装前に、まず仕様を整理したい
- AI が「何を作ろうとしているか」を、実装前に人間がレビューしたい
- 危険な操作（`rm -rf` / `git push` / DB 破壊など）は AutoMode 中でも人間確認に戻したい

---

## このリポジトリを入れると何ができるようになるか

まだハーネス整備に着手できていない方向けに、何ができるようになるかを整理します。

1. **AI 側から変更要件を聞き出してくれる**
   - プロンプトで一発ですべて伝えるのが苦手でも、`@requirement-analyst` が対話で不足情報を引き出してくれる
2. **実装前に spec.md で AI が理解した意図を確認できる**
   - `@spec-designer` → `@spec-writer` が仕様書を起こし、実装前に「AI が何を作ろうとしているか」を人間がレビューできる
3. **test-design.md / tasks.md を挟んで、実装前の見通しを作れる**
   - `@test-designer` がテスト設計、`@task-splitter` がタスク分解を担当。実装が始まる前に「どう作るか」の全体像が揃う
4. **AutoMode で自走させやすくなる**
   - 仕様が固まった状態で `@implementer` → `@tester` を回せる。待ち時間で別セッションを動かせる
5. **危険操作を settings.json + hooks で止めやすくなる**
   - AutoMode 中でも `rm -rf /` / `git push` / DB 破壊系などは強制的に止まる。AI に任せる範囲を広げても事故が起きにくい

---

## フロー概要

```
@requirement-analyst   変更要件を対話で引き出す
        ↓
@spec-designer         既存実装を調査して仕様設計
        ↓
@spec-writer           spec.md を起こす（人間レビュー対象）
        ↓
   〔code-reviewer / security-reviewer 並行レビュー〕
        ↓
@test-designer         test-design.md を起こす
        ↓
@task-splitter         tasks.md に分解
        ↓
@implementer           spec.md + test-design.md + tasks.md に沿って実装
        ↓
   〔code-reviewer / security-reviewer 並行レビュー〕
        ↓
@tester                受入条件ベースでパス/差し戻し判定
```

**中間生成物**: `docs/plans/YYYYMMDD_機能名/{spec.md, test-design.md, tasks.md}`

---

## ディレクトリ構成

```
dot_claude_share_202607workflow/
├── CLAUDE.md                       # グローバル指示（$HOME/.claude/CLAUDE.md に置く想定）
├── settings.json                   # 権限・hook・sandbox・AutoMode 制約
├── agents/                         # サブエージェント定義（9本）
├── hooks/                          # PreToolUse ガード（7本 + lib 2本）
├── rules/                          # 開発ルール（common + 言語別 + 条件付き）
└── workflows/subagent-workflow.md  # 連携ルール正本
```

---

## 何が「安全」なのか

AutoMode を安心して回すために、`settings.json` と `hooks/` で二層防御を組んでいます。

**settings.json 側で宣言的に止めるもの**
- `permissions.deny`: `.env` / `*.pem` / `credentials.json` などの機微ファイル読み書きを拒否
- `autoMode.hard_deny`: `git push` / `git reset` / DB 破壊系 / sudo / `.env` 系を AutoMode 中も無条件禁止

**hooks 側で実行時判定するもの**
- `rm-project-scope-guard.sh`: `rm -rf /` などのシステム破壊は無条件 deny、プロジェクト外は deny、内は ask
- `write-project-scope-guard.sh`: プロジェクト外への書き込みは ask（人間判断）
- `db-destruction-guard.sh`: prod への破壊系 SQL は deny、dev/test は ask
- `package-install-guard.sh`: `npm install <新規>` を ask（サプライチェーン侵害チェックを促す）
- `curl-pipe-shell-guard.sh`: `curl ... | sh` パターンは deny
- `read-secret-via-bash-guard.sh`: `cat .env` などの Bash 経由バイパスを deny
- `gh-api-write-guard.sh`: `gh api -X POST` などのリモート状態変更を ask

hook の実装は各ファイル冒頭のコメントに責務・境界・fail-closed 方針を書いています。**AutoMode を有効化する前に、自分の環境で挙動を一通り確認してください**。

---

## 免責 / 取り扱いのお願い

- 本配布物は現状のまま提供されます。作者は動作を保証しません
- 各自の環境で使う分にはチューニングして OK。むしろ推奨します
- **再配布・商用利用・二次配布記事化はしないでください**
- 常識の範囲内でお使いください
