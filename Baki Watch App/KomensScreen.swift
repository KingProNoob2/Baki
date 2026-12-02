import SwiftUI

/// Komens and the noticeboard in one list, each message tagged with where it came from.
struct KomensScreen: View {
    private struct Entry: Identifiable {
        var message: KomensMessage
        let isNotice: Bool
        var id: String { (isNotice ? "n-" : "k-") + message.id }

        /// Both sources in one list, newest first.
        static func merged(received: [KomensMessage]?, notices: [KomensMessage]?) -> [Entry] {
            ((received ?? []).map { Entry(message: $0, isNotice: false) }
                + (notices ?? []).map { Entry(message: $0, isNotice: true) })
                .sorted { ($0.message.parsedDate ?? .distantPast) > ($1.message.parsedDate ?? .distantPast) }
        }
    }

    @State private var entries: [Entry]
    @State private var isLoading: Bool = false
    @State private var loaded: Bool
    @State private var loadFailed: Bool = false
    @State private var searchText: String = ""

    private var trimmedQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredEntries: [Entry] {
        guard !trimmedQuery.isEmpty else { return entries }
        return entries.filter { entry in
            let message = entry.message
            let kind = entry.isNotice ? "Nástěnka" : "Komens"
            return message.senderName?.localizedStandardContains(trimmedQuery) == true
                || message.title?.localizedStandardContains(trimmedQuery) == true
                || kind.localizedStandardContains(trimmedQuery)
                || message.plainText.localizedStandardContains(trimmedQuery)
        }
    }

    init() {
        let received = BakiClient.shared.cachedMessages(type: .received)
        let notices = BakiClient.shared.cachedMessages(type: .noticeboard)
        _entries = State(initialValue: Entry.merged(received: received, notices: notices))
        _loaded = State(initialValue: received != nil || notices != nil)
    }

    var body: some View {
        Group {
            if entries.isEmpty && (!loaded || isLoading) {
                MessagesSkeleton()
            } else if entries.isEmpty && loadFailed {
                WatchErrorView(message: "Zprávy se nepodařilo načíst") {
                    Task { await loadMessages() }
                }
            } else if entries.isEmpty {
                Text("Žádné zprávy")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !trimmedQuery.isEmpty && filteredEntries.isEmpty {
                VStack(spacing: 6) {
                    Spacer(minLength: 4)

                    Image(systemName: "magnifyingglass")
                        .font(.title3)
                        .foregroundStyle(.secondary)

                    Text("Nic nenalezeno")
                        .font(.headline)

                    Text("„\(trimmedQuery)“")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    Spacer(minLength: 8)

                    Button("Zrušit hledání") {
                        withAnimation {
                            searchText = ""
                        }
                    }
                    .controlSize(.small)
                }
                .padding(.top, 55)
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    if !trimmedQuery.isEmpty {
                        Section {
                            ForEach(filteredEntries) { entry in
                                entryLink(entry)
                            }
                        } header: {
                            HStack(spacing: 6) {
                                TextFieldLink(prompt: Text("Hledat zprávy")) {
                                    HStack(spacing: 4) {
                                        Image(systemName: "magnifyingglass")
                                        Text(trimmedQuery)
                                            .lineLimit(1)
                                    }
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                } onSubmit: { text in
                                    withAnimation {
                                        searchText = text.trimmingCharacters(in: .whitespacesAndNewlines)
                                    }
                                }
                                .buttonStyle(.plain)

                                Spacer()

                                Button {
                                    withAnimation {
                                        searchText = ""
                                    }
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Zrušit hledání")
                            }
                            .padding(.horizontal, 2)
                            .padding(.bottom, 2)
                            .textCase(nil)
                        }
                    } else {
                        ForEach(filteredEntries) { entry in
                            entryLink(entry)
                        }
                    }
                }
                .padding(.top, 60)
            }
        }
        .bakiHeader("Komens")
        .toolbar {
            if !entries.isEmpty || !trimmedQuery.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    TextFieldLink(prompt: Text("Hledat zprávy")) {
                        Image(systemName: "magnifyingglass")
                    } onSubmit: { text in
                        withAnimation {
                            searchText = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                    }
                    .tint(trimmedQuery.isEmpty ? nil : .blue)
                    .accessibilityLabel("Hledat zprávy")
                }
            }
        }
        .task {
            await loadMessages()
        }
        .refreshable {
            await loadMessages()
        }
    }

    private func entryLink(_ entry: Entry) -> some View {
        NavigationLink {
            MessageDetailView(message: entry.message)
                .onAppear { markAsRead(entry) }
        } label: {
            messageRow(entry)
        }
    }

    private func messageRow(_ entry: Entry) -> some View {
        let message = entry.message
        let tint: Color = entry.isNotice ? .orange : .blue
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                if let sender = message.senderName {
                    Text(sender)
                        .font(.headline)
                        .lineLimit(1)
                }
                Spacer(minLength: 2)
                Text(entry.isNotice ? "Nástěnka" : "Komens")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(tint)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(tint.opacity(0.2), in: Capsule())
                if message.isUnread {
                    Circle()
                        .fill(Color.blue)
                        .frame(width: 8, height: 8)
                }
            }

            if let title = message.title?.nonBlank {
                Text(title)
                    .font(.subheadline)
                    .lineLimit(1)
            }

            if let dateStr = message.effectiveDateString {
                Text(BakiDate.formatDisplayDate(dateStr))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func markAsRead(_ entry: Entry) {
        let message = entry.message
        guard !entry.isNotice,
              message.read == false,
              let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        // Optimistic: the row stays read even if the request fails.
        entries[index].message.read = true
        Task { try? await BakiClient.shared.markMessageAsRead(message) }
    }

    private func loadMessages() async {
        isLoading = true
        defer { isLoading = false }
        async let fetchedReceived = try? BakiClient.shared.fetchMessages(type: .received)
        async let fetchedNotices = try? BakiClient.shared.fetchMessages(type: .noticeboard)
        let (received, notices) = await (fetchedReceived, fetchedNotices)
        guard !Task.isCancelled else { return }
        loaded = true
        if received != nil || notices != nil {
            entries = Entry.merged(received: received, notices: notices)
            loadFailed = false
        } else if entries.isEmpty {
            loadFailed = true
        }
    }
}

struct MessagesSkeleton: View {
    var body: some View {
        List {
            ForEach(0..<4, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 4) {
                        Text("Mgr. Jan Novák")
                            .font(.headline)
                            .lineLimit(1)
                        Spacer(minLength: 2)
                        Text("Komens")
                            .font(.system(size: 10, weight: .semibold))
                            .fixedSize()
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.blue.opacity(0.2), in: Capsule())
                    }

                    Text("Informace k organizaci výuky")
                        .font(.subheadline)
                        .lineLimit(1)

                    Text("7. 10. 2026")
                        .font(.caption2)
                }
            }
        }
        .padding(.top, 60)
        .skeletonPulse()
    }
}

struct MessageDetailView: View {
    let message: KomensMessage

    @State private var tappedURL: URL?
    @State private var showOpenAlert: Bool = false
    /// The system action: read here, outside the override below, so it really opens the link on the watch.
    @Environment(\.openURL) private var systemOpenURL

    var body: some View {
        let plainText = message.plainText
        let markdownText = breakSentences(cleanHTML(message.text ?? "", preserveLinks: true))

        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    if let title = message.title?.nonBlank {
                        Text(title)
                            .font(.headline)
                            .bold()
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if let sender = message.senderName {
                        HStack(spacing: 5) {
                            Image(systemName: "person.circle.fill")
                                .foregroundStyle(.blue)
                            Text(sender)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }

                    if let dateStr = message.effectiveDateString {
                        HStack(spacing: 5) {
                            Image(systemName: "calendar")
                                .foregroundStyle(.secondary)
                            Text(BakiDate.formatDisplayDate(dateStr))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Divider()

                if !plainText.isEmpty {
                    Text((try? AttributedString(
                        markdown: markdownText,
                        options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
                    )) ?? AttributedString(breakSentences(plainText)))
                        .font(.body)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Zpráva nemá žádný text")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .italic()
                }
            }
            .padding(.horizontal, 4)
            .padding(.bottom, 12)
        }
        .environment(\.openURL, OpenURLAction { url in
            guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
                return .systemAction
            }
            // Offer the web link to the phone (Handoff) and ask whether to open it here instead.
            tappedURL = url
            PhoneLinkManager.shared.openOnPhone(url)
            showOpenAlert = true
            return .handled
        })
        .alert("Odkaz zprávy", isPresented: $showOpenAlert) {
            Button("Otevřít na hodinkách") {
                if let url = tappedURL {
                    systemOpenURL(url)
                }
            }
            Button("Zavřít", role: .cancel) {}
        } message: {
            if let url = tappedURL {
                Text("\(url.host ?? url.absoluteString)\n\nPro otevření na iPhonu otevřete přepínač aplikací (přejetím zdola nahoru) a dole klepněte na Safari banner.")
            } else {
                Text("Pro otevření na iPhonu otevřete přepínač aplikací a dole klepněte na Safari banner.")
            }
        }
        .onChange(of: showOpenAlert) { _, isPresented in
            if !isPresented {
                stopHandoff()
            }
        }
        .onDisappear {
            stopHandoff()
        }
    }

    private func stopHandoff() {
        tappedURL = nil
        PhoneLinkManager.shared.stopHandoff()
    }
}

private enum HTMLCleaner {
    static let anchorRegex = try? NSRegularExpression(
        pattern: "<a\\s+[^>]*href=[\"']([^\"']*)[\"'][^>]*>(.*?)</a>",
        options: [.caseInsensitive, .dotMatchesLineSeparators]
    )

    static let replacements: [(regex: NSRegularExpression, template: String)] = [
        ("(?i)<br\\s*/?>", "\n"),
        ("(?i)</p>|</div>|</tr>", "\n\n"),
        ("(?i)<li[^>]*>", "\n• "),
        ("<[^>]+>", "")
    ].compactMap { pattern, template in
        (try? NSRegularExpression(pattern: pattern)).map { ($0, template) }
    }

    static let excessNewlines = try? NSRegularExpression(pattern: "\n{3,}")
    static let numericEntity = try? NSRegularExpression(pattern: "&#(x[0-9a-fA-F]+|[0-9]+);")

    static let entities: [(String, String)] = [
        ("&nbsp;", " "), ("&shy;", ""), ("&lt;", "<"), ("&gt;", ">"),
        ("&quot;", "\""), ("&apos;", "'"), ("&#39;", "'"),
        ("&bdquo;", "„"), ("&ldquo;", "“"), ("&rdquo;", "”"),
        ("&lsquo;", "‘"), ("&rsquo;", "’"), ("&laquo;", "«"), ("&raquo;", "»"),
        ("&ndash;", "–"), ("&mdash;", "—"), ("&hellip;", "…"),
        ("&bull;", "•"), ("&copy;", "©"), ("&euro;", "€"),
        ("&amp;", "&")
    ]

    static let sentenceBreak = try? NSRegularExpression(
        pattern: "(?<!\\b(?:Mgr|Ing|Bc|Dr|Prof|MUDr|JUDr|PhDr|RNDr|Ph|tzv|apod|atd|př|tj|např|resp))(?<!\\b\\d{1,2})([.!?…])[ \\t]+(?=\\p{Lu})"
    )

    static func replace(_ regex: NSRegularExpression?, in text: String, with template: String) -> String {
        guard let regex else { return text }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
    }

    static func decodeEntities(_ input: String) -> String {
        guard input.contains("&") else { return input }
        var text = input
        for (entity, replacement) in entities {
            text = text.replacingOccurrences(of: entity, with: replacement)
        }
        if let regex = numericEntity, text.contains("&#") {
            let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
            for match in matches.reversed() {
                guard let fullRange = Range(match.range, in: text),
                      let codeRange = Range(match.range(at: 1), in: text) else { continue }
                let token = text[codeRange]
                let codePoint: UInt32?
                if token.first == "x" || token.first == "X" {
                    codePoint = UInt32(token.dropFirst(), radix: 16)
                } else {
                    codePoint = UInt32(token, radix: 10)
                }
                if let cp = codePoint, let scalar = UnicodeScalar(cp) {
                    text.replaceSubrange(fullRange, with: String(scalar))
                }
            }
        }
        return text
    }

    static func convertAnchors(_ html: String, preserveLinks: Bool) -> (text: String, preservedLinks: [(token: String, markdown: String)]) {
        guard let regex = anchorRegex, html.range(of: "<a", options: .caseInsensitive) != nil else {
            return (html, [])
        }
        var result = html
        var preservedLinks: [(token: String, markdown: String)] = []
        let matches = regex.matches(in: result, range: NSRange(result.startIndex..., in: result))
        for match in matches.reversed() {
            guard let fullRange = Range(match.range, in: result),
                  let hrefRange = Range(match.range(at: 1), in: result),
                  let bodyRange = Range(match.range(at: 2), in: result) else { continue }
            let rawHref = decodeEntities(String(result[hrefRange])).trimmingCharacters(in: .whitespacesAndNewlines)
            var label = String(result[bodyRange])
            for (tagRegex, template) in replacements {
                label = replace(tagRegex, in: label, with: template)
            }
            label = decodeEntities(label)
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if preserveLinks, !rawHref.isEmpty {
                let safeLabel = (label.isEmpty ? rawHref : label)
                    .replacingOccurrences(of: "[", with: "\\[")
                    .replacingOccurrences(of: "]", with: "\\]")
                let token = "\u{E000}BAKILINK_\(preservedLinks.count)\u{E001}"
                preservedLinks.append((token, "[\(safeLabel)](<\(rawHref)>)"))
                result.replaceSubrange(fullRange, with: token)
            } else {
                result.replaceSubrange(fullRange, with: label.isEmpty ? rawHref : label)
            }
        }
        return (result, preservedLinks)
    }
}

func cleanHTML(_ html: String, preserveLinks: Bool = false) -> String {
    guard !html.isEmpty else { return "" }
    let converted = HTMLCleaner.convertAnchors(html, preserveLinks: preserveLinks)
    var text = converted.text

    for (regex, template) in HTMLCleaner.replacements {
        text = HTMLCleaner.replace(regex, in: text, with: template)
    }

    text = HTMLCleaner.decodeEntities(text)
    text = HTMLCleaner.replace(HTMLCleaner.excessNewlines, in: text, with: "\n\n")

    for (token, markdown) in converted.preservedLinks {
        text = text.replacingOccurrences(of: token, with: markdown)
    }

    return text.trimmingCharacters(in: .whitespacesAndNewlines)
}

func breakSentences(_ text: String) -> String {
    HTMLCleaner.replace(HTMLCleaner.sentenceBreak, in: text, with: "$1\n\n")
}
