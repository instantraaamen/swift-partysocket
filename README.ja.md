# swift-partysocket

再接続つきの WebSocket クライアントです。オプションは [PartySocket](https://docs.partykit.io/reference/partysocket-api/) に合わせています。

[English](README.md)

[PartyKit](https://github.com/cloudflare/partykit) と PartyServer は Cloudflare の Durable Objects でリアルタイムのルームを作りやすくし、PartySocket がブラウザをつなぎ続けます。ネイティブアプリ向けのクライアントは無いので、iOS アプリは受信ループ、バックオフ、keep-alive、「このコールバックは古い接続のものか」の判定を自分で書くことになります。このパッケージはその部分です。

非公式のクライアントで、Cloudflare とは関係ありません。素の WebSocket を話すので、どのサーバにも使えます。

## 使い方

```swift
import PartySocket

let socket = PartySocket(.init(host: "party.example.com", room: "lobby"))

Task {
  for await event in socket.events {
    if case .message(.text(let text)) = event { print(text) }
  }
}

await socket.send("hello")
```

- 接続先は `wss://<host>/parties/main/<room>?_pk=<id>` です(PartySocket と同じ)。
- `query` と `headers` は接続のたびに呼ばれるので、トークンを取り直せます。
- 再接続のオプション名と既定値は JS 版と同じです(`minReconnectionDelay` 3 秒、`maxReconnectionDelay` 10 秒 など)。
- モバイル向けに `pingInterval`(既定 30 秒)と `jitter` を足しています。
- 切断中に送ったメッセージは溜めて、次の接続で送ります。サーバが接続時に全状態を送る設計なら、`maxEnqueuedMessages` を `0` にしてください。
- 切断の理由ごとに「やめる」「この秒数だけ待つ」を決められます。

PartyKit 以外のサーバには `ReconnectingWebSocket` を使い、リクエストを作るクロージャを渡します。詳しくは [README.md](README.md) を見てください。

## ライセンス

MIT
