---
paths:
  - "docs/plans/**/spec.md"
  - "docs/plans/**/test-design.md"
  - "docs/plans/**/tasks.md"
---

# 開発ルール パフォーマンス最適化（Performance Optimization）

## 適用条件

判定キー・適用エージェントは **`~/.claude/workflows/subagent-workflow.md` §条件付きルール発火キー一覧（正本）** に従う（本ファイル側での再定義は禁止）。

性能要件のない案件では `development-rule-common.md` §パフォーマンスの意識（N+1回避・不要クエリ排除等）のみで足りる。

## 基本原則: Measure First

> 推測でチューニングしない。実測してから直す。

最適化前に**必ず計測**する。「速いはず」「重そう」だけで触らない。

## Optimization Workflow 5段

1. **MEASURE**: 実測して bottleneck を特定（プロファイラ・ベンチマーク・本番ログ）
2. **IDENTIFY**: bottleneck の根本原因を特定（症状でなく原因。1箇所のクエリか / アーキテクチャ全体か）
3. **FIX**: 最小限の変更で根本原因に対処
4. **VERIFY**: 修正後に再計測し、効果を数値で確認（before / after / 受入条件）
5. **GUARD**: 性能回帰防止のテスト・監視を追加（再発防止）

## Core Web Vitals 目標値（FE案件・spec.md 明記時のみ合否判定）

| メトリクス | Good | Needs Improvement | Poor |
|---|---|---|---|
| **LCP** (Largest Contentful Paint) | ≤ 2.5s | 2.5s〜4.0s | > 4.0s |
| **INP** (Interaction to Next Paint) | ≤ 200ms | 200ms〜500ms | > 500ms |
| **CLS** (Cumulative Layout Shift) | ≤ 0.1 | 0.1〜0.25 | > 0.25 |

**spec.md に閾値が明記されていない場合は合否判定しない**（参考報告に留める）。

## API パフォーマンス目標（BE案件・spec.md 明記時のみ）

| メトリクス | 目安 | 備考 |
|---|---|---|
| API p95 レイテンシ | < 200ms | プロジェクト実情で調整 |
| API p99 レイテンシ | < 500ms | 同上 |
| エラー率 | < 0.1% | 4xx 含めるかは spec.md で定義 |

## Performance Budget 規範値（参考）

spec.md に明記されていれば優先、なければ以下を参考目安とする:

- **JavaScript バンドル**: 200KB (gzip) 未満
- **画像**: 各 100KB 未満（WebP/AVIF 推奨）
- **API レスポンス**: 500KB 未満
- **Lighthouse Score**: Performance ≥ 90

## Synthetic vs RUM の二軸計測

| 種別 | 用途 | 例 |
|---|---|---|
| **Synthetic** | 開発時・CI で再現可能な計測 | Lighthouse / PSI / WebPageTest |
| **RUM** (Real User Monitoring) | 本番ユーザの実測 | Web Vitals JS / DataDog RUM / Google Analytics |

両方を補完的に使う。CI で synthetic 計測し性能回帰を防ぎ、本番では RUM で実ユーザ体験を観測。

## Symptom → Cause マッピング

### Frontend
| 症状 | 想定原因 |
|---|---|
| LCP 遅い | 画像未最適化 / フォント遅延 / レンダーブロック CSS/JS |
| INP 遅い | 重い JS 処理 / メインスレッドブロック / 過剰な reactivity |
| CLS 大 | 画像 width/height 未指定 / 動的挿入要素 / Web フォント差し替え |
| バンドル大 | 不要 import / tree-shaking 機能停止 / 重複ライブラリ |

### Backend
| 症状 | 想定原因 |
|---|---|
| API 遅い (p95) | N+1 / 不要 JOIN / index 不足 / 外部API同期呼び出し |
| メモリ大 | キャッシュ肥大 / メモリリーク / 大量データの全件読み込み |
| CPU 高 | 重い計算ループ / 正規表現 ReDoS / 不要な暗号化処理 |
| DB 接続枯渇 | コネクション解放漏れ / トランザクション長すぎ |

## アンチパターン

- **推測最適化**: 計測なしで「ここが遅そう」と修正
- **過剰キャッシュ**: 整合性を犠牲にした過度なキャッシュ追加
- **早すぎる並列化**: 単純な逐次処理を不要に並列化（デバッグ困難化）
- **マイクロ最適化**: 全体影響 1% 未満の最適化に時間を割く

## 関連エージェント

適用エージェントは `~/.claude/workflows/subagent-workflow.md` §条件付きルール発火キー一覧（正本） に従う:
- `spec-designer`: 性能要件（非機能）の起票主体
- `implementer`: 最適化ワークフロー 5段の Step 3 (FIX) を実装
- `tester`: 性能受入条件の合否判定（実測値を not measured と区別）
- `code-reviewer`: 「計測根拠なき最適化」は指摘対象（先に計測する原則違反）
