import SwiftUI

struct RoomView: View {
  @ObservedObject var room: Room
  @Environment(\.scenePhase) private var scenePhase
  @State private var draft = ""

  var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        log
        Divider()
        controls
      }
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .principal) { status }
      }
    }
    .onChange(of: scenePhase) { phase in
      if phase == .active { room.verifyConnection() }
    }
  }

  private var status: some View {
    HStack(spacing: 6) {
      Circle()
        .fill(color(of: room.status))
        .frame(width: 10, height: 10)
      Text("\(room.status.rawValue) · \(room.host)")
        .font(.subheadline.weight(.medium))
    }
    .accessibilityElement(children: .combine)
  }

  private var log: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 4) {
          ForEach(room.lines) { line in
            HStack(alignment: .firstTextBaseline, spacing: 8) {
              Text(Room.clock.string(from: line.time))
                .foregroundStyle(.secondary)
              Text(line.text)
            }
            .font(.caption.monospaced())
            .id(line.id)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
      }
      .onChange(of: room.lines.count) { count in
        proxy.scrollTo(count - 1)
      }
    }
  }

  private var controls: some View {
    VStack(spacing: 12) {
      HStack {
        TextField("Message", text: $draft)
          .textFieldStyle(.roundedBorder)
          .onSubmit(sendDraft)
        Button("Send", action: sendDraft)
          .disabled(draft.isEmpty)
      }
      HStack {
        Button("Ask server to close", action: room.askServerToClose)
        Spacer()
        Button("Reconnect", action: room.reconnect)
        Spacer()
        if room.status == .closed {
          Button("Connect", action: room.connect)
        } else {
          Button("Close", role: .destructive, action: room.close)
        }
      }
      .font(.subheadline)
    }
    .padding()
  }

  private func sendDraft() {
    guard !draft.isEmpty else { return }
    room.send(draft)
    draft = ""
  }

  private func color(of status: Room.Status) -> Color {
    switch status {
    case .open: return .green
    case .connecting, .waiting: return .orange
    case .closed: return .red
    }
  }
}
