import SwiftUI

@main
struct PartySocketExampleApp: App {
  /// Where the server is. It defaults to `wrangler dev` on this Mac, which a simulator can
  /// reach. On a device, launch with `-host <address of your Mac>:8799`.
  @StateObject private var room = Room(
    host: UserDefaults.standard.string(forKey: "host") ?? "127.0.0.1:8799",
    room: "lobby"
  )

  var body: some Scene {
    WindowGroup {
      RoomView(room: room)
    }
  }
}
