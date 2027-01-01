import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var sourceService: LenoSourceService
    @EnvironmentObject private var player: AudioPlayerService
    @EnvironmentObject private var downloads: DownloadManager
    @State private var diagText: String = ""
    @State private var isTestingDiag = false
    @State private var cacheSizeRefresh = 0

    var body: some View {
        NavigationStack {
            Form {
                Section("音源模块热更新") {
                    LabeledContent("当前版本", value: "v\(sourceService.pluginVersion) (ABI \(sourceService.pluginABI))")
                    LabeledContent("状态", value: sourceService.isReady ? "正常运行" : "未就绪")

                    if let err = sourceService.lastError {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }

                    if let notice = sourceService.updateNotice {
                        Text(notice)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Button {
                        Task { await sourceService.checkForUpdates(autoInstall: false) }
                    } label: {
                        HStack {
                            Label("检查上游更新", systemImage: "arrow.clockwise")
                            Spacer()
                            if sourceService.isCheckingUpdate { ProgressView().controlSize(.small) }
                        }
                    }
                    .disabled(sourceService.isCheckingUpdate)

                    if let newVer = sourceService.updateAvailableVersion {
                        Button {
                            Task { await sourceService.performUpdateNow() }
                        } label: {
                            Label("立即热更新到 v\(newVer)", systemImage: "arrow.down.app.fill")
                                .foregroundStyle(Color.accentColor)
                        }
                        .disabled(sourceService.isCheckingUpdate)
                    }

                    if sourceService.hasBackup {
                        Button {
                            Task { await sourceService.rollbackToBackup() }
                        } label: {
                            Label("回滚到上一版本", systemImage: "arrow.uturn.backward")
                        }
                    }
                }

                Section("已加载音源") {
                    if sourceService.sources.isEmpty {
                        Text("暂无可用音源")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(sourceService.sources) { src in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(src.name)
                                    if !src.note.isEmpty {
                                        Text(src.note)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Image(systemName: src.available ? "checkmark.circle.fill" : "xmark.circle")
                                    .foregroundStyle(src.available ? .green : .secondary)
                            }
                        }
                    }
                }

                Section("播放与歌词") {
                    Picker("歌词显示", selection: $player.lyricMode) {
                        ForEach(LyricMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    Stepper(
                        String(format: "全局歌词补偿：%+.1f 秒", player.globalLyricOffset),
                        value: $player.globalLyricOffset,
                        in: -2.0...2.0,
                        step: 0.1
                    )
                    LabeledContent("后台音频模式", value: player.audioSessionCategoryName.contains("Playback") ? "已激活 (Playback)" : player.audioSessionCategoryName)
                }

                Section("存储空间") {
                    LabeledContent("离线音频占用", value: ByteCountFormatter.string(fromByteCount: downloads.totalCacheBytes(), countStyle: .file))
                    LabeledContent("流媒体播放缓存", value: ByteCountFormatter.string(fromByteCount: StreamCacheManager.shared.totalCacheBytes(), countStyle: .file))
                        .id(cacheSizeRefresh)
                    Button(role: .destructive) {
                        StreamCacheManager.shared.clearCache()
                        cacheSizeRefresh += 1
                        downloads.toastMessage = "已清理流媒体缓存"
                    } label: {
                        Label("清理播放缓存", systemImage: "trash")
                    }
                }

                Section("网络与音源诊断") {
                    Button {
                        isTestingDiag = true
                        diagText = "正在测试酷我搜索…"
                        Task {
                            let res = await sourceService.runDiagnostic()
                            await MainActor.run {
                                diagText = res
                                isTestingDiag = false
                            }
                        }
                    } label: {
                        HStack {
                            Label("测试搜索连通性（晴天）", systemImage: "stethoscope")
                            Spacer()
                            if isTestingDiag { ProgressView().controlSize(.small) }
                        }
                    }
                    .disabled(isTestingDiag)

                    if !diagText.isEmpty {
                        Text(diagText)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }

                Section("关于 Y M") {
                    LabeledContent("版本", value: appVersionDisplay)
                    LabeledContent("最低系统", value: "iOS / iPadOS 18.0")
                    Text("音源模块复用自开源项目 LenoMusic / LenoMusicSources（cheng8214），通过内嵌 LenoLang 纯 C 虚拟机加载与热更新。仅供个人学习与已购内容管理使用。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section { Color.clear.frame(height: 80) }
                    .listRowBackground(Color.clear)
            }
            .navigationTitle("设置")
        }
    }

    private var appVersionDisplay: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "v\(short) (\(build))"
    }
}
