# PartySocketExample

One screen that connects to a PartyServer room and shows every event the socket reports. It is here so that you can watch a connection drop and come back before putting `PartySocket` into your own app.

## Run it

Start the server that the integration test uses. It needs Node.js:

```sh
cd Tests/Integration/server
npm install
npx wrangler dev --port 8799
```

Open `PartySocketExample.xcodeproj` and run the app in a simulator. It connects to `127.0.0.1:8799` and the log shows:

```
13:13:37.813 open(isReconnection: false)
13:13:37.831 message: {"type":"hello","id":"7f942da3-500a-47fe-819c-de3bbe3bbfe4","room":"lobby"}
```

On a device, choose your team under Signing & Capabilities and add `-host <address of your Mac>:8799` to the arguments of the scheme.

## What to try

- **Stop the server** with Ctrl-C. The log shows a disconnection, then a failed attempt after 3 seconds, the next one 3.9 seconds later, and so on: each delay is 1.3 times the one before, up to 10 seconds. Send a message while the server is down and the log says `enqueued`.
- **Start the server again.** The next attempt connects, the log shows `open(isReconnection: true)`, and the messages that were kept go out and are echoed back.
- **Ask server to close** sends `close`, which makes the server close the connection with code 4000. The socket reconnects 3 seconds later.
- **Close** stops the socket; nothing reconnects until **Connect**. **Reconnect** starts over at once, without a delay.
- Put the app in the background and bring it back. It calls `verifyConnection()`, which pings at once instead of waiting for the next `pingInterval`.

## Where the calls are

All of them are in `Room.swift`:

- `init` creates the `PartySocket` with a reconnection policy, and reads `socket.events`.
- `handle(_:)` turns each event into a status and a line of the log.
- `send(_:)` uses `sendReportingOutcome` to tell `sent` from `enqueued`.

The Xcode project is generated from `project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen). After changing `project.yml`, run `xcodegen generate` in this directory.
