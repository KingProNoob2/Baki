#if os(macOS)
import SwiftUI
import AppKit

// MARK: - Třídní fond

/// Třídní fond: the balance and transactions in the list column, the payment details in the detail
/// column.
struct MacClassFundView: View {
    private static let depositID = "classfund_deposit"

    @Environment(MacDetailModel.self) private var detail
    @State private var store = ClassFundStore()
    @State private var reloadToken = 0
    @State private var searchText = ""

    private var subtitle: String? {
        guard let summary = store.summary else { return nil }
        return "Zůstatek: \(ClassFundLogic.formatCZK(summary.balance)) · Utraceno: \(ClassFundLogic.formatCZK(summary.spent))"
    }

    var body: some View {
        Group {
            let months = ClassFundLogic.filter(store.months, query: searchText)

            if !store.hasLoaded && store.isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if store.isEmpty, let error = store.error {
                LoadErrorView(error: .from(error, context: .classFund)) { reloadToken &+= 1 }
            } else if store.isEmpty {
                ContentUnavailableView("Žádné platby třídního fondu", systemImage: "creditcard")
            } else if months.isEmpty && !store.months.isEmpty {
                ContentUnavailableView.search(text: searchText)
            } else {
                List {
                    if let summary = store.summary {
                        Section {
                            ClassFundMetrics(summary: summary)
                                .padding(.vertical, 4)
                                .macPlainRow()
                        }
                    }

                    ForEach(months, id: \.month.id) { month, items in
                        ClassFundMonthSection(month: month, items: items)
                    }
                }
                .macList()
            }
        }
        .macScreen(title: "Třídní fond", subtitle: subtitle)
        .searchable(text: $searchText, prompt: "Hledat transakce")
        .toolbar {
            if store.paymentInfo != nil {
                ToolbarItem(placement: .primaryAction) {
                    Button("Vložit peníze", systemImage: "qrcode") { showDeposit() }
                }
            }
        }
        // The payment details fill the detail column, refreshed after every load.
        .onChange(of: store.version) { showDeposit() }
        .focusedSceneValue(\.refreshAction, RefreshAction { reloadToken &+= 1 })
        .task(id: reloadToken) { await store.load() }
    }

    private func showDeposit() {
        guard let info = store.paymentInfo else { return }
        detail.show(id: Self.depositID, content: ClassFundPaymentView(info: info))
    }
}

// MARK: - Webové moduly + SSO

struct MacWebModulesView: View {
    @State private var modules: RemoteStore<[WebModuleItem]> = .webModules()
    @State private var webLogin = WebLogin()
    @State private var reloadToken = 0

    var body: some View {
        Group {
            if !modules.hasLoaded && modules.isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if modules.value.isEmpty, let error = modules.error {
                LoadErrorView(error: .from(error, context: .webModules)) { reloadToken &+= 1 }
            } else {
                List {
                    Section("Rychlé přihlášení") {
                        webLink("Webové Bakaláři", systemImage: "safari", returnUrl: "/", id: "__home")
                    }

                    if !modules.value.isEmpty {
                        Section("Moduly školy") {
                            ForEach(modules.value) { item in
                                webLink(item.displayName, systemImage: item.systemImage, returnUrl: item.url ?? "/", id: item.id)
                            }
                        }
                    }
                }
                .macList()
            }
        }
        .macScreen(title: "Webové moduly", subtitle: "Otevře se v prohlížeči přes SSO")
        .alert("Nepodařilo se otevřít webový modul", isPresented: $webLogin.openFailed) {
            Button("OK", role: .cancel) {}
        }
        .focusedSceneValue(\.refreshAction, RefreshAction { reloadToken &+= 1 })
        .task(id: reloadToken) { await modules.load() }
    }

    private func webLink(_ title: String, systemImage: String, returnUrl: String, id: String) -> some View {
        Button {
            Task {
                if let url = await webLogin.url(for: returnUrl, id: id) {
                    NSWorkspace.shared.open(url)
                }
            }
        } label: {
            WebLinkLabel(title: title, systemImage: systemImage, isOpening: webLogin.openingID == id)
        }
        .buttonStyle(.plain)
        .disabled(webLogin.openingID != nil)
    }
}

// MARK: - Informační kanál

struct MacInfochannelView: View {
    @State private var store = InfochannelStore()
    @State private var reloadToken = 0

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
                LoadErrorView(error: .from(error, context: .infochannel)) { reloadToken &+= 1 }
            } else if store.banners.isEmpty {
                ContentUnavailableView("Žádná sdělení v informačním kanálu", systemImage: "megaphone")
            } else {
                List(store.banners) { banner in
                    CampaignBannerRow(banner: banner) { NSWorkspace.shared.open($0) }
                }
                .macList()
            }
        }
        .macScreen(title: "Informační kanál")
        .focusedSceneValue(\.refreshAction, RefreshAction { reloadToken &+= 1 })
        .task(id: reloadToken) { await store.load() }
    }
}

// MARK: - GDPR

struct MacGdprView: View {
    @State private var store = GdprStore()
    @State private var reloadToken = 0
    @State private var openingWeb = false

    var body: some View {
        Group {
            if !store.hasLoaded && store.isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if store.isEmpty, let error = store.error {
                LoadErrorView(error: .from(error, context: .gdpr)) { reloadToken &+= 1 }
            } else {
                List {
                    GdprSections(store: store, isOpeningWeb: openingWeb) {
                        Task { await openGdprWeb() }
                    }
                }
                .macList()
            }
        }
        .macScreen(title: "GDPR")
        .focusedSceneValue(\.refreshAction, RefreshAction { reloadToken &+= 1 })
        .task(id: reloadToken) { await store.load() }
    }

    private func openGdprWeb() async {
        openingWeb = true
        defer { openingWeb = false }
        if let url = try? await BakiClient.shared.fetchWebLoginURL(returnUrl: "/Gdpr") {
            NSWorkspace.shared.open(url)
        }
    }
}
#endif
