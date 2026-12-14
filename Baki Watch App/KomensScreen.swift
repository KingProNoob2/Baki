import SwiftUI

/// Komens messages and noticeboard items in one list, newest first, with the system search field.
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
                SkeletonList()
            } else if entries.isEmpty && loadFailed {
                WatchErrorView(message: "Zprávy se nepodařilo načíst") {
                    Task { await loadMessages() }
                }
            } else if entries.isEmpty {
                StateView(systemImage: WatchSection.messages.systemImage, message: "Žádné zprávy")
            } else {
                List(filteredEntries) { entry in
                    NavigationLink {
                        MessageDetailView(message: entry.message)
                            .onAppear { markAsRead(entry) }
                    } label: {
                        messageRow(entry)
                    }
                }
                .overlay {
                    if filteredEntries.isEmpty {
                        StateView(systemImage: "magnifyingglass", message: "Nic nenalezeno")
                    }
                }
                .searchable(text: $searchText, prompt: "Hledat zprávy")
            }
        }
        .sectionScreen(.messages)
        .task {
            await loadMessages()
        }
        .refreshable {
            await loadMessages()
        }
    }

    private func messageRow(_ entry: Entry) -> some View {
        let message = entry.message
        return BakiRow(
            message.senderPersonName ?? (entry.isNotice ? "Nástěnka" : "Zpráva"),
            subtitle: message.title?.nonBlank,
            detail: message.effectiveDateString.map { BakiDate.formatDisplayDate($0) },
            subtitleColor: .primary,
            leading: {
                if message.isUnread {
                    AttentionDot(label: "Nepřečtená")
                }
            },
            trailing: {
                if entry.isNotice {
                    Image(systemName: "pin.fill")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Nástěnka")
                }
            }
        )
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

struct MessageDetailView: View {
    let message: KomensMessage

    @State private var tappedURL: URL?
    @State private var showOpenAlert: Bool = false
    /// The system action: read here, outside the override below, so it really opens the link on the watch.
    @Environment(\.openURL) private var systemOpenURL

    var body: some View {
        let plainText = message.plainText
        let markdownText = breakSentences(cleanHTML(message.text ?? "", preserveLinks: true))

        // Two pages, one under the other: who and when over the start of the message, then the
        // message. The first is a fixed page, so the Digital Crown goes straight on to the second.
        TabView {
            VStack(alignment: .leading, spacing: 6) {
                if let title = message.title?.nonBlank {
                    // Up to three lines, and its full height first: on a fixed page the title
                    // would otherwise be the one to give way when the page runs short.
                    Text(title)
                        .font(.headline)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, 4)
                }

                if let sender = message.senderPersonName?.nonBlank {
                    Label(sender, systemImage: "person")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let dateStr = message.effectiveDateString {
                    Label(BakiDate.formatDisplayDate(dateStr), systemImage: "calendar")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                if plainText.isEmpty {
                    Text("Zpráva nemá žádný text")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .italic()
                } else {
                    // The start of the message fills whatever height is left and fades out
                    // towards the page that holds all of it.
                    Divider()
                        .padding(.top, 4)

                    Text(plainText.replacingOccurrences(of: #"\s*\n\s*"#, with: "\n", options: .regularExpression))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .mask(LinearGradient(
                            stops: [.init(color: .black, location: 0.45), .init(color: .clear, location: 1)],
                            startPoint: .top,
                            endPoint: .bottom
                        ))
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, 4)
            .ignoresSafeArea(edges: .bottom)

            if !plainText.isEmpty {
                ScrollView {
                    Text((try? AttributedString(
                        markdown: markdownText,
                        options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
                    )) ?? AttributedString(breakSentences(plainText)))
                        .font(.body)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 4)
                        .padding(.bottom, 12)
                }
            }
        }
        .tabViewStyle(.verticalPage)
        .sectionBackground(.messages)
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
