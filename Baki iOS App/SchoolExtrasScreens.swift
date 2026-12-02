import SwiftUI
import CoreImage
import CoreImage.CIFilterBuiltins
#if os(iOS)
import SafariServices
import UIKit
#else
import AppKit
#endif

// MARK: - Shared Helpers

enum ClassFundLogic {
    private static let currencyFormatter: NumberFormatter = {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "cs_CZ")
        f.numberStyle = .currency
        f.currencyCode = "CZK"
        f.maximumFractionDigits = 2
        return f
    }()

    static func formatCZK(_ amount: Double) -> String {
        currencyFormatter.string(from: NSNumber(value: amount)) ?? String(format: "%.2f Kč", amount)
    }

    static func formatMonth(_ rawDate: String) -> String {
        BakiDate.parse(rawDate).map { BakiDate.czechMonth($0) } ?? rawDate
    }

    /// Each month with its transactions whose description matches `query`; months without a match
    /// are left out.
    static func filter(_ months: [ClassFundMonth], query: String) -> [(month: ClassFundMonth, items: [ClassFundItem])] {
        guard let query = query.nonEmptyTrimmed else {
            return months.map { ($0, $0.items) }
        }
        return months.compactMap { month in
            let items = month.items.filter { $0.description.localizedStandardContains(query) }
            return items.isEmpty ? nil : (month, items)
        }
    }

    static func czechAccountToIBAN(_ rawAccount: String) -> String? {
        let cleaned = rawAccount
            .replacingOccurrences(of: " ", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
        if cleaned.hasPrefix("CZ"), cleaned.count == 24 {
            return cleaned
        }

        let parts = cleaned.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let bankRaw = String(parts[1])
        guard bankRaw.count <= 4, !bankRaw.isEmpty, bankRaw.allSatisfy(\.isNumber) else { return nil }
        let bank = String(repeating: "0", count: 4 - bankRaw.count) + bankRaw

        let accountParts = String(parts[0]).split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let prefixRaw: String
        let numberRaw: String
        if accountParts.count == 2 {
            prefixRaw = String(accountParts[0])
            numberRaw = String(accountParts[1])
        } else {
            prefixRaw = ""
            numberRaw = String(parts[0])
        }
        guard prefixRaw.count <= 6, prefixRaw.allSatisfy(\.isNumber),
              numberRaw.count <= 10, !numberRaw.isEmpty, numberRaw.allSatisfy(\.isNumber) else {
            return nil
        }

        let prefix = String(repeating: "0", count: 6 - prefixRaw.count) + prefixRaw
        let number = String(repeating: "0", count: 10 - numberRaw.count) + numberRaw
        let bban = bank + prefix + number
        let numericForMod = bban + "123500"

        var remainder = 0
        for ch in numericForMod {
            guard let digit = ch.wholeNumberValue else { return nil }
            remainder = (remainder * 10 + digit) % 97
        }
        let check = 98 - remainder
        return String(format: "CZ%02d%@", check, bban)
    }

    static func spaydString(for info: ClassFundPaymentInfo) -> String? {
        guard let rawAccount = info.bankAccount,
              let iban = czechAccountToIBAN(rawAccount) else {
            return nil
        }
        var components = ["SPD*1.0", "ACC:\(iban)"]
        if let amount = info.amount, amount > 0 {
            components.append(String(format: "AM:%.2f", locale: Locale(identifier: "en_US_POSIX"), amount))
        }
        components.append("CC:CZK")
        if let vs = info.variableSymbol?.nonEmptyTrimmed {
            let digits = vs.filter(\.isNumber)
            if !digits.isEmpty { components.append("X-VS:\(digits)") }
        }
        if let ss = info.specificSymbol?.nonEmptyTrimmed {
            let digits = ss.filter(\.isNumber)
            if !digits.isEmpty { components.append("X-SS:\(digits)") }
        }
        if let msg = info.message?.nonEmptyTrimmed {
            let safeMsg = msg.replacingOccurrences(of: "*", with: " ")
            components.append("MSG:\(String(safeMsg.prefix(60)))")
        }
        return components.joined(separator: "*")
    }

    static func makeQRCodeCGImage(from string: String) -> CGImage? {
        guard let data = string.data(using: .utf8) else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = data
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        let context = CIContext()
        return context.createCGImage(scaled, from: scaled.extent)
    }
}

enum WebModulesLogic {
    static func flatten(_ response: WebModulesResponse) -> [WebModuleItem] {
        var items: [WebModuleItem] = []
        var seenUrls = Set<String>()

        func appendIfValid(_ item: WebModuleItem) {
            if let url = item.url?.nonEmptyTrimmed, seenUrls.insert(url).inserted {
                items.append(item)
            }
            for sub in item.subMenu ?? [] {
                appendIfValid(sub)
            }
        }

        if let dashboard = response.dashboard {
            appendIfValid(dashboard)
        }
        for module in response.webModules {
            appendIfValid(module)
        }
        return items
    }
}

struct PresentedWebURL: Identifiable {
    let id = UUID()
    let url: URL
}

private extension Result where Failure == Error {
    /// The outcome of an async call.
    init(catching body: () async throws -> Success) async {
        do {
            self = .success(try await body())
        } catch {
            self = .failure(error)
        }
    }

    var failure: Error? {
        if case .failure(let error) = self { return error }
        return nil
    }
}

/// What to show when every one of a screen's requests failed with nothing cached: the first
/// failure. Nil when anything loaded or something is cached.
private func combinedError(_ failures: [Error?], isEmpty: Bool) -> Error? {
    let errors = failures.compactMap { $0 }
    return errors.count == failures.count && isEmpty ? errors.first : nil
}

// MARK: - Stores

/// The class fund's summary, transactions and payment details, shared by the iOS and Mac screens.
@Observable
final class ClassFundStore {
    private(set) var summary: ClassFundSummary?
    private(set) var months: [ClassFundMonth]
    private(set) var paymentInfo: ClassFundPaymentInfo?
    private(set) var isLoading = false
    private(set) var hasLoaded: Bool
    /// Set when nothing could be loaded and nothing is cached.
    private(set) var error: Error?
    /// Bumped after every finished load.
    private(set) var version = 0

    init() {
        let cachedSummary = BakiClient.shared.cachedClassFundSummary()
        let cachedFund = BakiClient.shared.cachedClassFund()
        summary = cachedSummary
        months = cachedFund?.monthlyData ?? []
        paymentInfo = BakiClient.shared.cachedClassFundPaymentInfo()
        hasLoaded = cachedSummary != nil || cachedFund != nil
    }

    var isEmpty: Bool { summary == nil && months.isEmpty }

    func load() async {
        isLoading = true
        defer { isLoading = false }
        async let summaryTask = Result { try await BakiClient.shared.fetchClassFundSummary() }
        async let fundTask = Result { try await BakiClient.shared.fetchClassFund() }
        async let paymentTask = try? await BakiClient.shared.fetchClassFundPaymentInfo()
        let (summaryResult, fundResult, payment) = await (summaryTask, fundTask, paymentTask)

        let failures = [summaryResult.failure, fundResult.failure]
        guard !Task.isCancelled, !failures.contains(where: { $0?.isCancellation == true }) else { return }
        if case .success(let fetched) = summaryResult { summary = fetched }
        if case .success(let fetched) = fundResult { months = fetched.monthlyData }
        if let payment { paymentInfo = payment }
        error = combinedError(failures, isEmpty: isEmpty)
        hasLoaded = true
        version += 1
    }
}

/// The school's data protection officers and the count of new consent requests.
@Observable
final class GdprStore {
    private(set) var commissioners: [GdprCommissioner]
    private(set) var newConsentsCount: Int?
    private(set) var isLoading = false
    private(set) var hasLoaded: Bool
    /// Set when nothing could be loaded and nothing is cached.
    private(set) var error: Error?

    init() {
        let cached = BakiClient.shared.cachedGdprCommissioners()
        commissioners = cached ?? []
        hasLoaded = cached != nil
    }

    var isEmpty: Bool { commissioners.isEmpty && newConsentsCount == nil }

    func load() async {
        isLoading = true
        defer { isLoading = false }
        async let commissionersTask = Result { try await BakiClient.shared.fetchGdprCommissioners() }
        async let countTask = Result { try await BakiClient.shared.fetchGdprNewConsentsCount() }
        let (commissionersResult, countResult) = await (commissionersTask, countTask)

        let failures = [commissionersResult.failure, countResult.failure]
        guard !Task.isCancelled, !failures.contains(where: { $0?.isCancellation == true }) else { return }
        if case .success(let fetched) = commissionersResult { commissioners = fetched }
        if case .success(let count) = countResult { newConsentsCount = count }
        error = combinedError(failures, isEmpty: isEmpty)
        hasLoaded = true
    }
}

/// The school's banners in the Bakaláři information channel.
@Observable
final class InfochannelStore {
    private(set) var banners: [CampaignBanner] = []
    private(set) var isLoading = false
    private(set) var hasLoaded = false
    /// The last load's error; nil after a successful load.
    private(set) var error: Error?
    /// The school has no information channel.
    private(set) var missingCode = false

    func load() async {
        isLoading = true
        defer { isLoading = false }

        var code = BakiClient.shared.cachedUser()?.campaignCategoryCode?.nonEmptyTrimmed
        if code == nil {
            code = (try? await BakiClient.shared.fetchUser())?.campaignCategoryCode?.nonEmptyTrimmed
        }
        guard !Task.isCancelled else { return }
        guard let code else {
            missingCode = true
            hasLoaded = true
            return
        }
        missingCode = false
        if banners.isEmpty, let cached = BakiClient.shared.cachedCampaignBanners(categoryCode: code) {
            banners = cached
            hasLoaded = true
        }

        do {
            let fetched = try await BakiClient.shared.fetchCampaignBanners(categoryCode: code)
            guard !Task.isCancelled else { return }
            banners = fetched
            error = nil
            hasLoaded = true
        } catch {
            guard !error.isCancellation, !Task.isCancelled else { return }
            self.error = error
            hasLoaded = true
        }
    }
}

extension RemoteStore where Value == [WebModuleItem] {
    static func webModules() -> RemoteStore<[WebModuleItem]> {
        RemoteStore(cached: BakiClient.shared.cachedWebModules(), placeholder: [], prepare: { WebModulesLogic.flatten($0) }) {
            try await BakiClient.shared.fetchWebModules()
        }
    }
}

/// Opens Bakaláři web pages signed in through SSO, remembering which one is opening.
@Observable
final class WebLogin {
    /// The ID of the page being opened; one at a time.
    private(set) var openingID: String?
    /// Set when a page couldn't be opened; the screen shows an alert.
    var openFailed = false

    /// The signed-in URL of `returnUrl`, or nil (with `openFailed` set) when it couldn't be fetched.
    func url(for returnUrl: String, id: String) async -> URL? {
        openingID = id
        defer { openingID = nil }
        do {
            return try await BakiClient.shared.fetchWebLoginURL(returnUrl: returnUrl)
        } catch {
            openFailed = true
            return nil
        }
    }
}

// MARK: - Shared views

/// A value to copy, such as an account number; the icon turns into a checkmark once it's copied.
/// On iOS the whole row copies, on the Mac the icon is a button next to the selectable value.
struct CopyableValueRow<RowLabel: View>: View {
    let value: String
    @ViewBuilder let label: () -> RowLabel

    @State private var isCopied = false

    var body: some View {
        #if os(macOS)
        LabeledContent {
            HStack(spacing: 8) {
                Text(value)
                    .textSelection(.enabled)
                Button(action: copy) {
                    icon
                }
                .buttonStyle(.plain)
            }
        } label: {
            label()
        }
        #else
        Button(action: copy) {
            LabeledContent {
                HStack(spacing: 6) {
                    Text(value)
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                    icon
                        .font(.footnote)
                }
            } label: {
                label()
            }
        }
        .buttonStyle(.plain)
        #endif
    }

    private var icon: some View {
        Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
            .foregroundStyle(isCopied ? .green : .secondary)
    }

    private func copy() {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        #else
        UIPasteboard.general.string = value
        #endif
        isCopied = true
    }
}

extension CopyableValueRow where RowLabel == Text {
    init(_ title: String, value: String) {
        self.init(value: value) { Text(title) }
    }
}

/// Balance and spending of the class fund side by side.
struct ClassFundMetrics: View {
    let summary: ClassFundSummary

    #if os(macOS)
    private let padding: CGFloat = 12
    private let cornerRadius: CGFloat = 14
    #else
    private let padding: CGFloat = 14
    private let cornerRadius: CGFloat = 16
    #endif

    var body: some View {
        HStack(spacing: 12) {
            card(
                title: "Zůstatek",
                value: ClassFundLogic.formatCZK(summary.balance),
                tint: summary.balance >= 0 ? .green : .red
            )
            card(
                title: "Utraceno",
                value: ClassFundLogic.formatCZK(summary.spent),
                tint: .orange
            )
        }
    }

    private func card(title: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title3.weight(.bold).monospacedDigit())
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(padding)
        .background(tint.opacity(0.12), in: .rect(cornerRadius: cornerRadius, style: .continuous))
    }
}

/// One month of class fund transactions, with the month's balance in the header.
struct ClassFundMonthSection: View {
    let month: ClassFundMonth
    let items: [ClassFundItem]

    var body: some View {
        Section {
            ForEach(items) { item in
                row(item)
            }
        } header: {
            HStack {
                Text(ClassFundLogic.formatMonth(month.date))
                Spacer()
                Text(ClassFundLogic.formatCZK(month.monthlyBalance))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func row(_ item: ClassFundItem) -> some View {
        #if os(macOS)
        let spacing: CGFloat = 2
        let dateFont = Font.caption
        #else
        let spacing = BakiRowStyle.lineSpacing
        let dateFont = Font.footnote
        #endif

        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: spacing) {
                Text(item.description.isEmpty ? "Transakce" : item.description)
                    .font(.body)
                if !item.date.isEmpty {
                    Text(BakiDate.formatCzechDate(item.date))
                        .font(dateFont)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            Text(ClassFundLogic.formatCZK(item.amount))
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(item.amount >= 0 ? Color.green : Color.primary)
        }
        #if os(macOS)
        .padding(.vertical, 4)
        #else
        .bakiRow()
        #endif
    }
}

/// QR code, payment details and instructions for paying into the class fund: a sheet on iOS, the
/// detail column on the Mac.
struct ClassFundPaymentView: View {
    let info: ClassFundPaymentInfo
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        #if os(macOS)
        MacDetailForm { sections }
            .navigationTitle("Vložit peníze")
        #else
        GroupedList { sections }
            .groupedList()
            .navigationTitle("Vložit peníze")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Hotovo") { dismiss() }
                }
            }
        #endif
    }

    @ViewBuilder
    private var sections: some View {
        if let qrImage = ClassFundLogic.spaydString(for: info).flatMap({ ClassFundLogic.makeQRCodeCGImage(from: $0) }) {
            Section("QR platba") {
                VStack(spacing: 10) {
                    Image(decorative: qrImage, scale: 1)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 200, height: 200)
                        .padding(12)
                        .background(.white, in: .rect(cornerRadius: 16, style: .continuous))
                    Text("Naskenujte v bankovní aplikaci")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                #if os(macOS)
                .padding(.vertical, 8)
                .macPlainRow()
                #else
                .padding(.vertical, 6)
                #endif
            }
        }

        Section("Platební údaje") {
            if let account = info.bankAccount?.nonEmptyTrimmed {
                CopyableValueRow("Číslo účtu", value: account)
            }
            if let vs = info.variableSymbol, !vs.isEmpty {
                CopyableValueRow("Variabilní symbol", value: vs)
            }
            if let ss = info.specificSymbol, !ss.isEmpty {
                CopyableValueRow("Specifický symbol", value: ss)
            }
            if let amount = info.amount, amount > 0 {
                LabeledContent("Doporučená částka", value: ClassFundLogic.formatCZK(amount))
            }
            if let message = info.message?.nonEmptyTrimmed {
                CopyableValueRow("Zpráva pro příjemce", value: message)
            }
        }

        if let instructions = info.instructions?.nonEmptyTrimmed {
            Section("Pokyny") {
                Text(cleanHTML(instructions))
                    .textSelection(.enabled)
            }
        }
    }
}

/// A link to a Bakaláři web page with a spinner while it's opening.
struct WebLinkLabel: View {
    let title: String
    let systemImage: String
    let isOpening: Bool

    var body: some View {
        HStack(spacing: 12) {
            Label(title, systemImage: systemImage)
            Spacer()
            if isOpening {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: "arrow.up.right.square")
                    .foregroundStyle(.secondary)
            }
        }
        #if os(macOS)
        .padding(.vertical, 4)
        #else
        .bakiRowSeparator()
        #endif
    }
}

/// A banner of the information channel; tapping it opens its link.
struct CampaignBannerRow: View {
    let banner: CampaignBanner
    let open: (URL) -> Void

    #if os(macOS)
    private let spacing: CGFloat = 8
    private let placeholderHeight: CGFloat = 110
    private let linkFont = Font.caption.weight(.medium)
    #else
    private let spacing: CGFloat = 10
    private let placeholderHeight: CGFloat = 120
    private let linkFont = Font.footnote.weight(.medium)
    #endif

    var body: some View {
        let imageURL = banner.imageUrl.flatMap(URL.init(string:))
        let linkURL = banner.linkUrl.flatMap(URL.init(string:))

        Button {
            if let linkURL { open(linkURL) }
        } label: {
            VStack(alignment: .leading, spacing: spacing) {
                if let imageURL {
                    AsyncImage(url: imageURL) { phase in
                        switch phase {
                        case .success(let image):
                            image
                                .resizable()
                                .scaledToFit()
                                .clipShape(.rect(cornerRadius: 12, style: .continuous))
                        case .failure:
                            Label("Obrázek se nepodařilo načíst", systemImage: "photo")
                                .foregroundStyle(.secondary)
                        default:
                            ProgressView()
                                .frame(maxWidth: .infinity, minHeight: placeholderHeight)
                        }
                    }
                }
                if let linkURL {
                    Label(linkURL.host() ?? linkURL.absoluteString, systemImage: "arrow.up.right.square")
                        .font(linkFont)
                        .foregroundStyle(.blue)
                        .lineLimit(1)
                }
            }
            .bakiListRow()
        }
        .buttonStyle(.plain)
        .disabled(linkURL == nil)
    }
}

/// The GDPR screen's content: new consent requests and the data protection officers' contacts.
struct GdprSections: View {
    let store: GdprStore
    let isOpeningWeb: Bool
    let manageConsents: () -> Void
    /// Opens a website in the app (iOS); the Mac opens it in the browser.
    var openWebsite: (URL) -> Void = { _ in }

    var body: some View {
        if let count = store.newConsentsCount {
            Section("Souhlasy GDPR") {
                LabeledContent {
                    Text(count == 0 ? "Žádné nové" : "\(count)")
                        .fontWeight(.semibold)
                        .foregroundStyle(count > 0 ? .orange : .secondary)
                } label: {
                    Label("Nové žádosti o souhlas", systemImage: "checkmark.shield")
                }

                if count > 0 {
                    Button(action: manageConsents) {
                        HStack {
                            Label("Spravovat souhlasy ve webu", systemImage: "safari")
                            Spacer()
                            if isOpeningWeb {
                                ProgressView().controlSize(.small)
                            }
                        }
                    }
                    #if os(macOS)
                    .buttonStyle(.plain)
                    #endif
                    .disabled(isOpeningWeb)
                }
            }
        }

        if store.commissioners.isEmpty {
            Section("Pověřenec pro ochranu osobních údajů") {
                Text("Žádní pověřenci nejsou uvedeni.")
                    .foregroundStyle(.secondary)
            }
        } else {
            ForEach(store.commissioners) { commissioner in
                Section(commissioner.name) {
                    contacts(of: commissioner)
                }
            }
        }
    }

    @ViewBuilder
    private func contacts(of commissioner: GdprCommissioner) -> some View {
        if let email = commissioner.email?.nonEmptyTrimmed, let url = URL(string: "mailto:\(email)") {
            Link(destination: url) {
                contactLabel("E-mail", systemImage: "envelope", value: email)
            }
        }
        phoneRow(commissioner.mobile, title: "Mobil", systemImage: "iphone")
        phoneRow(commissioner.phone, title: "Telefon", systemImage: "phone")
        if let web = commissioner.web?.nonEmptyTrimmed,
           let url = URL(string: web.contains("://") ? web : "https://\(web)") {
            #if os(macOS)
            Link(destination: url) {
                contactLabel("Web", systemImage: "globe", value: web)
            }
            #else
            Button {
                openWebsite(url)
            } label: {
                LabeledContent {
                    Text(web)
                        .foregroundStyle(.blue)
                } label: {
                    Label("Web", systemImage: "globe")
                }
            }
            .buttonStyle(.plain)
            #endif
        }
        if let dataBox = commissioner.dataBox?.nonEmptyTrimmed {
            CopyableValueRow(value: dataBox) {
                Label("Datová schránka", systemImage: "tray.full")
            }
        }
    }

    @ViewBuilder
    private func phoneRow(_ number: String?, title: String, systemImage: String) -> some View {
        if let phone = number?.nonEmptyTrimmed, let url = URL(string: "tel:\(phone.filter { !$0.isWhitespace })") {
            Link(destination: url) {
                contactLabel(title, systemImage: systemImage, value: phone)
            }
        }
    }

    private func contactLabel(_ title: String, systemImage: String, value: String) -> some View {
        LabeledContent {
            Text(value)
        } label: {
            Label(title, systemImage: systemImage)
        }
    }
}

// MARK: - iOS Screens

#if os(iOS)
struct SafariSheetView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        SFSafariViewController(url: url)
    }

    func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {}
}

extension View {
    /// Shows the URL in an in-app Safari sheet while `item` is set.
    func safariSheet(item: Binding<PresentedWebURL?>) -> some View {
        sheet(item: item) { presented in
            SafariSheetView(url: presented.url)
                .ignoresSafeArea()
        }
    }
}

// MARK: Třídní fond

struct ClassFundScreen: View {
    @State private var store = ClassFundStore()
    @State private var searchText = ""
    @State private var showingDeposit = false

    var body: some View {
        Group {
            if !store.hasLoaded && store.isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if store.isEmpty, let error = store.error {
                LoadErrorView(error: .from(error, context: .classFund)) { await store.load() }
            } else if store.isEmpty {
                ContentUnavailableView("Žádné platby třídního fondu", systemImage: "creditcard")
            } else {
                list
            }
        }
        .navigationTitle("Třídní fond")
        .duoPrefersTabBarCompression()
        .searchable(text: $searchText, prompt: "Hledat transakce")
        .toolbar {
            if store.paymentInfo != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Vložit peníze", systemImage: "qrcode") {
                        showingDeposit = true
                    }
                }
            }
        }
        // Before the sheet, so the payment sheet doesn't inherit pull-to-refresh.
        .refreshable {
            await store.load()
        }
        .sheet(isPresented: $showingDeposit) {
            if let paymentInfo = store.paymentInfo {
                NavigationStack {
                    ClassFundPaymentView(info: paymentInfo)
                }
            }
        }
        .task {
            await store.load()
        }
    }

    private var list: some View {
        let months = ClassFundLogic.filter(store.months, query: searchText)

        return GroupedList {
            if let summary = store.summary {
                Section {
                    ClassFundMetrics(summary: summary)
                        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)

                    if let student = summary.studentNameWithClass?.nonEmptyTrimmed {
                        LabeledContent("Žák", value: student)
                    }
                }
            }

            if store.months.isEmpty {
                Section {
                    ContentUnavailableView("Žádné transakce", systemImage: "list.bullet.rectangle")
                }
            } else if months.isEmpty {
                Section {
                    ContentUnavailableView.search(text: searchText)
                }
            } else {
                ForEach(months, id: \.month.id) { month, items in
                    ClassFundMonthSection(month: month, items: items)
                }
            }
        }
        .groupedList()
    }
}

// MARK: Webové moduly + SSO

struct WebModulesScreen: View {
    @State private var modules: RemoteStore<[WebModuleItem]> = .webModules()
    @State private var webLogin = WebLogin()
    @State private var presentedURL: PresentedWebURL?

    var body: some View {
        Group {
            if !modules.hasLoaded && modules.isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if modules.value.isEmpty, let error = modules.error {
                LoadErrorView(error: .from(error, context: .webModules)) { await modules.load() }
            } else {
                GroupedList {
                    Section {
                        webLink("Webové Bakaláři", systemImage: "safari", returnUrl: "/", id: "__home")
                    } header: {
                        Text("Rychlé přihlášení")
                    } footer: {
                        Text("Otevře webové rozhraní Bakalářů automaticky přihlášené přes SSO token.")
                    }

                    if !modules.value.isEmpty {
                        Section("Moduly školy") {
                            ForEach(modules.value) { item in
                                webLink(item.displayName, systemImage: item.systemImage, returnUrl: item.url ?? "/", id: item.id)
                            }
                        }
                    }
                }
                .groupedList()
            }
        }
        .navigationTitle("Webové moduly")
        .duoPrefersTabBarCompression()
        .safariSheet(item: $presentedURL)
        .alert("Nepodařilo se otevřít webový modul", isPresented: $webLogin.openFailed) {
            Button("OK", role: .cancel) {}
        }
        .task {
            await modules.load()
        }
        .refreshable {
            await modules.load()
        }
    }

    private func webLink(_ title: String, systemImage: String, returnUrl: String, id: String) -> some View {
        Button {
            Task {
                if let url = await webLogin.url(for: returnUrl, id: id) {
                    presentedURL = PresentedWebURL(url: url)
                }
            }
        } label: {
            WebLinkLabel(title: title, systemImage: systemImage, isOpening: webLogin.openingID == id)
        }
        .disabled(webLogin.openingID != nil)
    }
}

// MARK: Informační kanál

struct InfochannelScreen: View {
    @State private var store = InfochannelStore()
    @State private var presentedURL: PresentedWebURL?

    var body: some View {
        Group {
            if !store.hasLoaded && store.isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if store.missingCode {
                ContentUnavailableView(
                    "Informační kanál není aktivní",
                    systemImage: "megaphone",
                    description: Text("Škola nemá přiřazený kód informačního kanálu.")
                )
            } else if store.banners.isEmpty, let error = store.error {
                LoadErrorView(error: .from(error, context: .infochannel)) { await store.load() }
            } else if store.banners.isEmpty {
                ContentUnavailableView("Žádná sdělení v informačním kanálu", systemImage: "megaphone")
            } else {
                GroupedList {
                    ForEach(store.banners) { banner in
                        Section {
                            CampaignBannerRow(banner: banner) { presentedURL = PresentedWebURL(url: $0) }
                        }
                    }
                }
                .groupedList()
            }
        }
        .navigationTitle("Informační kanál")
        .duoPrefersTabBarCompression()
        .safariSheet(item: $presentedURL)
        .task {
            await store.load()
        }
        .refreshable {
            await store.load()
        }
    }
}

// MARK: GDPR

struct GdprScreen: View {
    @State private var store = GdprStore()
    @State private var openingWeb = false
    @State private var presentedURL: PresentedWebURL?

    var body: some View {
        Group {
            if !store.hasLoaded && store.isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if store.isEmpty, let error = store.error {
                LoadErrorView(error: .from(error, context: .gdpr)) { await store.load() }
            } else {
                GroupedList {
                    GdprSections(store: store, isOpeningWeb: openingWeb) {
                        Task { await openGdprWeb() }
                    } openWebsite: { url in
                        presentedURL = PresentedWebURL(url: url)
                    }
                }
                .groupedList()
            }
        }
        .navigationTitle("GDPR")
        .duoPrefersTabBarCompression()
        .safariSheet(item: $presentedURL)
        .task {
            await store.load()
        }
        .refreshable {
            await store.load()
        }
    }

    private func openGdprWeb() async {
        openingWeb = true
        defer { openingWeb = false }
        if let url = try? await BakiClient.shared.fetchWebLoginURL(returnUrl: "/Gdpr") {
            presentedURL = PresentedWebURL(url: url)
        }
    }
}
#endif
