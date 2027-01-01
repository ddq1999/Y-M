import SwiftUI

struct SearchView: View {
    @EnvironmentObject private var sourceService: LenoSourceService
    @EnvironmentObject private var player: AudioPlayerService

    @State private var query = ""
    @State private var selectedSource: String? = nil // nil = all sources
    @State private var onlyLossless = false
    @State private var results: [Song] = []
    @State private var isSearching = false
    @State private var hasSearched = false
    @State private var searchTask: Task<Void, Never>?
    @State private var debounceTask: Task<Void, Never>?
    @State private var recentQueries: [String] = UserDefaults.standard.stringArray(forKey: "ym.recentQueries") ?? []
    @FocusState private var isInputFocused: Bool

    private var displayedResults: [Song] {
        onlyLossless ? results.filter(\.isLossless) : results
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Dedicated inline search bar (works reliably on iPhone & iPad)
                HStack(spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                        TextField("歌曲、歌手、专辑", text: $query)
                            .textFieldStyle(.plain)
                            .submitLabel(.search)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .focused($isInputFocused)
                            .onSubmit {
                                triggerSearchNow()
                            }
                        if !query.isEmpty {
                            Button {
                                query = ""
                                results = []
                                hasSearched = false
                                searchTask?.cancel()
                                debounceTask?.cancel()
                                sourceService.cancelSearch()
                                isSearching = false
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                    Button {
                        triggerSearchNow()
                    } label: {
                        Text("搜索")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(
                                query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                    ? Color.secondary.opacity(0.22)
                                    : Color.accentColor,
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                            )
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 6)

                // Source & Quality filter bar
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        sourceChip(id: nil, title: "全部音源")
                        ForEach(sourceService.sources.filter(\.available)) { src in
                            sourceChip(id: src.id, title: src.name)
                        }
                        Divider().frame(height: 16)
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) { onlyLossless.toggle() }
                        } label: {
                            Label("仅无损", systemImage: "waveform.circle")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(
                                    onlyLossless ? Color.accentColor : Color.secondary.opacity(0.12),
                                    in: Capsule()
                                )
                                .foregroundStyle(onlyLossless ? .white : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                }

                if isSearching {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text(sourceService.searchProgressText.isEmpty ? "正在多源聚合搜索…" : sourceService.searchProgressText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        if !results.isEmpty {
                            Text("已找到 \(results.count) 首")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        Button("停止") {
                            sourceService.cancelSearch()
                            searchTask?.cancel()
                            isSearching = false
                        }
                        .font(.caption.weight(.semibold))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                }

                if displayedResults.isEmpty && !isSearching {
                    if !hasSearched && !recentQueries.isEmpty {
                        recentSearchSection
                    } else {
                        VStack(spacing: 12) {
                            ContentUnavailableView(
                                hasSearched ? (onlyLossless && !results.isEmpty ? "无符合「仅无损」的歌曲" : "没有找到相关歌曲") : "搜索歌曲、歌手或专辑",
                                systemImage: hasSearched ? "music.note" : "magnifyingglass",
                                description: Text(
                                    sourceService.isReady
                                        ? (hasSearched ? "可关闭「仅无损」、切换音源或更换关键词重试" : "输入关键词后点「搜索」或回车，支持酷我、网易云、酷狗、QQ 与音乐库")
                                        : (sourceService.lastError ?? "音源尚未就绪")
                                )
                            )
                            if hasSearched && !sourceService.lastSearchDiag.isEmpty && results.isEmpty {
                                Text(sourceService.lastSearchDiag)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                                    .textSelection(.enabled)
                                    .padding(.horizontal, 24)
                                    .padding(.bottom, 20)
                            }
                        }
                    }
                } else {
                    List {
                        ForEach(displayedResults, id: \.uid) { song in
                            SongRowView(song: song, isActive: player.currentSong?.uid == song.uid) {
                                player.play(song: song, inQueue: displayedResults)
                            }
                        }
                        Color.clear.frame(height: 110).listRowSeparator(.hidden)
                    }
                    .listStyle(.plain)
                    .scrollDismissesKeyboard(.immediately)
                }
            }
            .navigationTitle("搜索")
            .onChange(of: query) { _, newValue in
                debounceTask?.cancel()
                let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    hasSearched = false
                    return
                }
                debounceTask = Task {
                    try? await Task.sleep(for: .milliseconds(700))
                    guard !Task.isCancelled else { return }
                    await MainActor.run {
                        runSearch()
                    }
                }
            }
            .onAppear {
                consumePendingSearch()
            }
            .onChange(of: sourceService.pendingSearchKeyword) { _, _ in
                consumePendingSearch()
            }
        }
    }

    private var recentSearchSection: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("最近搜索")
                        .font(.headline)
                    Spacer()
                    Button("清空") {
                        recentQueries.removeAll()
                        UserDefaults.standard.removeObject(forKey: "ym.recentQueries")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 10)], alignment: .leading, spacing: 10) {
                    ForEach(recentQueries, id: \.self) { kw in
                        Button {
                            query = kw
                            triggerSearchNow()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "clock")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Text(kw)
                                    .font(.subheadline)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(18)
        }
    }

    private func consumePendingSearch() {
        guard let kw = sourceService.pendingSearchKeyword, !kw.isEmpty else { return }
        sourceService.pendingSearchKeyword = nil
        query = kw
        triggerSearchNow()
    }

    private func sourceChip(id: String?, title: String) -> some View {
        let isSelected = selectedSource == id
        return Button {
            selectedSource = id
            if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                triggerSearchNow()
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

    private func triggerSearchNow() {
        debounceTask?.cancel()
        isInputFocused = false
        runSearch()
    }

    private func saveRecent(_ kw: String) {
        var list = recentQueries.filter { $0 != kw }
        list.insert(kw, at: 0)
        if list.count > 12 { list = Array(list.prefix(12)) }
        recentQueries = list
        UserDefaults.standard.set(list, forKey: "ym.recentQueries")
    }

    private func runSearch() {
        let kw = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kw.isEmpty else { return }
        saveRecent(kw)
        searchTask?.cancel()
        sourceService.cancelSearch()
        results = []
        isSearching = true
        hasSearched = true
        let target = selectedSource.map { [$0] }
        searchTask = Task {
            await sourceService.searchIncremental(keyword: kw, sourceIDs: target, limitPerSource: 20) { batch in
                guard !Task.isCancelled else { return }
                self.results.append(contentsOf: batch)
            }
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self.isSearching = false
            }
        }
    }
}
