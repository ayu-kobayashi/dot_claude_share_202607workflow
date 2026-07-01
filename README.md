# dot_claude_share_202607workflow

Claude Code で「変更要件を引き出させて仕様化 & AutoMode で安全に実装するエージェント開発フロー」を回すための最小構成の配布物。

> [!IMPORTANT]
> **これは正解ではありません**。同じ悩みを抱えていて、使ってみたいと思う人だけ使ってください。結局のところ AI 駆動開発フローは、自分のスタイルに合わせたものにチューニングしていくのが一番良いです。ここにあるものは **1つの参考として** 捉えてください。
>
> これだけでも動きますが、あくまで自分用であり、最低限共有用に必要なものだけ切り出したものです。各自使いながらチューニングを推奨します。

> [!WARNING]
> **動作確認は macOS のみ**です。hook（`osascript` によるデスクトップ通知）や sandbox 設定は macOS 前提。Linux / Windows(WSL) 環境での動作は未検証で、そのままでは通知系 hook が動作しないなどの差分が出る可能性があります。

## 何をしてくれるか

1. **AI に変更要件を引き出してもらう** — プロンプト一発で全て伝えるのが苦手でも、AI 側から質問してくれる
2. **仕様がドキュメント化されて出力される** — 実装前に「AI が理解した意図」を人間がレビューできる
3. **仕様が固まったら AutoMode で自走させる** — 待ち時間で複数セッション動かせる。危険なコマンドは hook で人間判断を求める

## フロー概要

```
@requirement-analyst   要件を対話で引き出す
        ↓
@spec-designer         既存実装を調査して仕様設計
        ↓
@spec-writer           spec.md を起こす（人間レビュー対象）
        ↓
   〔code-reviewer / security-reviewer 並行レビュー〕
        ↓
@test-designer         test-design.md を起こす
        ↓
@task-splitter         tasks.md（依存関係付き）に分解
        ↓
@implementer           spec.md + test-design.md + tasks.md に沿って実装
        ↓
   〔code-reviewer / security-reviewer 並行レビュー〕
        ↓
@tester                受入条件ベースでパス/差し戻し判定
```

**中間生成物**: `docs/plans/YYYYMMDD_機能名/{spec.md, test-design.md, tasks.md}`

## ディレクトリ構成

```
dot_claude_share_202607workflow/
├── CLAUDE.md                  # グローバル指示（$HOME/.claude/CLAUDE.md に置く想定）
├── settings.json              # 権限・hook・sandbox・AutoMode 制約
├── agents/                    # サブエージェント定義（9本）
├── hooks/                     # PreToolUse ガード（7本 + lib 2本）
├── rules/                     # 開発ルール（common + 言語別 + 条件付き）
└── workflows/subagent-workflow.md  # 連携ルール正本
```

## 何が「安全」なのか

`settings.json` + `hooks/` の二層防御:

- **settings.json `permissions.deny`**: `.env` / `*.pem` / `credentials.json` などの機微ファイル読み書きを拒否
- **settings.json `autoMode.hard_deny`**: `git push` / `git reset` / DB破壊系 / sudo / `.env` 系を AutoMode 中も無条件禁止
- **hooks/rm-project-scope-guard.sh**: `rm -rf /` などのシステム破壊、プロジェクト外への削除を deny
- **hooks/write-project-scope-guard.sh**: プロジェクト外への書き込みは ask（人間判断）
- **hooks/db-destruction-guard.sh**: prod 接続への破壊系 SQL は deny、dev/test は ask
- **hooks/package-install-guard.sh**: `npm install <新規>` を ask（サプライチェーン侵害チェックを促す）
- **hooks/curl-pipe-shell-guard.sh**: `curl ... | sh` を deny
- **hooks/read-secret-via-bash-guard.sh**: `cat .env` などの Bash 経由での機密読み取りバイパスを deny
- **hooks/gh-api-write-guard.sh**: `gh api -X POST` などのリモート状態変更を ask

hook の実装は各ファイル冒頭のコメントに責務・境界・fail-closed 方針を書いている。**配布したら自分の環境で挙動を確認してから AutoMode を有効化すること**。

## Codex 委譲は含まれていない

作者環境では OpenAI Codex CLI への委譲ラッパー（`@implementer-codex` など）を併用しているが、本配布物には含めていない。Claude Code のみで完結する。

## 免責 / 取り扱いのお願い

- 本配布物は現状のまま提供される。作者は動作を保証しない
- 各自の環境で使う分にはチューニングして OK。むしろ推奨
- **再配布・商用利用・二次配布記事化はしないでください**
- 常識の範囲内でお使いください
