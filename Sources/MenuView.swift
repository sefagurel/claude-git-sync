import AppKit
import SwiftUI

struct MenuView: View {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss
    @State private var contentHeight: CGFloat = 0

    private var limit: CGFloat {
        max(220, (NSScreen.main?.visibleFrame.height ?? 800) - 260)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Claude Git Sync").font(.barTitle).lineLimit(1).fixedSize()
                Spacer(minLength: 0)
                if model.progress == nil {
                    CheckButton(model: model, height: 24)
                    SyncButton(model: model, primary: true, height: 24)
                }
            }
            .padding(.horizontal, 2)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Block(rowHeight: 56) {
                        StatusHero(model: model, compact: true).padding(.vertical, 11)
                    }
                    AccountList(model: model, compact: true)
                    if AttentionBlock(model: model).isVisible {
                        AttentionBlock(model: model, compact: true) {
                            model.openedSession = nil
                            model.requestedPage = .sessions
                            model.statusRequested = true
                            showWindow()
                        }
                    }
                }
                .padding(2)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { height in
                    contentHeight = height
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(contentHeight, limit))
            .padding(-2)
            if model.settings.remote.isEmpty {
                Button(say("Connect a Repo…", "Repoyu kur…")) {
                    model.requestedPage = .settings
                    showWindow()
                }
                .buttonStyle(.push())
            }
            HStack {
                Button(say("Open App", "Uygulamayı aç")) { showWindow() }
                    .buttonStyle(.push(height: 24))
                Spacer()
                Button(say("Quit", "Çık")) { NSApp.terminate(nil) }
                    .buttonStyle(.push(height: 24))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(model.versionLine)
                if let ready = model.readyUpdateLine {
                    Text(ready)
                }
            }
            .font(.small)
            .foregroundStyle(Palette.muted)
            .padding(.horizontal, 2)
        }
        .id(model.language)
        .padding(12)
        .frame(width: 360)
        .font(.row)
        .foregroundStyle(Palette.ink)
        .background(Palette.page)
    }

    private func showWindow() {
        dismiss()
        openWindow(id: SyncApp.windowID)
        NSApp.activate(ignoringOtherApps: true)
    }
}
