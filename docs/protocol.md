# playheavy Inspector Protocol Specification

**バージョン**: 2.0
**プロトコル**: JSON-RPC 2.0
**トランスポート**: TCP (デフォルトポート `9274`)
**メッセージ形式**: 改行区切り JSON-RPC 2.0 (newline-delimited)
**エンコーディング**: UTF-8
**機械可読仕様**: [`openrpc.json`](openrpc.json)

## 概要

playheavy Inspector Protocol は、テスト対象アプリに組み込んだ Inspector SDK とテストランナー間の通信プロトコルである。ゲームやカスタム描画アプリなど、macOS Accessibility API が使えないアプリの UI テストを可能にする。

プロトコルは [JSON-RPC 2.0](https://www.jsonrpc.org/specification) に準拠する。

## トランスポート

- TCP over IPv4 (`127.0.0.1`)
- デフォルトポート: `9274`
- 各メッセージは改行 (`\n`) で区切られた 1 行の JSON-RPC 2.0 オブジェクト
- 接続は 1 クライアント : 1 サーバーの同期通信 (リクエスト → レスポンスの順序保証)
- イベント通知は JSON-RPC 2.0 Notification としてサーバーからプッシュされる

## メッセージ構造

### リクエスト (クライアント → サーバー)

JSON-RPC 2.0 Request オブジェクト:

| フィールド | 型 | 必須 | 説明 |
|-----------|------|------|------|
| `jsonrpc` | string | はい | `"2.0"` 固定 |
| `method` | string | はい | メソッド名 |
| `params` | object | いいえ | メソッドパラメータ (パラメータなしの場合は省略可) |
| `id` | integer | はい | リクエスト ID。レスポンスの `id` と対応する |

### 成功レスポンス (サーバー → クライアント)

| フィールド | 型 | 説明 |
|-----------|------|------|
| `jsonrpc` | string | `"2.0"` 固定 |
| `result` | object | メソッド固有の結果 (後述) |
| `id` | integer | 対応するリクエストの ID |

### エラーレスポンス (サーバー → クライアント)

| フィールド | 型 | 説明 |
|-----------|------|------|
| `jsonrpc` | string | `"2.0"` 固定 |
| `error` | object | エラーオブジェクト (`code` + `message`) |
| `id` | integer | 対応するリクエストの ID |

```json
{"jsonrpc":"2.0","error":{"code":1,"message":"not found"},"id":1}
```

### イベント通知 (サーバー → クライアント、プッシュ)

JSON-RPC 2.0 Notification (`id` なし) として送信される。メソッド名は `event.` プレフィックス付き。

| フィールド | 型 | 説明 |
|-----------|------|------|
| `jsonrpc` | string | `"2.0"` 固定 |
| `method` | string | `"event.<EventKind>"` |
| `params` | object | イベントデータ |

---

## 共通データ型

### ElementInfo

要素情報オブジェクト。`find`, `find_all`, `list` のレスポンスに含まれる。

| フィールド | 型 | 説明 |
|-----------|------|------|
| `eid` | integer | 要素 ID (0 始まり) |
| `role` | string | ロール (`button`, `text`, `text_field`, `image`, `group`, `window`, `custom`) |
| `name` | string | 要素名 |
| `x` | float | 矩形の X 座標 (スクリーン座標) |
| `y` | float | 矩形の Y 座標 |
| `w` | float | 矩形の幅 |
| `h` | float | 矩形の高さ |
| `text` | string | テキスト内容 |
| `{key}` | string | カスタムプロパティ (任意の key-value ペア) |

### Role

要素のロール。以下のいずれか:

| 値 | 説明 |
|-----|------|
| `button` | ボタン |
| `text` | 静的テキスト |
| `text_field` | テキスト入力フィールド |
| `image` | 画像 |
| `group` | グループコンテナ |
| `window` | ウィンドウ |
| `custom` | カスタム要素 |

### EventKind

イベント種類。以下のいずれか:

| 値 | 説明 |
|-----|------|
| `element_added` | 要素が追加された |
| `element_removed` | 要素が削除 (無効化) された |
| `text_changed` | 要素のテキストが変更された |
| `bounds_changed` | 要素の座標/サイズが変更された |
| `property_changed` | カスタムプロパティが変更された |

---

## メソッド

### ping

死活確認。

**リクエスト:**
```json
{"jsonrpc":"2.0","method":"ping","id":1}
```

**レスポンス:**
```json
{"jsonrpc":"2.0","result":{"ok":true},"id":1}
```

---

### health

ヘルスチェック。アプリの初期化完了状態、アクティブ要素数、プロセス ID を返す。

**リクエスト:**
```json
{"jsonrpc":"2.0","method":"health","id":1}
```

**レスポンス:**

| フィールド (result 内) | 型 | 説明 |
|-----------|------|------|
| `ready` | boolean | アプリが初期化完了しているか (`Inspector.setReady()` 呼び出し後に `true`) |
| `element_count` | integer | アクティブな登録要素数 |
| `pid` | integer | サーバープロセスの PID |

```json
{"jsonrpc":"2.0","result":{"ready":true,"element_count":5,"pid":12345},"id":1}
```

---

### list

すべてのアクティブな登録要素を取得する。

**リクエスト:**
```json
{"jsonrpc":"2.0","method":"list","id":1}
```

**レスポンス:**

```json
{"jsonrpc":"2.0","result":{"elements":[
  {"eid":0,"role":"button","name":"Start","x":100.0,"y":200.0,"w":80.0,"h":30.0,"text":""},
  {"eid":1,"role":"text","name":"Score","x":10.0,"y":10.0,"w":100.0,"h":20.0,"text":"0","status":"idle"}
]},"id":1}
```

---

### find

条件に一致する最初の要素を返す。条件はすべて AND で評価される。

**リクエスト:**

| パラメータ (params 内) | 型 | 必須 | 説明 |
|-----------|------|------|------|
| `role` | string | いいえ | ロールでフィルタ |
| `name` | string | いいえ | 名前で完全一致フィルタ |

```json
{"jsonrpc":"2.0","method":"find","params":{"role":"button","name":"Start"},"id":1}
```

**レスポンス (成功):**

```json
{"jsonrpc":"2.0","result":{"eid":0,"role":"button","name":"Start","x":100.0,"y":200.0,"w":80.0,"h":30.0,"text":""},"id":1}
```

**レスポンス (失敗):**
```json
{"jsonrpc":"2.0","error":{"code":1,"message":"not found"},"id":1}
```

---

### find_all

条件に一致するすべての要素を返す。

**リクエスト:**

| パラメータ (params 内) | 型 | 必須 | 説明 |
|-----------|------|------|------|
| `role` | string | いいえ | ロールでフィルタ |
| `name` | string | いいえ | 名前で完全一致フィルタ |

```json
{"jsonrpc":"2.0","method":"find_all","params":{"role":"button"},"id":1}
```

**レスポンス:**

```json
{"jsonrpc":"2.0","result":{"elements":[
  {"eid":0,"role":"button","name":"Start","x":100.0,"y":200.0,"w":80.0,"h":30.0,"text":""},
  {"eid":2,"role":"button","name":"Stop","x":200.0,"y":200.0,"w":80.0,"h":30.0,"text":""}
]},"id":1}
```

---

### click

要素の中心座標を返す。クライアント側で CGEvent を使ってクリックを実行する。

**リクエスト:**

| パラメータ (params 内) | 型 | 必須 | 説明 |
|-----------|------|------|------|
| `eid` | integer | はい | クリック対象の要素 ID |

```json
{"jsonrpc":"2.0","method":"click","params":{"eid":0},"id":1}
```

**レスポンス (成功):**

```json
{"jsonrpc":"2.0","result":{"x":140.0,"y":215.0},"id":1}
```

**レスポンス (失敗):**
```json
{"jsonrpc":"2.0","error":{"code":2,"message":"invalid eid"},"id":1}
```

> **Note**: サーバーは座標を返すだけで、実際のマウスクリックはクライアント側で行う。

---

### get_text

要素のテキストを取得する。

**リクエスト:**

| パラメータ (params 内) | 型 | 必須 | 説明 |
|-----------|------|------|------|
| `eid` | integer | はい | 対象の要素 ID |

```json
{"jsonrpc":"2.0","method":"get_text","params":{"eid":1},"id":1}
```

**レスポンス (成功):**
```json
{"jsonrpc":"2.0","result":{"text":"Score: 100"},"id":1}
```

---

### fill

要素のテキストを置換する。既存のテキストは上書きされる。`text_changed` イベントが発火する。

**リクエスト:**

| パラメータ (params 内) | 型 | 必須 | 説明 |
|-----------|------|------|------|
| `eid` | integer | はい | 対象の要素 ID |
| `value` | string | はい | 設定するテキスト |

```json
{"jsonrpc":"2.0","method":"fill","params":{"eid":1,"value":"Hello World"},"id":1}
```

**レスポンス (成功):**
```json
{"jsonrpc":"2.0","result":{},"id":1}
```

---

### type_text

テキストを要素に追記する。`fill` と異なり、既存テキストの末尾に追加される。`text_changed` イベントが発火する。

**リクエスト:**

| パラメータ (params 内) | 型 | 必須 | 説明 |
|-----------|------|------|------|
| `text` | string | はい | 追記するテキスト |
| `eid` | integer | いいえ | 対象の要素 ID。省略時は最初の `text_field` ロールの要素 |

```json
{"jsonrpc":"2.0","method":"type_text","params":{"text":"abc","eid":3},"id":1}
```

**レスポンス (成功):**
```json
{"jsonrpc":"2.0","result":{},"id":1}
```

---

### screenshot

スクリーンショットを撮影し、Base64 エンコードした PNG を返す。

**リクエスト:**
```json
{"jsonrpc":"2.0","method":"screenshot","id":1}
```

**レスポンス (成功):**

```json
{"jsonrpc":"2.0","result":{"image":"iVBORw0KGgo..."},"id":1}
```

> **Note**: `screencapture -x` コマンドで画面全体をキャプチャする。macOS の Screen Recording 権限が必要。

---

### subscribe

イベントを購読する。購読後、該当イベントが発生するとプッシュメッセージとして通知される。

**リクエスト:**

| パラメータ (params 内) | 型 | 必須 | 説明 |
|-----------|------|------|------|
| `event` | string | はい | イベント種類 (EventKind) |
| `eid` | integer | いいえ | 特定要素のみ監視する場合の要素 ID。省略時は全要素 |

```json
{"jsonrpc":"2.0","method":"subscribe","params":{"event":"text_changed","eid":1},"id":1}
```

**レスポンス:**
```json
{"jsonrpc":"2.0","result":{},"id":1}
```

---

### unsubscribe

イベント購読を解除する。指定した `event` に対する、その接続のすべての購読が解除される。

**リクエスト:**

| パラメータ (params 内) | 型 | 必須 | 説明 |
|-----------|------|------|------|
| `event` | string | はい | 解除するイベント種類 |

```json
{"jsonrpc":"2.0","method":"unsubscribe","params":{"event":"text_changed"},"id":1}
```

**レスポンス:**
```json
{"jsonrpc":"2.0","result":{},"id":1}
```

---

### カスタムメソッド

`Inspector.registerMethod()` で登録されたアプリ固有のメソッド。

**リクエスト:**
```json
{"jsonrpc":"2.0","method":"reset_game","params":{"level":1},"id":1}
```

**レスポンス:**
ハンドラが返す任意の JSON が `result` に格納される。

**未登録メソッドの場合:**
```json
{"jsonrpc":"2.0","error":{"code":-32601,"message":"unknown method"},"id":1}
```

---

## イベント通知

購読中のイベントが発生すると、サーバーからクライアントに JSON-RPC 2.0 Notification が送信される。Notification には `id` フィールドがない。

メソッド名は `event.` プレフィックス + EventKind (例: `event.text_changed`)。

### params の共通フィールド

| フィールド | 型 | 説明 |
|-----------|------|------|
| `eid` | integer | 対象の要素 ID |
| `role` | string | 要素のロール |
| `name` | string | 要素名 |
| `text` | string | 要素のテキスト |
| `{key}` | string | カスタムプロパティ |

### property_changed 固有フィールド

| フィールド | 型 | 説明 |
|-----------|------|------|
| `key` | string | 変更されたプロパティのキー |
| `value` | string | 変更後の値 |

### 例

**text_changed:**
```json
{"jsonrpc":"2.0","method":"event.text_changed","params":{"eid":1,"role":"text","name":"Score","text":"100"}}
```

**property_changed:**
```json
{"jsonrpc":"2.0","method":"event.property_changed","params":{"eid":0,"role":"button","name":"Start","text":"","status":"running","key":"status","value":"running"}}
```

**element_added:**
```json
{"jsonrpc":"2.0","method":"event.element_added","params":{"eid":3,"role":"custom","name":"Tile","text":""}}
```

---

## 接続ライフサイクル

```
クライアント                                     サーバー (Inspector SDK)
    |                                                |
    |--- TCP connect (port 9274) ------------------→ |
    |                                                |
    |--- {"jsonrpc":"2.0","method":"health",         |
    |     "id":1}                                    |
    |←-- {"jsonrpc":"2.0","result":{"ready":false,   |
    |     ...},"id":1}                               |
    |                                                |
    |    (ポーリングで ready を待つ)                    |
    |                                                |
    |--- {"jsonrpc":"2.0","method":"subscribe",      |
    |     "params":{"event":"text_changed"},          |
    |     "id":3}                                    |
    |←-- {"jsonrpc":"2.0","result":{},"id":3}        |
    |                                                |
    |--- {"jsonrpc":"2.0","method":"find",           |
    |     "params":{"role":"button"},"id":4}         |
    |←-- {"jsonrpc":"2.0","result":{"eid":0,...},    |
    |     "id":4}                                    |
    |                                                |
    |--- {"jsonrpc":"2.0","method":"click",          |
    |     "params":{"eid":0},"id":5}                 |
    |←-- {"jsonrpc":"2.0","result":{"x":140,         |
    |     "y":215},"id":5}                           |
    |                                                |
    |←-- {"jsonrpc":"2.0","method":                  |
    |     "event.text_changed",                       |
    |     "params":{...}}                            | (Notification)
    |                                                |
    |--- TCP close ----→                             |
    |    (サブスクリプション自動解除)                   |
```

## エラーコード

### JSON-RPC 2.0 標準エラー

| コード | メッセージ | 発生条件 |
|--------|-----------|---------|
| `-32700` | Parse error | JSON パースエラー |
| `-32601` | unknown method | 未登録のメソッド名 |
| `-32602` | Invalid params | 必須パラメータが欠落 (`value`, `text`, `event` 等) |
| `-32603` | Internal error | 内部エラー (メモリ確保失敗等) |

### アプリケーション固有エラー

| コード | メッセージ | 発生条件 |
|--------|-----------|---------|
| `1` | `not found` | `find` で条件に一致する要素がない |
| `2` | `invalid eid` | 指定された eid が範囲外またはアクティブでない |
| `3` | `no text_field element` | `type_text` で eid 省略時に text_field 要素がない |
| `4` | `unknown event` | `subscribe` で無効なイベント種類 |
| `5` | `screencapture failed` | screencapture コマンドの実行失敗 |
| `6` | `cannot read screenshot` | スクリーンショットファイルの読み込み失敗 |
| `7` | `screenshot too large` | スクリーンショットが 10MB を超えた |

## 制約事項

- メッセージの最大長: リクエスト 4096 バイト、レスポンス 8192 バイト (screenshot を除く)
- screenshot レスポンスは最大 10MB の PNG データを Base64 エンコードして返す
- 同時接続数: サーバーは 1 接続ずつ順次処理する (backlog = 1)
- すべてのカスタムプロパティ値は文字列型
