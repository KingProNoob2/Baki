#if os(macOS)
import SwiftUI

/// Vysvědčení (Mac): list of school terms in the list column, certificate details and final marks
/// in the detail column.
struct MacCertificateView: View {
    @State private var store: RemoteStore<[CertificateTerm]> = .certificate()
    @State private var reloadToken = 0
    @State private var selection: String?

    private var terms: [CertificateTerm] { store.value }

    private var subtitle: String {
        terms.isEmpty ? "Žádné vysvědčení" : "\(terms.count) pololetí"
    }

    var body: some View {
        Group {
            if !store.hasLoaded || (terms.isEmpty && store.isLoading) {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if terms.isEmpty && store.loadFailed {
                ContentUnavailableView {
                    Label("Vysvědčení se nepodařilo načíst", systemImage: "exclamationmark.triangle")
                } actions: {
                    Button("Zkusit znovu") { reloadToken &+= 1 }
                }
            } else if terms.isEmpty {
                ContentUnavailableView(
                    "Žádné vysvědčení",
                    systemImage: "graduationcap",
                    description: Text("Škola zatím nezveřejnila žádné vysvědčení.")
                )
            } else {
                List(terms, selection: $selection) { term in
                    CertificateTermRow(term: term)
                        .tag(term.id)
                }
                .macList()
            }
        }
        .macScreen(title: "Vysvědčení", subtitle: terms.isEmpty ? nil : subtitle)
        .macDetail(
            selection: $selection,
            reloadTrigger: store.version,
            selectAfterReload: terms.first?.id
        ) { id in
            terms.first { $0.id == id }.map { MacCertificateDetailView(term: $0) }
        }
        .focusedSceneValue(\.refreshAction, RefreshAction { reloadToken &+= 1 })
        .task(id: reloadToken) { await store.load() }
    }
}

private struct CertificateTermRow: View {
    let term: CertificateTerm

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(term.displayTitle)
                    .font(.headline)
                    .lineLimit(1)
                if let grade = term.gradeSubtitle {
                    Text(grade)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            if let avg = term.marksAverage, let avgStr = term.averageText {
                Text("Ø \(avgStr)")
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(MarkColor.forGrade(avg))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(MarkColor.forGrade(avg).opacity(0.15), in: Capsule())
            } else if term.closed == false {
                Text("Neuzavřeno")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.orange.opacity(0.15), in: Capsule())
            }
        }
        .padding(.vertical, 4)
    }
}

/// Detail column showing one certificate with all its subjects and grades.
struct MacCertificateDetailView: View {
    let term: CertificateTerm

    private var averageColor: Color {
        term.marksAverage.map { MarkColor.forGrade($0) } ?? .secondary
    }


    var body: some View {
        MacDetailForm {
            MacHero(title: term.displayTitle, subtitle: term.gradeSubtitle) {
                MacTile(tint: averageColor) {
                    VStack(spacing: 2) {
                        Text("Ø")
                            .font(.caption.weight(.bold))
                        Text(term.averageText ?? "–")
                            .font(.system(size: 26, weight: .bold, design: .rounded).monospacedDigit())
                    }
                    .foregroundStyle(MarkColor.foreground(for: averageColor))
                }
            }

            Section("Podrobnosti") {
                if let achievement = term.achievement {
                    LabeledContent("Celkové hodnocení") {
                        Text(achievement.text)
                            .font(.body.weight(.medium))
                            .foregroundStyle(achievement.kind.color)
                    }
                }

                if let absent = term.absentHours {
                    LabeledContent("Absence") {
                        HStack(spacing: 4) {
                            Text("\(absent) h")
                            if let notExcused = term.notExcusedHours, notExcused > 0 {
                                Text("(\(notExcused) neomluvených)")
                                    .foregroundStyle(.red)
                            }
                        }
                    }
                }

                if let certDate = term.certificateDate {
                    let formatted = BakiDate.formatCzechDate(certDate)
                    if !formatted.isEmpty {
                        LabeledContent("Datum vydání", value: formatted)
                    }
                }

                if let closed = term.closed {
                    LabeledContent("Stav") {
                        Text(closed ? "Uzavřeno" : "Neuzavřeno")
                            .foregroundStyle(closed ? Color.secondary : Color.orange)
                    }
                }
            }

            Section("Závěrečné známky (\(term.finalMarks.count))") {
                if term.finalMarks.isEmpty {
                    Text("Žádné známky")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(term.finalMarks) { mark in
                        let subject = term.subjectDisplay(for: mark)

                        HStack(spacing: 12) {
                            MarkBadge(text: mark.markText)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(subject.name)
                                    .font(.body.weight(.medium))
                                if let abbrev = subject.abbrev {
                                    Text(abbrev)
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                            }

                            Spacer()

                            if let dateStr = mark.markDate {
                                let formatted = BakiDate.formatCzechDate(dateStr)
                                if !formatted.isEmpty {
                                    Text(formatted)
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
    }
}
#endif
