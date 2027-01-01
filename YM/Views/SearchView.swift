import SwiftUI

struct SearchView: View {
    @EnvironmentObject private var sourceService: LenoSourceService
    @EnvironmentObject private var player: AudioPlayerService

    @State private var query = ""
    @State private var selectedSource: String? = nil // nil = all sources
    @State private var results: [Song] = []
    @State private var isSearching = false
    @State private var filterText = ""
    @State private var searchTask: Task<Void, Never>?

    private var filteredResults: [Song] {
        let f = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !f.isEmpty else { return results }
        return results.filter {
            $0.name.lowercased().contains(f) ||
            $0.artist.lowercased().contains(f) ||
            $0.album.lowercased().contains(f)
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Source filter bar
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        sourceChip(id: nil, title: "全部音源")
                        ForEach(sourceService.sources.filter(\.available)) { src in
                            sourceChip(id: src.id, title: src.name)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                }

                if isSearching {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("正在多源聚合搜索…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("停止") {
                            sourceService.cancelSearch()
                            searchTask?.cancel()
                            isSearching = false
                        }
                        .font(.subheadline.weight(.medium))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                }

                if results.isEmpty && !isSearching {
                    ContentUnavailableView(
                        query.isEmpty ? "搜索歌曲、歌手或专辑" : "没有找到相关歌曲",
                        systemImage: query.isEmpty ? "magnifyingglass" : "music.note",
                        description: Text(sourceService.isReady ? "支持酷我、网易云、酷狗、QQ 与音乐库聚合搜索" : (sourceService.lastError ?? "音源尚未就绪"))
                    )
                } else {
                    List {
                        ForEach(filteredResults) { song in
                            SongRowView(song: song, isActive: player.currentSong?.uid == song.uid) {
                                player.play(song: song, inQueue: filteredResults)
                            }
                        }
                        Color.clear.frame(height: 100).listRowSeparator(.hidden)
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("搜索")
            .searchable(text: $query, prompt: "歌曲、歌手、专辑")
            .onSubmit(of: .search) { runSearch() }
            .onReceive(NotificationCenter.default.publisher(for: .ymQuickSearch)) { note in
                if let kw = note.object as? String {
                    query = kw
                    runSearch()
                }
            }
        }
    }

    private func sourceChip(id: String?, title: String) -> some View {
        let isSelected = selectedSource == id
        return Button {
            selectedSource = id
            if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                runSearch()
            }
        } label: {
            Text(title)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    isSelected ? Color.accentColor : Color.secondary.opacity(0.12),
                    in: Capsule()
                )
                .foregroundStyle(isSelected ? .white : .primary)
        }
        .buttonStyle(.plain)
    }

    private func runSearch() {
        let kw = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kw.isEmpty else { return }
        searchTask?.cancel()
        sourceService.cancelSearch()
        isSearching = true
        let target = selectedSource.map { [$0] }
        searchTask = Task {
            let found = await sourceService.search(keyword: kw, sourceIDs: target, limitPerSource: 20)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self.results = found
                self.isSearching = false
            }
        }
    }
}
