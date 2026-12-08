import ChainCore
import OSLog
import SwiftUI

/// Debug sheet (Debug and TestFlight builds, see `DebugTools`) for diagnosing a playtest on the phone itself:
/// - **Distances**: every pair of players and what each side measured in the
///   last finished detection attempt (`DetectionState.reports`).
/// - **Logs**: this app's own log entries (subsystem `com.chainofcommand.app`)
///   since launch, read back with `OSLogStore`. iOS doesn't keep `.debug`
///   messages in memory on a device, so only info level and above show up.
struct DebugLogView: View {
    enum Tab: Hashable { case distances, logs }

    /// The room, read live so the distances update after each attempt.
    let room: () -> RoomState?

    @Environment(\.dismiss) private var dismiss
    @State private var tab: Tab = .distances
    @State private var entries: [Entry] = []
    @State private var isLoading = true
    @State private var loadError: String?
    @State private var search = ""

    struct Entry: Identifiable, Sendable {
        let id: Int
        let date: Date
        let level: String
        let category: String
        let message: String

        var line: String {
            "\(date.formatted(.dateTime.hour().minute().second().secondFraction(.fractional(3)))) [\(category)] \(level) \(message)"
        }
    }

    private var filtered: [Entry] {
        guard !search.isEmpty else { return entries }
        return entries.filter { $0.line.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        NavigationStack {
            Group {
                switch tab {
                case .distances: DetectionDistancesView(diagnostics: room().flatMap(DetectionDiagnostics.init(room:)))
                case .logs: logs
                }
            }
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        Picker("View", selection: $tab) {
                            Text("Distances").tag(Tab.distances)
                            Text("Logs").tag(Tab.logs)
                        }
                        .pickerStyle(.segmented)
                        .fixedSize()
                    }
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
    }

    private var logs: some View {
        logContent
                .searchable(text: $search, prompt: "Filter")
                .toolbar {
                    ToolbarItemGroup(placement: .primaryAction) {
                        ShareLink(item: filtered.map(\.line).joined(separator: "\n")) {
                            Label("Share", systemImage: "square.and.arrow.up")
                        }
                        .disabled(filtered.isEmpty)
                        Button("Refresh", systemImage: "arrow.clockwise") {
                            Task { await load() }
                        }
                    }
                }
                .task { await load() }
    }

    @ViewBuilder private var logContent: some View {
        if isLoading && entries.isEmpty {
            ProgressView("Reading logs…")
        } else if let loadError {
            ContentUnavailableView("Couldn't read logs", systemImage: "exclamationmark.triangle", description: Text(loadError))
        } else if filtered.isEmpty {
            ContentUnavailableView(
                search.isEmpty ? "No log entries yet" : "No matches",
                systemImage: "doc.text.magnifyingglass"
            )
        } else {
            ScrollViewReader { proxy in
                List(filtered) { entry in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(entry.date.formatted(.dateTime.hour().minute().second()))
                            Text(entry.category).bold()
                            Text(entry.level).foregroundStyle(color(for: entry.level))
                        }
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        Text(entry.message)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                    }
                    .id(entry.id)
                }
                .listStyle(.plain)
                .onAppear { proxy.scrollTo(filtered.last?.id, anchor: .bottom) }
                .onChange(of: entries.count) { proxy.scrollTo(filtered.last?.id, anchor: .bottom) }
            }
        }
    }

    private func color(for level: String) -> Color {
        switch level {
        case "ERROR", "FAULT": .red
        case "NOTICE": .orange
        default: .secondary
        }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            entries = try await Task.detached(priority: .userInitiated) { try Self.readEntries() }.value
            loadError = nil
        } catch {
            loadError = error.localizedDescription
        }
    }

    /// Reads this process's entries for the app's subsystem. Slow enough
    /// (hundreds of ms) to keep off the main actor.
    nonisolated private static func readEntries() throws -> [Entry] {
        let store = try OSLogStore(scope: .currentProcessIdentifier)
        let predicate = NSPredicate(format: "subsystem == %@", "com.chainofcommand.app")
        return try store.getEntries(matching: predicate)
            .compactMap { $0 as? OSLogEntryLog }
            .enumerated()
            .map { index, log in
                Entry(
                    id: index,
                    date: log.date,
                    level: levelName(log.level),
                    category: log.category,
                    message: log.composedMessage
                )
            }
    }

    nonisolated private static func levelName(_ level: OSLogEntryLog.Level) -> String {
        switch level {
        case .debug: "DEBUG"
        case .info: "INFO"
        case .notice: "NOTICE"
        case .error: "ERROR"
        case .fault: "FAULT"
        default: "LOG"
        }
    }
}

/// The Distances tab: what each player reported, then every pair.
private struct DetectionDistancesView: View {
    let diagnostics: DetectionDiagnostics?

    var body: some View {
        if let d = diagnostics {
            List {
                Section {
                    ForEach(d.players) { player in
                        HStack {
                            Text(player.name)
                            Spacer()
                            Text(reportText(player.report))
                                .foregroundStyle(player.report == .unsupported || player.report == .none ? .red : .secondary)
                        }
                        .font(.subheadline)
                    }
                } header: {
                    Text("Attempt \(d.attemptId) · \(d.status.rawValue) · \(d.missingPairs) missing")
                }
                Section("Pairs (median distance as measured by each side)") {
                    ForEach(d.pairs) { pair in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text("\(pair.first.name) ↔ \(pair.second.name)").bold()
                                Spacer()
                                Text(pair.meters.map(Self.meters) ?? "no measurement")
                                    .foregroundStyle(pair.meters == nil ? .red : .primary)
                            }
                            Text("\(direction(pair.first, pair.second, pair.firstToSecond))   \(direction(pair.second, pair.first, pair.secondToFirst))")
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        } else {
            ContentUnavailableView(
                "No finished attempt",
                systemImage: "dot.radiowaves.left.and.right",
                description: Text("Distances appear here when a detection attempt completes or fails.")
            )
        }
    }

    private static func meters(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(2))) + " m"
    }

    private func direction(_ from: DetectionDiagnostics.Player, _ to: DetectionDiagnostics.Player,
                           _ reading: DetectionDiagnostics.Pair.Reading?) -> String {
        let value = reading.map { "\(Self.meters($0.meters)) ×\($0.samples)" } ?? "—"
        return "\(from.name.prefix(6))→\(to.name.prefix(6)) \(value)"
    }

    private func reportText(_ report: DetectionDiagnostics.Player.Report) -> String {
        switch report {
        case .measured(let peers): "measured \(peers) peer\(peers == 1 ? "" : "s")"
        case .unsupported: "supported=false"
        case .none: "no report"
        }
    }
}

#Preview { DebugLogView(room: { nil }) }
