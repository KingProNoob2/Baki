import Foundation

/// Lenient decoding for fields the school servers send in inconsistent JSON types.
extension KeyedDecodingContainer {
    /// An integer sent as a number (fractions are dropped) or as a numeric string.
    nonisolated func lenientInt(forKey key: Key) -> Int? {
        if let value = try? decodeIfPresent(Int.self, forKey: key) {
            return value
        }
        if let value = try? decodeIfPresent(Double.self, forKey: key) {
            return Int(exactly: value.rounded(.towardZero))
        }
        if let value = try? decodeIfPresent(String.self, forKey: key) {
            return Int(value.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    /// A number sent as a number or as a string, with either "." or "," as the decimal separator.
    nonisolated func lenientDouble(forKey key: Key) -> Double? {
        if let value = try? decodeIfPresent(Double.self, forKey: key) {
            return value
        }
        if let value = try? decodeIfPresent(String.self, forKey: key) {
            return Double(value.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: "."))
        }
        return nil
    }

    /// Text sent as a string or as an integer.
    nonisolated func lenientString(forKey key: Key) -> String? {
        if let value = try? decodeIfPresent(String.self, forKey: key) {
            return value
        }
        return (try? decodeIfPresent(Int.self, forKey: key)).map(String.init)
    }
}

struct Subject: Codable, Identifiable {
    let id: String
    let abbrev: String
    let name: String

    var displayName: String { abbrev.isEmpty ? name : abbrev }
    /// The full name, or the abbreviation when the school left the name empty.
    var fullName: String { name.isEmpty ? abbrev : name }

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case abbrev = "Abbrev"
        case name = "Name"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.abbrev = (try? container.decode(String.self, forKey: .abbrev))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.name = (try? container.decode(String.self, forKey: .name))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}

struct Teacher: Codable, Identifiable {
    let id: String
    let abbrev: String
    let name: String

    var displayName: String { name.isEmpty ? abbrev : name }

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case abbrev = "Abbrev"
        case name = "Name"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.abbrev = (try? container.decode(String.self, forKey: .abbrev))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.name = (try? container.decode(String.self, forKey: .name))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}

struct Room: Codable, Identifiable {
    let id: String
    let abbrev: String
    let name: String

    var displayName: String { abbrev.isEmpty ? name : abbrev }

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case abbrev = "Abbrev"
        case name = "Name"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.abbrev = (try? container.decode(String.self, forKey: .abbrev))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.name = (try? container.decode(String.self, forKey: .name))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}

struct TimetableResponse: Decodable {
    let days: [Day]

    private let hoursById: [Int: Hour]
    private let subjectsById: [String: Subject]
    private let teachersById: [String: Teacher]
    private let roomsById: [String: Room]

    func hour(id: Int) -> Hour? { hoursById[id] }
    func subject(id: String?) -> Subject? { id.flatMap { subjectsById[$0] } }
    func teacher(id: String?) -> Teacher? { id.flatMap { teachersById[$0] } }
    func room(id: String?) -> Room? { id.flatMap { roomsById[$0] } }

    enum CodingKeys: String, CodingKey {
        case hours = "Hours"
        case days = "Days"
        case subjects = "Subjects"
        case teachers = "Teachers"
        case rooms = "Rooms"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        days = try container.decode([Day].self, forKey: .days)
        hoursById = Self.index(try container.decode([Hour].self, forKey: .hours), by: \.id)
        subjectsById = Self.index(try container.decodeIfPresent([Subject].self, forKey: .subjects) ?? [], by: \.id)
        teachersById = Self.index(try container.decodeIfPresent([Teacher].self, forKey: .teachers) ?? [], by: \.id)
        roomsById = Self.index(try container.decodeIfPresent([Room].self, forKey: .rooms) ?? [], by: \.id)
    }

    private static func index<T, Key: Hashable>(_ items: [T], by key: KeyPath<T, Key>) -> [Key: T] {
        Dictionary(items.map { ($0[keyPath: key], $0) }, uniquingKeysWith: { first, _ in first })
    }
}

struct Hour: Codable, Identifiable {
    let id: Int
    let caption: String
    let beginTime: String
    let endTime: String

    /// Hour and minute of an "HH:mm" time.
    private static func clockTime(_ text: String) -> (hour: Int, minute: Int)? {
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":")
        guard parts.count >= 2, let hour = Int(parts[0]), let minute = Int(parts[1]) else { return nil }
        return (hour, minute)
    }

    func dates(on baseDate: Date) -> (start: Date, end: Date)? {
        guard let begin = Self.clockTime(beginTime), let end = Self.clockTime(endTime),
              let s = Calendar.current.date(bySettingHour: begin.hour, minute: begin.minute, second: 0, of: baseDate),
              let e = Calendar.current.date(bySettingHour: end.hour, minute: end.minute, second: 0, of: baseDate) else {
            return nil
        }
        return (s, e)
    }

    /// Start and end as minutes since midnight; nil unless the hour ends after it starts.
    var minuteRange: (start: Int, end: Int)? {
        guard let begin = Self.clockTime(beginTime), let end = Self.clockTime(endTime) else { return nil }
        let start = begin.hour * 60 + begin.minute
        let finish = end.hour * 60 + end.minute
        guard finish > start else { return nil }
        return (start, finish)
    }

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case caption = "Caption"
        case beginTime = "BeginTime"
        case endTime = "EndTime"
    }
}

struct Day: Codable, Identifiable {
    var id: String { date.isEmpty ? "dow-\(dayOfWeek)" : date }
    let atoms: [Atom]
    let dayOfWeek: Int
    let date: String
    let dayDescription: String?
    let dayType: String?

    nonisolated static func localizedDayType(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        switch trimmed.lowercased() {
        case "workday": return "Vyučovací den"
        case "weekend": return "Víkend"
        case "celebration": return "Státní svátek"
        case "holiday": return "Prázdniny"
        case "directorday": return "Ředitelské volno"
        case "undefined": return "Neurčeno"
        default: return trimmed
        }
    }

    enum CodingKeys: String, CodingKey {
        case atoms = "Atoms"
        case dayOfWeek = "DayOfWeek"
        case date = "Date"
        case dayDescription = "DayDescription"
        case dayType = "DayType"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        atoms = (try? c.decodeIfPresent([Atom].self, forKey: .atoms)) ?? []
        dayOfWeek = (try? c.decodeIfPresent(Int.self, forKey: .dayOfWeek)) ?? 0
        date = (try? c.decodeIfPresent(String.self, forKey: .date)) ?? ""
        dayDescription = try? c.decodeIfPresent(String.self, forKey: .dayDescription)
        dayType = try? c.decodeIfPresent(String.self, forKey: .dayType)
    }
}

struct Atom: Codable, Identifiable {
    var id: String {
        "\(hourId)_\(subjectId ?? "")_\(teacherId ?? "")_\(roomId ?? "")_\(theme ?? "")_\(change?.changeType ?? "")_\(change?.description ?? "")"
    }
    let hourId: Int
    let subjectId: String?
    let teacherId: String?
    let roomId: String?
    let theme: String?
    let notice: String?
    let change: Change?

    var isCancelled: Bool { change?.isCancelled == true }

    enum CodingKeys: String, CodingKey {
        case hourId = "HourId"
        case subjectId = "SubjectId"
        case teacherId = "TeacherId"
        case roomId = "RoomId"
        case theme = "Theme"
        case notice = "Notice"
        case change = "Change"
    }
}

struct Change: Codable {
    let changeType: String?
    let description: String?
    let typeName: String?

    var displayDescription: String {
        [description, typeName, changeType].firstNonEmpty.map(Self.localizeCzech) ?? "Změna výuky"
    }

    var displayTypeName: String {
        [typeName, changeType].firstNonEmpty.map(Self.localizeCzech) ?? "Změna rozvrhu"
    }

    var isCancelled: Bool {
        let values = [description, changeType, typeName].compactMap { $0 }
        return values.contains { text in
            text.localizedCaseInsensitiveContains("odpad") ||
            text.localizedCaseInsensitiveContains("zruš") ||
            text.localizedCaseInsensitiveContains("cancel") ||
            text.localizedCaseInsensitiveContains("removed") ||
            text.localizedCaseInsensitiveContains("dropped")
        }
    }

    nonisolated static func localizeCzech(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let lower = trimmed.lowercased()

        let exactMap: [String: String] = [
            "canceled": "Zrušeno",
            "cancelled": "Zrušeno",
            "removed": "Odpadá",
            "added": "Přidaná hodina",
            "room": "Změna místnosti",
            "substitution": "Suplování",
            "change": "Změna výuky",
            "change of room": "Změna místnosti",
            "room change": "Změna místnosti",
            "event": "Akce",
            "holiday": "Prázdniny",
            "director's day": "Ředitelské volno",
            "director day": "Ředitelské volno",
            "moved": "Přesunuto",
            "changed": "Změněno"
        ]
        if let mapped = exactMap[lower] {
            return mapped
        }

        let prefixMap: [(prefix: String, replacement: String)] = [
            ("change of room:", "Změna místnosti:"),
            ("room change:", "Změna místnosti:"),
            ("change of room ", "Změna místnosti "),
            ("room change ", "Změna místnosti "),
            ("substitution:", "Suplování:"),
            ("substitution ", "Suplování "),
            ("canceled:", "Zrušeno:"),
            ("cancelled:", "Zrušeno:"),
            ("canceled ", "Zrušeno "),
            ("cancelled ", "Zrušeno "),
            ("removed:", "Odpadá:"),
            ("removed ", "Odpadá "),
            ("added:", "Přidáno:"),
            ("added ", "Přidáno "),
            ("moved to:", "Přesunuto na:"),
            ("moved from:", "Přesunuto z:"),
            ("merged with:", "Spojeno s:"),
            ("joined with:", "Spojeno s:"),
            ("replaced by:", "Nahrazeno:"),
            ("changed to:", "Změněno na:"),
            ("event:", "Akce:")
        ]
        for entry in prefixMap where lower.hasPrefix(entry.prefix) {
            let suffix = String(trimmed.dropFirst(entry.prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            return suffix.isEmpty
                ? entry.replacement.trimmingCharacters(in: CharacterSet(charactersIn: ": "))
                : "\(entry.replacement) \(suffix)"
        }

        return trimmed
    }

    enum CodingKeys: String, CodingKey {
        case changeType = "ChangeType"
        case description = "Description"
        case typeName = "TypeName"
    }
}

struct MarksResponse: Codable {
    let subjects: [SubjectMarks]

    enum CodingKeys: String, CodingKey {
        case subjects = "Subjects"
    }
}

struct SubjectMarks: Codable, Identifiable {
    var id: String { subject.id }
    let marks: [Mark]
    let subject: Subject
    let averageText: String?
    let subjectNote: String?
    let pointsOnly: Bool?
    let markPredictionEnabled: Bool?

    enum CodingKeys: String, CodingKey {
        case marks = "Marks"
        case subject = "Subject"
        case averageText = "AverageText"
        case subjectNote = "SubjectNote"
        case pointsOnly = "PointsOnly"
        case markPredictionEnabled = "MarkPredictionEnabled"
    }
}

struct Mark: Codable, Identifiable {
    let id: String
    let markDate: String?
    let caption: String?
    let theme: String?
    let markText: String?
    let weight: Int?
    let isNew: Bool?
    let calculatedMarkText: String?
    let classRankText: String?

    var displayText: String { markText ?? "" }

    var parsedDate: Date? {
        BakiDate.parse(markDate)
    }

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case markDate = "MarkDate"
        case caption = "Caption"
        case theme = "Theme"
        case markText = "MarkText"
        case weight = "Weight"
        case isNew = "IsNew"
        case calculatedMarkText = "CalculatedMarkText"
        case classRankText = "ClassRankText"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.markDate = try? container.decodeIfPresent(String.self, forKey: .markDate)
        self.caption = try? container.decodeIfPresent(String.self, forKey: .caption)
        self.theme = try? container.decodeIfPresent(String.self, forKey: .theme)
        self.markText = try? container.decodeIfPresent(String.self, forKey: .markText)
        self.weight = container.lenientInt(forKey: .weight)
        self.isNew = try? container.decodeIfPresent(Bool.self, forKey: .isNew)
        self.calculatedMarkText = try? container.decodeIfPresent(String.self, forKey: .calculatedMarkText)
        self.classRankText = try? container.decodeIfPresent(String.self, forKey: .classRankText)
    }
}

struct KomensResponse: Codable {
    let messages: [KomensMessage]?

    enum CodingKeys: String, CodingKey {
        case messages = "Messages"
    }
}

struct KomensMessage: Codable, Identifiable {
    let id: String
    let title: String?
    let text: String?
    let sentDate: String?
    let dateFrom: String?
    let dateTo: String?
    var read: Bool?
    let sender: KomensSender?
    let relevantName: String?
    let attachments: [KomensAttachment]?
    let canConfirm: Bool?
    let canAnswer: Bool?
    let confirmed: Bool?
    let lifeTime: String?
    let type: String?
    /// Set only on messages the user sent.
    let recipientsCount: Int?
    /// How many of those recipients have read it (sent messages only).
    let recipientsReadCount: Int?

    var awaitsConfirmation: Bool {
        confirmed != true && (canConfirm == true || lifeTime?.caseInsensitiveCompare("ToConfirm") == .orderedSame)
    }

    /// The sender's name, falling back to the message's "relevant" person.
    var senderName: String? {
        [sender?.name, relevantName].firstNonEmpty
    }

    var isSent: Bool { recipientsCount != nil }

    /// Who a sent message went to: for those, "RelevantName" is the (first) recipient.
    var recipientsText: String? {
        guard isSent, let name = relevantName?.nonEmptyTrimmed else { return nil }
        let others = (recipientsCount ?? 1) - 1
        return others > 0 ? "\(name) a \(others) další" : name
    }

    /// Whether the recipients of a sent message have read it; nil for received messages.
    var sentReadStatus: SentReadStatus? {
        guard let total = recipientsCount, total > 0 else { return nil }
        let read = min(max(recipientsReadCount ?? 0, 0), total)
        if read == total { return .read(total: total) }
        return read == 0 ? .unread : .partial(read: read, total: total)
    }

    enum SentReadStatus: Equatable {
        case unread
        case partial(read: Int, total: Int)
        case read(total: Int)

        var title: String {
            switch self {
            case .unread: return "Nepřečteno"
            case .partial(let read, let total): return "Přečteno \(read) z \(total)"
            case .read(let total): return total > 1 ? "Přečetli všichni" : "Přečteno"
            }
        }

        var systemImage: String {
            switch self {
            case .unread: return "envelope.badge"
            case .partial: return "checkmark.circle"
            case .read: return "checkmark.circle.fill"
            }
        }

        var isFullyRead: Bool {
            if case .read = self { return true }
            return false
        }
    }

    /// The other side of the conversation: the recipient of a sent message, else the sender.
    var counterpartName: String? {
        isSent ? recipientsText : senderName
    }

    var isUnread: Bool {
        read == false
    }

    var plainText: String {
        cleanHTML(text ?? "")
    }

    var effectiveDateString: String? {
        sentDate ?? dateFrom
    }

    var parsedDate: Date? {
        BakiDate.parse(effectiveDateString)
    }

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case title = "Title"
        case text = "Text"
        case sentDate = "SentDate"
        case dateFrom = "DateFrom"
        case dateTo = "DateTo"
        case read = "Read"
        case sender = "Sender"
        case relevantName = "RelevantName"
        case attachments = "Attachments"
        case canConfirm = "CanConfirm"
        case canAnswer = "CanAnswer"
        case confirmed = "Confirmed"
        case lifeTime = "LifeTime"
        case type = "Type"
        case recipientsCount = "RecipientsCount"
        case recipientsReadCount = "RecipientsProcessedCount"
    }
}

struct KomensAttachment: Codable, Identifiable {
    let id: String
    let name: String?
    let type: String?
    let size: Int?

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
        case type = "Type"
        case size = "Size"
    }
}

struct KomensSender: Codable, Identifiable {
    let id: String
    let type: String?
    let name: String?

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case type = "Type"
        case name = "Name"
    }
}

struct KomensMessageTypesResponse: Decodable {
    let messageTypes: [KomensMessageTypeOption]

    enum CodingKeys: String, CodingKey {
        case messageTypes = "MessageTypes"
    }
}

struct KomensMessageTypeOption: Decodable, Identifiable, Hashable {
    var id: String { abbreviation }
    let abbreviation: String
    let name: String
    let showEmailNotification: Bool?
    let hasTitle: Bool?
    let recipientsTypes: [KomensRecipientType]
    let showConfirmation: Bool?

    enum CodingKeys: String, CodingKey {
        case abbreviation = "Abbreviation"
        case name = "Name"
        case showEmailNotification = "ShowEmailNotification"
        case hasTitle = "HasTitle"
        case recipientsTypes = "RecipientsTypes"
        case showConfirmation = "ShowConfirmation"
    }
}

struct KomensRecipientType: Decodable, Identifiable, Hashable {
    var id: String { code }
    let code: String
    let name: String
    let showCopyForClassTeacher: Bool?
    let showCopyForParent: Bool?
    let typeOfSelection: String?
    let recipients: [KomensRecipient]

    enum CodingKeys: String, CodingKey {
        case code = "Code"
        case name = "Name"
        case showCopyForClassTeacher = "ShowCopyForClassTeacher"
        case showCopyForParent = "ShowCopyForParent"
        case typeOfSelection = "TypeOfSelection"
        case recipients = "Recipients"
    }

    enum Selection {
        case none, single, multiple
    }

    var selection: Selection {
        switch typeOfSelection?.uppercased() {
        case "ZERO": return .none
        case "ONE": return .single
        default: return .multiple
        }
    }
}

struct KomensRecipient: Decodable, Identifiable, Hashable {
    var id: String { code }
    let code: String
    let isDefault: Bool?
    let displayName: String?
    let name: String?

    var title: String {
        [displayName, name].firstNonEmpty ?? code
    }

    enum CodingKeys: String, CodingKey {
        case code = "Code"
        case isDefault = "IsDefault"
        case displayName = "DisplayName"
        case name = "Name"
    }
}

struct NewKomensMessage: Encodable {
    var messageType: String
    var title: String
    var text: String
    var recipientType: String
    var recipients: [String]
    var dateFrom: String? = nil
    var dateTo: String? = nil
    var previousMessageId: String? = nil
    var copyForClassTeacher = false
    var copyForParent = false
    var emailNotification = false
    var requireConfirmation = false

    enum CodingKeys: String, CodingKey {
        case messageType = "MessageType"
        case title = "Title"
        case text = "Text"
        case recipientType = "RecipientType"
        case recipients = "Recipients"
        case lifetime = "Lifetime"
        case dateFrom = "DateFrom"
        case dateTo = "DateTo"
        case previousMessageId = "PreviousMessageId"
        case copyForClassTeacher = "CopyForClassTeacher"
        case copyForParent = "CopyForParent"
        case emailNotification = "EmailNotification"
        case sendAsDirector = "SendAsDirector"
        case requireConfirmation = "RequireConfirmation"
        case typeOfRatingId = "TypeOfRatingId"
        case scale = "Scale"
        case attachments = "Attachments"
        case draftDate = "DraftDate"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(messageType, forKey: .messageType)
        try container.encode(title, forKey: .title)
        try container.encode(text, forKey: .text)
        try container.encode(recipientType, forKey: .recipientType)
        try container.encode(recipients, forKey: .recipients)
        try container.encodeNil(forKey: .lifetime)
        try container.encode(dateFrom, forKey: .dateFrom)
        try container.encode(dateTo, forKey: .dateTo)
        try container.encode(previousMessageId, forKey: .previousMessageId)
        try container.encode(copyForClassTeacher, forKey: .copyForClassTeacher)
        try container.encode(copyForParent, forKey: .copyForParent)
        try container.encode(emailNotification, forKey: .emailNotification)
        try container.encode(false, forKey: .sendAsDirector)
        try container.encode(requireConfirmation, forKey: .requireConfirmation)
        try container.encodeNil(forKey: .typeOfRatingId)
        try container.encodeNil(forKey: .scale)
        try container.encode([String](), forKey: .attachments)
        try container.encodeNil(forKey: .draftDate)
    }
}

struct HomeworksResponse: Decodable {
    let homeworks: [Homework]?

    enum CodingKeys: String, CodingKey {
        case homeworks = "Homeworks"
    }
}

struct Homework: Decodable, Identifiable {
    let id: String
    let dateStart: String?
    let dateEnd: String?
    let content: String?
    let notice: String?
    var done: Bool?
    let closed: Bool?
    let electronic: Bool?
    let hour: Int?
    let group: HomeworkRef?
    let subject: HomeworkRef?
    let teacher: HomeworkRef?
    let attachments: [KomensAttachment]?

    var startDate: Date? { BakiDate.parse(dateStart) }
    var dueDate: Date? { BakiDate.parse(dateEnd) }
    var isDone: Bool { done == true }
    var isClosed: Bool { closed == true }

    var subjectName: String {
        [subject?.name, subject?.abbrev].firstNonEmpty ?? "Úkol"
    }

    var contentText: String {
        let raw = (content ?? "").replacingOccurrences(of: "\\n", with: "\n")
        return cleanHTML(raw)
    }

    enum CodingKeys: String, CodingKey {
        case id = "ID"
        case dateStart = "DateStart"
        case dateEnd = "DateEnd"
        case content = "Content"
        case notice = "Notice"
        case done = "Done"
        case closed = "Closed"
        case electronic = "Electronic"
        case hour = "Hour"
        case group = "Group"
        case subject = "Subject"
        case teacher = "Teacher"
        case attachments = "Attachments"
    }
}

struct HomeworkRef: Decodable {
    let id: String?
    let abbrev: String?
    let name: String?

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case abbrev = "Abbrev"
        case name = "Name"
    }
}

struct AbsenceResponse: Decodable {
    let percentageThreshold: Double?
    let absences: [AbsenceDay]?
    let absencesPerSubject: [SubjectAbsence]?

    enum CodingKeys: String, CodingKey {
        case percentageThreshold = "PercentageThreshold"
        case absences = "Absences"
        case absencesPerSubject = "AbsencesPerSubject"
    }
}

struct AbsenceDay: Decodable, Identifiable {
    var id: String { date }
    let date: String
    let unsolved: Int
    let ok: Int
    let missed: Int
    let late: Int
    let soon: Int
    let school: Int
    let distanceTeaching: Int

    var parsedDate: Date? { BakiDate.parse(date) }

    var isEmpty: Bool {
        unsolved + ok + missed + late + soon + school + distanceTeaching == 0
    }

    enum CodingKeys: String, CodingKey {
        case date = "Date"
        case unsolved = "Unsolved"
        case ok = "Ok"
        case missed = "Missed"
        case late = "Late"
        case soon = "Soon"
        case school = "School"
        case distanceTeaching = "DistanceTeaching"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        date = try c.decode(String.self, forKey: .date)
        unsolved = (try? c.decodeIfPresent(Int.self, forKey: .unsolved)) ?? 0
        ok = (try? c.decodeIfPresent(Int.self, forKey: .ok)) ?? 0
        missed = (try? c.decodeIfPresent(Int.self, forKey: .missed)) ?? 0
        late = (try? c.decodeIfPresent(Int.self, forKey: .late)) ?? 0
        soon = (try? c.decodeIfPresent(Int.self, forKey: .soon)) ?? 0
        school = (try? c.decodeIfPresent(Int.self, forKey: .school)) ?? 0
        distanceTeaching = (try? c.decodeIfPresent(Int.self, forKey: .distanceTeaching)) ?? 0
    }
}

struct SubjectAbsence: Decodable, Identifiable {
    let id = UUID()
    let subjectName: String
    let lessonsCount: Int
    let base: Int
    let late: Int
    let soon: Int
    let school: Int
    let distanceTeaching: Int

    var percentage: Double {
        lessonsCount > 0 ? Double(base) / Double(lessonsCount) : 0
    }

    enum CodingKeys: String, CodingKey {
        case subjectName = "SubjectName"
        case lessonsCount = "LessonsCount"
        case base = "Base"
        case late = "Late"
        case soon = "Soon"
        case school = "School"
        case distanceTeaching = "DistanceTeaching"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        subjectName = (try? c.decodeIfPresent(String.self, forKey: .subjectName)) ?? "Předmět"
        lessonsCount = (try? c.decodeIfPresent(Int.self, forKey: .lessonsCount)) ?? 0
        base = (try? c.decodeIfPresent(Int.self, forKey: .base)) ?? 0
        late = (try? c.decodeIfPresent(Int.self, forKey: .late)) ?? 0
        soon = (try? c.decodeIfPresent(Int.self, forKey: .soon)) ?? 0
        school = (try? c.decodeIfPresent(Int.self, forKey: .school)) ?? 0
        distanceTeaching = (try? c.decodeIfPresent(Int.self, forKey: .distanceTeaching)) ?? 0
    }
}

struct StudentTimetableAbsenceResponse: Decodable, Sendable {
    let days: [StudentTimetableAbsenceDay]

    enum CodingKeys: String, CodingKey {
        case days = "Days"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        days = (try? c.decodeIfPresent([StudentTimetableAbsenceDay].self, forKey: .days)) ?? []
    }
}

struct StudentTimetableAbsenceStudent: Decodable, Sendable {
    let id: String?
    let name: String?
    let abbrev: String?

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
        case abbrev = "Abbrev"
    }
}

struct StudentTimetableAbsenceDay: Decodable, Sendable {
    let date: String
    let absences: [StudentLessonAbsence]

    var parsedDate: Date? { BakiDate.parse(date) }

    enum CodingKeys: String, CodingKey {
        case date = "Date"
        case absences = "Absences"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        date = (try? c.decode(String.self, forKey: .date)) ?? ""
        absences = (try? c.decodeIfPresent([StudentLessonAbsence].self, forKey: .absences)) ?? []
    }
}

struct StudentLessonAbsence: Decodable, Sendable {
    let minutes: Int?
    let absentType: String?
    let hourId: Int?
    let hourIndex: Int?
    let start: String?
    let startMinutes: Int?
    let duration: Int?
    let subject: StudentTimetableAbsenceStudent?

    var isOkOrSchool: Bool {
        let normalized = (absentType ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return normalized == "absentok" || normalized == "absentschool" || normalized == "ok" || normalized == "school"
    }

    enum CodingKeys: String, CodingKey {
        case minutes = "Minutes"
        case absentType = "AbsentType"
        case hourId = "HourId"
        case hourIndex = "HourIndex"
        case start = "Start"
        case duration = "Duration"
        case subject = "Subject"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        minutes = c.lenientInt(forKey: .minutes)
        absentType = try? c.decodeIfPresent(String.self, forKey: .absentType)
        hourId = c.lenientInt(forKey: .hourId)
        hourIndex = c.lenientInt(forKey: .hourIndex)
        // "Start" is either minutes since midnight or an "HH:mm" string.
        startMinutes = c.lenientInt(forKey: .start)
        start = try? c.decodeIfPresent(String.self, forKey: .start)
        duration = c.lenientInt(forKey: .duration)
        subject = try? c.decodeIfPresent(StudentTimetableAbsenceStudent.self, forKey: .subject)
    }
}

struct EventsResponse: Codable {
    let events: [BakiEvent]?

    enum CodingKeys: String, CodingKey {
        case events = "Events"
    }
}

struct BakiEventEntity: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let abbrev: String?
    let name: String?

    var displayName: String? {
        [name, abbrev].compactMap { $0?.nonEmptyTrimmed }.first { $0 != "()" }
    }

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case abbrev = "Abbrev"
        case name = "Name"
    }
}

struct BakiEvent: Codable, Identifiable, Sendable {
    let id: String
    let title: String?
    let description: String?
    let times: [BakiEventTime]?
    let eventType: BakiEventType?
    let classes: [BakiEventEntity]?
    let teachers: [BakiEventEntity]?
    let rooms: [BakiEventEntity]?
    let students: [BakiEventEntity]?
    let note: String?

    var displayTitle: String {
        title?.nonEmptyTrimmed ?? "Událost"
    }

    var plainDescription: String {
        cleanHTML(description ?? "")
    }

    var primaryStartDate: Date? {
        times?.compactMap { BakiDate.parse($0.startTime) }.min()
    }

    var typeLabel: String? {
        [eventType?.name, eventType?.abbrev].firstNonEmpty
    }

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case title = "Title"
        case description = "Description"
        case times = "Times"
        case eventType = "EventType"
        case classes = "Classes"
        case teachers = "Teachers"
        case rooms = "Rooms"
        case students = "Students"
        case note = "Note"
    }
}

struct BakiEventTime: Codable, Sendable {
    let wholeDay: Bool?
    let startTime: String?
    let endTime: String?

    enum CodingKeys: String, CodingKey {
        case wholeDay = "WholeDay"
        case startTime = "StartTime"
        case endTime = "EndTime"
    }
}

struct BakiEventType: Codable, Sendable {
    let abbrev: String?
    let name: String?

    enum CodingKeys: String, CodingKey {
        case abbrev = "Abbrev"
        case name = "Name"
    }
}

struct UserEnabledModule: Decodable, Identifiable, Hashable {
    let module: String
    let rights: [String]

    var id: String { module }

    var displayName: String {
        switch module {
        case "Komens": return "Komens"
        case "Marks": return "Známky"
        case "Timetable": return "Rozvrh"
        case "Absence": return "Absence"
        case "Homeworks": return "Úkoly"
        case "Subjects": return "Předměty"
        case "Substitutions": return "Suplování"
        case "Events": return "Akce"
        case "Gdpr": return "GDPR"
        case "Campaign": return "Informační kanál"
        case "Documents": return "Dokumenty"
        case "Payments", "ClassFund": return "Třídní fond"
        case "AccessSystem": return "Přístupový systém"
        case "WebModules": return "Webové moduly"
        default: return module
        }
    }

    var systemImage: String {
        switch module {
        case "Komens": return "envelope"
        case "Marks": return "list.number"
        case "Timetable": return "calendar"
        case "Absence": return "person.badge.clock"
        case "Homeworks": return "checklist"
        case "Subjects": return "book.pages"
        case "Substitutions": return "arrow.triangle.2.circlepath"
        case "Events": return "sparkles"
        case "Gdpr": return "hand.raised"
        case "Campaign": return "megaphone"
        case "Documents": return "doc.text"
        case "Payments", "ClassFund": return "creditcard"
        case "AccessSystem": return "sensor.tag.radiowaves.forward"
        case "WebModules": return "safari"
        default: return "square.grid.2x2"
        }
    }

    enum CodingKeys: String, CodingKey {
        case module = "Module"
        case rights = "Rights"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.module = ((try? c.decodeIfPresent(String.self, forKey: .module)) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.rights = ((try? c.decodeIfPresent([String].self, forKey: .rights)) ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}

struct UserActualSemester: Decodable, Hashable {
    let semesterId: String?
    let from: String?
    let to: String?

    var displayTitle: String? {
        semesterId?.nonEmptyTrimmed.map { "\($0). pololetí" }
    }

    @MainActor
    var dateRangeText: String? {
        let start = from.map { BakiDate.formatCzechDate($0) }?.nonEmptyTrimmed
        let end = to.map { BakiDate.formatCzechDate($0) }?.nonEmptyTrimmed
        switch (start, end) {
        case let (start?, end?): return "\(start) – \(end)"
        case let (start?, nil): return "Od \(start)"
        case let (nil, end?): return "Do \(end)"
        case (nil, nil): return nil
        }
    }

    enum CodingKeys: String, CodingKey {
        case semesterId = "SemesterId"
        case from = "From"
        case to = "To"
    }
}

struct UserSettingModules: Decodable, Hashable {
    struct Common: Decodable, Hashable {
        let actualSemester: UserActualSemester?

        enum CodingKeys: String, CodingKey {
            case actualSemester = "ActualSemester"
        }
    }

    let common: Common?

    enum CodingKeys: String, CodingKey {
        case common = "Common"
    }
}

struct UserInfo: Decodable {
    let userUID: String?
    let fullName: String?
    let schoolOrganizationName: String?
    let schoolType: String?
    let userType: String?
    let userTypeText: String?
    let studyYear: Int?
    let schoolClass: HomeworkRef?
    let students: [HomeworkRef]?
    let campaignCategoryCode: String?
    let enabledModules: [UserEnabledModule]
    let settingModules: UserSettingModules?

    var schoolName: String? {
        let placeholders = ["název školy", "nazev skoly"]
        guard let name = schoolOrganizationName?.nonEmptyTrimmed, !placeholders.contains(name.lowercased()) else { return nil }
        return name
    }

    var displayName: String {
        let full = fullName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return full.split(separator: ",").first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? full
    }

    var trimmedFullName: String? { fullName?.nonEmptyTrimmed }

    var trimmedSchoolType: String? { schoolType?.nonEmptyTrimmed }

    var trimmedUserUID: String? { userUID?.nonEmptyTrimmed }

    /// The student ID the timetable endpoint expects: the last five characters of the user/student ID.
    var studentIdForTimetable: String? {
        (students?.first?.id?.nonEmptyTrimmed ?? trimmedUserUID).map { String($0.suffix(5)) }
    }

    var className: String? {
        (schoolClass?.abbrev ?? schoolClass?.name)?.nonEmptyTrimmed
    }

    var displayUserType: String? {
        guard let raw = [userTypeText, userType].firstNonEmpty else { return nil }
        switch raw.lowercased() {
        case "student": return "Žák"
        case "parent", "parents": return "Rodič"
        case "teacher": return "Učitel"
        case "admin": return "Správce"
        default: return raw
        }
    }

    var fullClassName: String? {
        schoolClass?.name?.nonEmptyTrimmed ?? className
    }

    var actualSemester: UserActualSemester? {
        settingModules?.common?.actualSemester
    }

    var activeModules: [UserEnabledModule] {
        enabledModules.filter { !$0.module.isEmpty && !$0.rights.isEmpty }
    }

    enum CodingKeys: String, CodingKey {
        case userUID = "UserUID"
        case fullName = "FullName"
        case schoolOrganizationName = "SchoolOrganizationName"
        case schoolType = "SchoolType"
        case userType = "UserType"
        case userTypeText = "UserTypeText"
        case studyYear = "StudyYear"
        case schoolClass = "Class"
        case students = "Students"
        case campaignCategoryCode = "CampaignCategoryCode"
        case enabledModules = "EnabledModules"
        case settingModules = "SettingModules"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.userUID = try? c.decodeIfPresent(String.self, forKey: .userUID)
        self.fullName = try? c.decodeIfPresent(String.self, forKey: .fullName)
        self.schoolOrganizationName = try? c.decodeIfPresent(String.self, forKey: .schoolOrganizationName)
        self.schoolType = try? c.decodeIfPresent(String.self, forKey: .schoolType)
        self.userType = try? c.decodeIfPresent(String.self, forKey: .userType)
        self.userTypeText = try? c.decodeIfPresent(String.self, forKey: .userTypeText)
        self.studyYear = try? c.decodeIfPresent(Int.self, forKey: .studyYear)
        self.schoolClass = try? c.decodeIfPresent(HomeworkRef.self, forKey: .schoolClass)
        self.students = try? c.decodeIfPresent([HomeworkRef].self, forKey: .students)
        self.campaignCategoryCode = try? c.decodeIfPresent(String.self, forKey: .campaignCategoryCode)
        self.enabledModules = (try? c.decodeIfPresent([UserEnabledModule].self, forKey: .enabledModules)) ?? []
        self.settingModules = try? c.decodeIfPresent(UserSettingModules.self, forKey: .settingModules)
    }
}

struct FinalMarksResponse: Decodable {
    let certificateTerms: [CertificateTerm]

    enum CodingKeys: String, CodingKey {
        case certificateTerms = "CertificateTerms"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.certificateTerms = (try? container.decode([CertificateTerm].self, forKey: .certificateTerms)) ?? []
    }
}

struct CertificateTerm: Decodable, Identifiable {
    var id: String { "\(schoolYear)_\(semester)_\(grade ?? 0)" }

    let finalMarks: [FinalMark]
    let subjects: [Subject]
    let gradeName: String?
    let grade: Int?
    let yearInSchool: Int?
    let schoolYear: String
    let semester: String
    let semesterName: String?
    let closed: Bool?
    let achievementText: String?
    let marksAverage: Double?
    let absentHours: Int?
    let notExcusedHours: Int?
    let certificateDate: String?

    enum CodingKeys: String, CodingKey {
        case finalMarks = "FinalMarks"
        case subjects = "Subjects"
        case gradeName = "GradeName"
        case grade = "Grade"
        case yearInSchool = "YearInSchool"
        case schoolYear = "SchoolYear"
        case semester = "Semester"
        case semesterName = "SemesterName"
        case closed = "Closed"
        case achievementText = "AchievementText"
        case marksAverage = "MarksAverage"
        case absentHours = "AbsentHours"
        case notExcusedHours = "NotExcusedHours"
        case certificateDate = "CertificateDate"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.finalMarks = (try? container.decode([FinalMark].self, forKey: .finalMarks)) ?? []
        self.subjects = (try? container.decode([Subject].self, forKey: .subjects)) ?? []
        self.gradeName = try? container.decodeIfPresent(String.self, forKey: .gradeName)
        self.grade = try? container.decodeIfPresent(Int.self, forKey: .grade)
        self.yearInSchool = try? container.decodeIfPresent(Int.self, forKey: .yearInSchool)
        self.schoolYear = (try? container.decodeIfPresent(String.self, forKey: .schoolYear)) ?? ""
        self.semester = (try? container.decodeIfPresent(String.self, forKey: .semester)) ?? ""
        self.semesterName = try? container.decodeIfPresent(String.self, forKey: .semesterName)
        self.closed = try? container.decodeIfPresent(Bool.self, forKey: .closed)
        self.achievementText = try? container.decodeIfPresent(String.self, forKey: .achievementText)
        self.marksAverage = container.lenientDouble(forKey: .marksAverage)
        self.absentHours = try? container.decodeIfPresent(Int.self, forKey: .absentHours)
        self.notExcusedHours = try? container.decodeIfPresent(Int.self, forKey: .notExcusedHours)
        self.certificateDate = try? container.decodeIfPresent(String.self, forKey: .certificateDate)
    }

    var displayTitle: String {
        "\(schoolYear) · \(semesterTitle)"
    }

    var semesterTitle: String {
        let semStr = semesterName?.nonEmptyTrimmed ?? semester
        let termStr: String
        if semStr.localizedCaseInsensitiveContains("pol") {
            termStr = semStr
        } else if semStr.hasPrefix("1") {
            termStr = "1. pololetí"
        } else if semStr.hasPrefix("2") {
            termStr = "2. pololetí"
        } else {
            termStr = "\(semStr). pololetí"
        }
        return termStr
    }

    var gradeSubtitle: String? {
        if let g = grade, g > 0 {
            return "\(g). ročník"
        }
        if let gn = gradeName?.nonEmptyTrimmed {
            switch gn.lowercased() {
            case "first": return "1. ročník"
            case "second": return "2. ročník"
            case "third": return "3. ročník"
            case "fourth": return "4. ročník"
            default:
                if gn.localizedCaseInsensitiveContains("ročník") {
                    return gn
                }
                return "\(gn) ročník"
            }
        }
        if let y = yearInSchool, y > 0 {
            return "\(y). ročník"
        }
        return nil
    }

    private func subject(for subjectId: String) -> Subject? {
        subjects.first { $0.id == subjectId }
    }

    func subjectDisplay(for mark: FinalMark) -> (name: String, abbrev: String?) {
        // Subject names are trimmed when decoded.
        let subject = subject(for: mark.subjectId)
        let name = subject?.name ?? ""
        let abbrev = subject?.abbrev ?? ""
        let displayName = !name.isEmpty ? name : (!abbrev.isEmpty ? abbrev : "Předmět")
        let shownAbbrev = !abbrev.isEmpty && abbrev != displayName ? abbrev : nil
        return (displayName, shownAbbrev)
    }

    static func sortedNewestFirst(_ terms: [CertificateTerm]) -> [CertificateTerm] {
        terms.sorted { t1, t2 in
            if t1.schoolYear != t2.schoolYear {
                return t1.schoolYear > t2.schoolYear
            }
            return t1.semester > t2.semester
        }
    }
}

struct FinalMark: Decodable, Identifiable {
    let id: String
    let markText: String
    let subjectId: String
    let markDate: String?

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case markText = "MarkText"
        case subjectId = "SubjectId"
        case markDate = "MarkDate"
    }
}

struct SubjectsResponse: Decodable {
    let subjects: [SubjectInfo]

    enum CodingKeys: String, CodingKey {
        case subjects = "Subjects"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.subjects = (try? container.decode([SubjectInfo].self, forKey: .subjects)) ?? []
    }
}

struct SubjectInfo: Decodable, Identifiable, Hashable {
    var id: String { subjectID }
    let subjectID: String
    let subjectName: String
    let subjectAbbrev: String
    let teacherName: String?

    var displayName: String {
        subjectName.isEmpty ? (subjectAbbrev.isEmpty ? "Předmět" : subjectAbbrev) : subjectName
    }

    var displayAbbrev: String {
        subjectAbbrev.isEmpty ? subjectName : subjectAbbrev
    }

    init(
        subjectID: String,
        subjectName: String,
        subjectAbbrev: String,
        teacherName: String? = nil
    ) {
        self.subjectID = subjectID
        self.subjectName = subjectName
        self.subjectAbbrev = subjectAbbrev
        self.teacherName = teacherName
    }

    enum CodingKeys: String, CodingKey {
        case subjectID = "SubjectID"
        case subjectName = "SubjectName"
        case subjectAbbrev = "SubjectAbbrev"
        case teacherName = "TeacherName"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.subjectID = ((try? c.decodeIfPresent(String.self, forKey: .subjectID)) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.subjectName = ((try? c.decodeIfPresent(String.self, forKey: .subjectName)) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.subjectAbbrev = ((try? c.decodeIfPresent(String.self, forKey: .subjectAbbrev)) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.teacherName = (try? c.decodeIfPresent(String.self, forKey: .teacherName))?.nonEmptyTrimmed
    }

    func withTeacherName(_ teacherName: String) -> SubjectInfo {
        SubjectInfo(subjectID: subjectID, subjectName: subjectName, subjectAbbrev: subjectAbbrev, teacherName: teacherName)
    }
}

struct SubjectThemesResponse: Decodable {
    let subject: Subject?
    let themes: [SubjectTheme]

    enum CodingKeys: String, CodingKey {
        case subject = "Subject"
        case themes = "Themes"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.subject = try? c.decodeIfPresent(Subject.self, forKey: .subject)
        self.themes = (try? c.decode([SubjectTheme].self, forKey: .themes)) ?? []
    }
}

struct SubjectTheme: Decodable, Hashable {
    let date: String
    let theme: String
    let note: String
    let hourCaption: String
    let lessonLabel: String

    var parsedDate: Date? { BakiDate.parse(date) }

    enum CodingKeys: String, CodingKey {
        case date = "Date"
        case theme = "Theme"
        case note = "Note"
        case hourCaption = "HourCaption"
        case lessonLabel = "LessonLabel"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.date = ((try? c.decodeIfPresent(String.self, forKey: .date)) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.theme = ((try? c.decodeIfPresent(String.self, forKey: .theme)) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.note = ((try? c.decodeIfPresent(String.self, forKey: .note)) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.hourCaption = ((try? c.decodeIfPresent(String.self, forKey: .hourCaption)) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.lessonLabel = ((try? c.decodeIfPresent(String.self, forKey: .lessonLabel)) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Substitutions

struct SubstitutionsResponse: Decodable, Sendable {
    let from: String?
    let to: String?
    let changes: [SubstitutionChange]

    var fromDate: Date? { BakiDate.parse(from) }
    var toDate: Date? { BakiDate.parse(to) }

    enum CodingKeys: String, CodingKey {
        case from = "From"
        case to = "To"
        case changes = "Changes"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        from = try? c.decodeIfPresent(String.self, forKey: .from)
        to = try? c.decodeIfPresent(String.self, forKey: .to)
        changes = (try? c.decodeIfPresent([SubstitutionChange].self, forKey: .changes)) ?? []
    }
}

struct SubstitutionChange: Decodable, Identifiable, Hashable, Sendable {
    var id: String {
        "\(day ?? "")|\(hours ?? "")|\(changeType ?? "")|\(description ?? "")|\(changeSubject ?? "")|\(time ?? "")"
    }

    let changeSubject: String?
    let day: String?
    let hours: String?
    let changeType: String?
    let description: String?
    let time: String?
    let typeAbbrev: String?
    let typeName: String?

    var parsedDay: Date? { BakiDate.parse(day) }

    var localizedChangeType: String {
        let raw = [typeName, changeType].firstNonEmpty ?? ""
        switch raw.lowercased() {
        case "canceled", "cancelled": return "Odpadá"
        case "added": return "Přidáno"
        case "removed": return "Vyjmuto"
        case "roomchanged": return "Změna učebny"
        case "substitution": return "Suplování"
        default: return raw.isEmpty ? "Změna" : raw
        }
    }

    var displayTitle: String {
        changeSubject?.nonEmptyTrimmed ?? localizedChangeType
    }

    var displayDescription: String {
        description?.nonEmptyTrimmed.map(Change.localizeCzech) ?? localizedChangeType
    }

    enum CodingKeys: String, CodingKey {
        case changeSubject = "ChangeSubject"
        case day = "Day"
        case hours = "Hours"
        case changeType = "ChangeType"
        case description = "Description"
        case time = "Time"
        case typeAbbrev = "TypeAbbrev"
        case typeName = "TypeName"
    }
}

// MARK: - Pedagogical Measures

struct PedagogicalMeasuresResponse: Decodable, Sendable {
    let pedagogicalMeasures: [PedagogicalMeasure]

    enum CodingKeys: String, CodingKey {
        case pedagogicalMeasures = "PedagogicalMeasures"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pedagogicalMeasures = (try? c.decodeIfPresent([PedagogicalMeasure].self, forKey: .pedagogicalMeasures)) ?? []
    }
}

struct PedagogicalMeasure: Decodable, Identifiable, Hashable, Sendable {
    var id: String {
        "\(schoolYear ?? "")|\(semester ?? "")|\(date ?? "")|\(typeId ?? "")|\(typeLabel ?? "")|\(text ?? "")"
    }

    let schoolYear: String?
    let semester: String?
    let typeLabel: String?
    let date: String?
    let typeId: String?
    let text: String?

    var parsedDate: Date? { BakiDate.parse(date) }

    var plainText: String {
        cleanHTML(text ?? "")
    }

    var isPraise: Bool {
        let label = typeLabel?.lowercased() ?? ""
        let code = typeId?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        return label.contains("pochval") || code.hasPrefix("p")
    }

    enum CodingKeys: String, CodingKey {
        case schoolYear = "SchoolYear"
        case semester = "Semester"
        case typeLabel = "TypeLabel"
        case date = "Date"
        case typeId = "TypeId"
        case text = "Text"
    }
}

// MARK: - Class Fund / Payments

struct ClassFundSummary: Decodable, Sendable {
    let studentNameWithClass: String?
    let balance: Double
    let spent: Double

    enum CodingKeys: String, CodingKey {
        case studentNameWithClass = "StudentNameWithClass"
        case balance = "Balance"
        case spent = "Spent"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        studentNameWithClass = try? c.decodeIfPresent(String.self, forKey: .studentNameWithClass)
        balance = (try? c.decodeIfPresent(Double.self, forKey: .balance)) ?? 0
        spent = (try? c.decodeIfPresent(Double.self, forKey: .spent)) ?? 0
    }
}

struct ClassFundResponse: Decodable, Sendable {
    let monthlyData: [ClassFundMonth]

    enum CodingKeys: String, CodingKey {
        case monthlyData = "MonthlyData"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        monthlyData = (try? c.decodeIfPresent([ClassFundMonth].self, forKey: .monthlyData)) ?? []
    }
}

struct ClassFundMonth: Decodable, Identifiable, Sendable {
    var id: String { date }
    let date: String
    let monthlyBalance: Double
    let items: [ClassFundItem]

    var parsedDate: Date? { BakiDate.parse(date) }

    enum CodingKeys: String, CodingKey {
        case date = "Date"
        case monthlyBalance = "MonthlyBalance"
        case items = "Items"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        date = (try? c.decode(String.self, forKey: .date)) ?? ""
        monthlyBalance = (try? c.decodeIfPresent(Double.self, forKey: .monthlyBalance)) ?? 0
        items = (try? c.decodeIfPresent([ClassFundItem].self, forKey: .items)) ?? []
    }
}

struct ClassFundItem: Decodable, Identifiable, Hashable, Sendable {
    var id: String { "\(date)|\(description)|\(amount)" }
    let description: String
    let date: String
    let amount: Double

    var parsedDate: Date? { BakiDate.parse(date) }

    enum CodingKeys: String, CodingKey {
        case description = "Description"
        case date = "Date"
        case amount = "Amount"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        description = ((try? c.decodeIfPresent(String.self, forKey: .description)) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        date = (try? c.decodeIfPresent(String.self, forKey: .date)) ?? ""
        amount = (try? c.decodeIfPresent(Double.self, forKey: .amount)) ?? 0
    }
}

struct ClassFundPaymentInfo: Decodable, Sendable {
    let instructions: String?
    let bankAccount: String?
    let variableSymbol: String?
    let specificSymbol: String?
    let amount: Double?
    let message: String?

    enum CodingKeys: String, CodingKey {
        case instructions = "Instructions"
        case bankAccount = "BankAccount"
        case variableSymbol = "VariableSymbol"
        case specificSymbol = "SpecificSymbol"
        case amount = "Amount"
        case message = "Message"
    }

    /// Payment symbols come as text or numbers; 0 means none.
    private static func decodeSymbol(from c: KeyedDecodingContainer<CodingKeys>, forKey key: CodingKeys) -> String? {
        c.lenientString(forKey: key)?.nonEmptyTrimmed.flatMap { $0 == "0" ? nil : $0 }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        instructions = try? c.decodeIfPresent(String.self, forKey: .instructions)
        bankAccount = try? c.decodeIfPresent(String.self, forKey: .bankAccount)
        variableSymbol = Self.decodeSymbol(from: c, forKey: .variableSymbol)
        specificSymbol = Self.decodeSymbol(from: c, forKey: .specificSymbol)
        amount = try? c.decodeIfPresent(Double.self, forKey: .amount)
        message = try? c.decodeIfPresent(String.self, forKey: .message)
    }
}

// MARK: - GDPR

struct GdprCommissionersResponse: Decodable, Sendable {
    let commissioners: [GdprCommissioner]

    enum CodingKeys: String, CodingKey {
        case commissioners = "Commissioners"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        commissioners = (try? c.decodeIfPresent([GdprCommissioner].self, forKey: .commissioners)) ?? []
    }
}

struct GdprCommissioner: Decodable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let mobile: String?
    let phone: String?
    let email: String?
    let web: String?
    let dataBox: String?

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
        case mobile = "Mobile"
        case phone = "Phone"
        case email = "Email"
        case web = "Web"
        case dataBox = "DataBox"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? UUID().uuidString
        name = ((try? c.decodeIfPresent(String.self, forKey: .name)) ?? "Pověřenec GDPR")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        mobile = try? c.decodeIfPresent(String.self, forKey: .mobile)
        phone = try? c.decodeIfPresent(String.self, forKey: .phone)
        email = try? c.decodeIfPresent(String.self, forKey: .email)
        web = try? c.decodeIfPresent(String.self, forKey: .web)
        dataBox = try? c.decodeIfPresent(String.self, forKey: .dataBox)
    }
}

// MARK: - Web Modules

struct WebModulesResponse: Decodable, Sendable {
    let webModules: [WebModuleItem]
    let dashboard: WebModuleItem?

    enum CodingKeys: String, CodingKey {
        case webModules = "WebModules"
        case dashboard = "Dashboard"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        webModules = (try? c.decodeIfPresent([WebModuleItem].self, forKey: .webModules)) ?? []
        dashboard = try? c.decodeIfPresent(WebModuleItem.self, forKey: .dashboard)
    }
}

struct WebModuleItem: Decodable, Identifiable, Hashable, Sendable {
    var id: String { "\(url ?? "")|\(name ?? "")|\(iconId ?? "")" }
    let iconId: String?
    let name: String?
    let url: String?
    let subMenu: [WebModuleItem]?

    var displayName: String {
        name?.nonEmptyTrimmed ?? "Webový modul"
    }

    var systemImage: String {
        let key = (iconId ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch key {
        case let k where k.contains("dokument"): return "doc.text"
        case let k where k.contains("vyukov") || k.contains("zdroj") || k.contains("teaching"): return "books.vertical"
        case let k where k.contains("anket") || k.contains("dotaz"): return "checklist"
        case let k where k.contains("potvrz") || k.contains("cert"): return "doc.badge.gearshape"
        case let k where k.contains("platb") || k.contains("fond"): return "creditcard"
        case let k where k.contains("gdpr"): return "hand.raised"
        default: return "safari"
        }
    }

    enum CodingKeys: String, CodingKey {
        case iconId = "IconId"
        case name = "Name"
        case url = "Url"
        case subMenu = "SubMenu"
    }
}

// MARK: - Campaign / Infochannel

struct CampaignResponse: Decodable, Sendable {
    let banners: [CampaignBanner]

    enum CodingKeys: String, CodingKey {
        case banners
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        banners = (try? c.decodeIfPresent([CampaignBanner].self, forKey: .banners)) ?? []
    }
}

struct CampaignBanner: Decodable, Identifiable, Hashable, Sendable {
    var id: Int { messageId }
    let messageId: Int
    let imageUrl: String?
    let linkUrl: String?
    let priority: Int

    enum CodingKeys: String, CodingKey {
        case messageId
        case imageUrl
        case linkUrl
        case priority
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        messageId = (try? c.decodeIfPresent(Int.self, forKey: .messageId)) ?? 0
        imageUrl = try? c.decodeIfPresent(String.self, forKey: .imageUrl)
        linkUrl = try? c.decodeIfPresent(String.self, forKey: .linkUrl)
        priority = (try? c.decodeIfPresent(Int.self, forKey: .priority)) ?? 0
    }
}

// MARK: - Komens Concepts

struct KomensConceptsResponse: Decodable, Sendable {
    let messages: [KomensConcept]

    enum CodingKeys: String, CodingKey {
        case messages = "Messages"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        messages = (try? c.decodeIfPresent([KomensConcept].self, forKey: .messages)) ?? []
    }
}

struct KomensConcept: Decodable, Identifiable, Hashable, Sendable {
    let id: String
    let title: String?
    let text: String?
    let messageType: String?
    let inserted: String?
    let modified: String?
    let attachmentsCount: Int
    let recipientsCount: Int

    var plainText: String {
        cleanHTML(text ?? "")
    }

    var effectiveDateString: String? {
        modified ?? inserted
    }

    var parsedDate: Date? {
        BakiDate.parse(effectiveDateString)
    }

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case title = "Title"
        case text = "Text"
        case messageType = "MessageType"
        case inserted = "Inserted"
        case modified = "Modified"
        case attachmentsCount = "AttachmentsCount"
        case recipientsCount = "RecipientsCount"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenientString(forKey: .id) ?? UUID().uuidString
        title = try? c.decodeIfPresent(String.self, forKey: .title)
        text = try? c.decodeIfPresent(String.self, forKey: .text)
        messageType = try? c.decodeIfPresent(String.self, forKey: .messageType)
        inserted = try? c.decodeIfPresent(String.self, forKey: .inserted)
        modified = try? c.decodeIfPresent(String.self, forKey: .modified)
        attachmentsCount = (try? c.decodeIfPresent(Int.self, forKey: .attachmentsCount)) ?? 0
        recipientsCount = (try? c.decodeIfPresent(Int.self, forKey: .recipientsCount)) ?? 0
    }
}
