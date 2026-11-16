# swift-partysocket

[![Swift versions](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2Finstantraaamen%2Fswift-partysocket%2Fbadge%3Ftype%3Dswift-versions)](https://swiftpackageindex.com/instantraaamen/swift-partysocket)
[![Platforms](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2Finstantraaamen%2Fswift-partysocket%2Fbadge%3Ftype%3Dplatforms)](https://swiftpackageindex.com/instantraaamen/swift-partysocket)

再接続つきの WebSocket クライアントです。オプションは [PartySocket](https://docs.partykit.io/reference/partysocket-api/) に合わせています。

[English](README.md)

[PartyKit](https://github.com/cloudflare/partykit) と PartyServer は Cloudflare の Durable Objects でリアルタイムのルームを作りやすくし、PartySocket がブラウザをつなぎ続けます。ネイティブアプリ向けのクライアントは無いので、iOS アプリは受信ループ、バックオフ、keep-alive、「このコールバックは古い接続のものか」の判定を自分で書くことになります。このパッケージはその部分です。

非公式のクライアントで、Cloudflare とは関係ありません。素の WebSocket を話すので、どのサーバにも使えます。

次は、[サンプルアプリ](Examples/PartySocketExample)のサーバを 20 秒ほど止めて、また立てたときのログです。間隔を少しずつ空けながらつなぎ直し、戻ったときにそれを知らせます。

```
13:13:37.813 open(isReconnection: false)
13:13:37.831 message: {"type":"hello","id":"7f942da3-…","room":"lobby"}
13:13:43.660 disconnected: failed(NSPOSIXErrorDomain 57), willReconnect: true
13:13:46.753 disconnected: handshakeFailed(no response), willReconnect: true
13:13:50.720 disconnected: handshakeFailed(no response), willReconnect: true
13:13:56.113 disconnected: handshakeFailed(no response), willReconnect: true
13:14:03.179 open(isReconnection: true)
13:14:03.329 message: {"type":"hello","id":"7f942da3-…","room":"lobby"}
```

## 使い方

```swift
import PartySocket

let socket = PartySocket(.init(host: "party.example.com", room: "lobby"))

Task {
  for await event in socket.events {
    if case .message(.text(let text)) = event { print(text) }
  }
}

socket.send("hello")
```

- 接続先は `wss://<host>/parties/main/<room>?_pk=<id>` です(PartySocket と同じ)。
- `query` と `headers` は接続のたびに呼ばれるので、トークンを取り直せます。
- 再接続のオプション名と既定値は JS 版と同じです(`minReconnectionDelay` 3 秒、`maxReconnectionDelay` 10 秒 など)。
- モバイル向けに `pingInterval`(既定 30 秒)と `jitter` を足しています。
- 切断中に送ったメッセージは溜めて、次の接続で送ります。サーバが接続時に全状態を送る設計なら、`maxEnqueuedMessages` を `0` にしてください。
- 切断の理由ごとに「やめる」「この秒数だけ待つ」を決められます。サーバが `Retry-After` を返したら、その値が渡されます。
- `.open(isReconnection:)` で、最初の接続か再接続かが分かります。切れている間のメッセージは送り直されないので、再接続のときに状態を取り直してください。
- `updateProperties`、`PartySocket.fetch`、`drainQueuedMessages`、`protocols` も JS 版と同じように使えます。
- `await sendReportingOutcome(_:)` で、送った・溜めた・捨てたのどれになったかが分かります(JS 版の `send` の戻り値に当たります)。

PartyKit 以外のサーバには `ReconnectingWebSocket` を使い、リクエストを作るクロージャを渡します。JS 版との対応表を含め、詳しくは [README.md](README.md) を見てください。

## テスト

`swift test` で単体テストが走ります。`Scripts/integration-test.sh` は、本物の PartyServer を `wrangler dev` で立てて、そこへつなぐテストを走らせます(Node.js が要ります)。

## ライセンス

MIT
