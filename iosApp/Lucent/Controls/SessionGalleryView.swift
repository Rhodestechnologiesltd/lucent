import SwiftUI

/// Previews of what was shot, grouped by session (each time Lucent was used).
/// The photos and videos themselves are in the Photos library.
struct SessionGalleryView: View {
    let library: SessionLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var open: Opened?
    @State private var confirmClear = false

    /// What the viewer opens with: every shot, newest first, starting at the tapped one.
    struct Opened: Identifiable {
        let id = UUID()
        let items: [ViewerItem]
        let start: Int
    }


    private let columns = [GridItem(.adaptive(minimum: 104), spacing: 2)]

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20, pinnedViews: []) {
                    section(library.current, isCurrent: true)
                    ForEach(library.past) { session in
                        section(session, isCurrent: false)
                    }
                    Text("Previews only: every photo and video is saved in Photos. Lensora keeps the last \(SessionLibrary.keepSessions) sessions here, on this iPhone only.")
                        .font(.footnote)
                        .foregroundStyle(Palette.quiet)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 24)
                }
                .padding(.top, 8)
            }
            .background(Palette.surround)
            .navigationTitle("Sessions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Clear", role: .destructive) { confirmClear = true }
                        .disabled(library.current.shots.isEmpty && library.past.isEmpty)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .confirmationDialog("Remove all session previews?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Remove previews", role: .destructive) { library.clearAll() }
            } message: {
                Text("Only Lensora's previews are removed. Your photos and videos stay in Photos.")
            }
        }
        .preferredColorScheme(.dark)
        .onAppear { library.loadPast() }
        .fullScreenCover(item: $open) { opened in
            PhotoViewer(library: library, items: opened.items, start: opened.start)
        }
    }

    @ViewBuilder
    private func section(_ session: CameraSession, isCurrent: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(isCurrent ? "Now" : session.title)
                    .font(.system(.headline, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                Spacer()
                Text(session.shots.isEmpty ? "Nothing yet" : session.summary)
                    .font(.system(.footnote).monospacedDigit())
                    .foregroundStyle(Palette.quiet)
            }
            .padding(.horizontal, 16)

            if !session.shots.isEmpty {
                LazyVGrid(columns: columns, spacing: 2) {
                    ForEach(session.shots) { shot in
                        Button {
                            // Swiping stays inside the session that was tapped.
                            let items = session.shots.map { ViewerItem(shot: $0, session: session) }
                            open = Opened(items: items, start: items.firstIndex { $0.shot.id == shot.id } ?? 0)
                        } label: {
                            thumbnail(shot, in: session)
                        }
                        .accessibilityLabel(shot.kind == .video ? "Video" : "Photo")
                        .accessibilityValue(shot.date.formatted(date: .omitted, time: .shortened))
                    }
                }
            }
        }
    }

    private func thumbnail(_ shot: SessionShot, in session: CameraSession) -> some View {
        Color(white: 0.12)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                SessionThumbnail(url: library.thumbnailURL(shot, in: session), revision: library.revision)
            }
            .clipped()
            .overlay(alignment: .bottomLeading) {
                if shot.kind == .video {
                    Image(systemName: "video.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(5)
                        .background(Palette.scrim, in: Circle())
                        .padding(4)
                }
            }
    }
}
