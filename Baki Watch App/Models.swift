import Foundation

struct Subject: Decodable, Identifiable {
    let id: String
    let abbrev: String
    let name: String

    /// Short label for compact rows: the abbreviation, else the name.
    var displayName: String { abbrev.isEmpty ? name : abbrev }
    /// Full label for detail screens: the name, else the abbreviation.
    var fullName: String { name.isEmpty ? abbrev : name }
    /// The abbreviation when it adds something next to `fullName`.
    var distinctAbbrev: String? {
        guard !abbrev.isEmpty, !name.isEmpty, abbrev.lowercased() != name.lowercased() else { return nil }
        return abbrev
    }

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

struct Teacher: Decodable, Identifiable {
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

struct Room: Decodable, Identifiable {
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
    let hours: [Hour]
    let days: [Day]
    let subjects: [Subject]?
    let teachers: [Teacher]?
    let rooms: [Room]?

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
        hours = try container.decode([Hour].self, forKey: .hours)
        days = try container.decode([Day].self, forKey: .days)
        subjects = try container.decodeIfPresent([Subject].self, forKey: .subjects)
        teachers = try container.decodeIfPresent([Teacher].self, forKey: .teachers)
        rooms = try container.decodeIfPresent([Room].self, forKey: .rooms)

        hoursById = Self.index(hours, by: \.id)
        subjectsById = Self.index(subjects ?? [], by: \.id)
        teachersById = Self.index(teachers ?? [], by: \.id)
        roomsById = Self.index(rooms ?? [], by: \.id)
    }

    private static func index<T, Key: Hashable>(_ items: [T], by key: KeyPath<T, Key>) -> [Key: T] {
        Dictionary(items.map { ($0[keyPath: key], $0) }, uniquingKeysWith: { first, _ in first })
    }
}

struct Hour: Decodable, Identifiable {
    let id: Int
    let caption: String
    let beginTime: String
    let endTime: String

    /// "08:00 – 08:45", or nil when either time is missing.
    var timeRange: String? {
        beginTime.isEmpty || endTime.isEmpty ? nil : "\(beginTime) – \(endTime)"
    }

    func dates(on baseDate: Date) -> (start: Date, end: Date)? {
        let beg = beginTime.split(separator: ":")
        let end = endTime.split(separator: ":")
        guard beg.count >= 2, end.count >= 2,
              let bH = Int(beg[0]), let bM = Int(beg[1]),
              let eH = Int(end[0]), let eM = Int(end[1]),
              let s = Calendar.current.date(bySettingHour: bH, minute: bM, second: 0, of: baseDate),
              let e = Calendar.current.date(bySettingHour: eH, minute: eM, second: 0, of: baseDate) else {
            return nil
        }
        return (s, e)
    }

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case caption = "Caption"
        case beginTime = "BeginTime"
        case endTime = "EndTime"
    }
}

struct Day: Decodable, Identifiable {
    var id: String { date }
    let atoms: [Atom]
    let dayOfWeek: Int
    let date: String
    let dayDescription: String?
    let dayType: String?

    enum CodingKeys: String, CodingKey {
        case atoms = "Atoms"
        case dayOfWeek = "DayOfWeek"
        case date = "Date"
        case dayDescription = "DayDescription"
        case dayType = "DayType"
    }
}

struct Atom: Decodable, Identifiable {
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

struct Change: Decodable {
    let changeType: String?
    let description: String?
    let typeName: String?

    var displayDescription: String {
        let raw = [description, typeName, changeType]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        return raw.map(Self.localizeCzech) ?? "Změna výuky"
    }

    var displayTypeName: String {
        let raw = [typeName, changeType]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        return raw.map(Self.localizeCzech) ?? "Změna rozvrhu"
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

struct MarksResponse: Decodable {
    let subjects: [SubjectMarks]

    enum CodingKeys: String, CodingKey {
        case subjects = "Subjects"
    }
}

struct SubjectMarks: Decodable, Identifiable {
    var id: String { subject.id }
    var marks: [Mark]
    let subject: Subject
    let averageText: String?
    let subjectNote: String?

    var markItems: [SubjectMark] {
        marks.map { SubjectMark(mark: $0, subject: subject, averageText: averageText, subjectNote: subjectNote) }
    }

    var sortedNewestFirst: SubjectMarks {
        var copy = self
        copy.marks = marks.sortedNewestFirst { $0 }
        return copy
    }

    enum CodingKeys: String, CodingKey {
        case marks = "Marks"
        case subject = "Subject"
        case averageText = "AverageText"
        case subjectNote = "SubjectNote"
    }
}

/// A mark together with the subject it belongs to.
struct SubjectMark: Identifiable {
    var id: String { mark.id }
    let mark: Mark
    let subject: Subject
    let averageText: String?
    let subjectNote: String?

    /// Every mark of every subject, newest first.
    static func recent(from subjects: [SubjectMarks]) -> [SubjectMark] {
        subjects.flatMap(\.markItems).sortedNewestFirst(by: \.mark)
    }
}

extension Array {
    /// Newest mark first; marks from the same moment put new ones first, then the higher id.
    func sortedNewestFirst(by mark: (Element) -> Mark) -> [Element] {
        map { (element: $0, mark: mark($0), date: mark($0).parsedDate ?? .distantPast) }
            .sorted { a, b in
                if a.date != b.date { return a.date > b.date }
                let (aNew, bNew) = (a.mark.isNew == true, b.mark.isNew == true)
                if aNew != bNew { return aNew }
                return a.mark.id > b.mark.id
            }
            .map(\.element)
    }
}

struct Mark: Decodable, Identifiable {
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

    /// The calculated mark when it differs from the shown one.
    var distinctCalculatedText: String? {
        guard let calculated = calculatedMarkText?.nonBlank, calculated != displayText else { return nil }
        return calculated
    }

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
        if let intWeight = try? container.decodeIfPresent(Int.self, forKey: .weight) {
            self.weight = intWeight
        } else if let doubleWeight = try? container.decodeIfPresent(Double.self, forKey: .weight) {
            self.weight = Int(doubleWeight)
        } else {
            self.weight = nil
        }
        self.isNew = try? container.decodeIfPresent(Bool.self, forKey: .isNew)
        self.calculatedMarkText = try? container.decodeIfPresent(String.self, forKey: .calculatedMarkText)
        self.classRankText = try? container.decodeIfPresent(String.self, forKey: .classRankText)
    }
}

struct KomensResponse: Decodable {
    let messages: [KomensMessage]?

    enum CodingKeys: String, CodingKey {
        case messages = "Messages"
    }
}

struct KomensMessage: Decodable, Identifiable {
    let id: String
    let title: String?
    let text: String?
    let sentDate: String?
    let dateFrom: String?
    var read: Bool?
    let sender: KomensSender?
    let relevantName: String?

    var senderName: String? {
        guard let name = sender?.name ?? relevantName, !name.isEmpty else { return nil }
        return name
    }

    /// The sender without the role the school appends in brackets: "Mgr. Jan Novák(ředitelství)"
    /// is shown as "Mgr. Jan Novák".
    var senderPersonName: String? {
        guard let senderName else { return nil }
        let name = senderName
            .replacingOccurrences(of: #"\s*\([^)]*\)"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? senderName : name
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
        case read = "Read"
        case sender = "Sender"
        case relevantName = "RelevantName"
    }
}

struct KomensSender: Decodable {
    let name: String?

    enum CodingKeys: String, CodingKey {
        case name = "Name"
    }
}

/// Only counted on the watch; attachments are opened on the phone.
struct HomeworkAttachment: Decodable {
    let id: String

    enum CodingKeys: String, CodingKey {
        case id = "Id"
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
    let subject: HomeworkRef?
    let teacher: HomeworkRef?
    let attachments: [HomeworkAttachment]?

    var dueDate: Date? { BakiDate.parse(dateEnd) }
    var isDone: Bool { done == true }
    var isClosed: Bool { closed == true }

    var subjectName: String {
        subject?.name?.nonBlank ?? subject?.abbrev?.nonBlank ?? "Úkol"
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
        case subject = "Subject"
        case teacher = "Teacher"
        case attachments = "Attachments"
    }
}

struct HomeworkRef: Decodable {
    let abbrev: String?
    let name: String?

    enum CodingKeys: String, CodingKey {
        case abbrev = "Abbrev"
        case name = "Name"
    }
}

extension String {
    /// The string without surrounding whitespace, or nil when nothing is left.
    var nonBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

extension Error {
    /// True for errors that only mean the request was cancelled, which screens ignore.
    var isCancellation: Bool {
        self is CancellationError || (self as? URLError)?.code == .cancelled
    }
}

/// One timetable slot: the atom shown for an hour of a day, with its references resolved.
struct Lesson: Identifiable {
    enum TimeStatus {
        case upcoming, ongoing, finished
    }

    let atom: Atom
    let day: Day
    let hour: Hour
    let subject: Subject?
    let teacher: Teacher?
    let room: Room?
    let start: Date
    let end: Date

    var id: String { "\(day.date)_\(atom.id)" }

    func status(at now: Date) -> TimeStatus {
        if now < start { return .upcoming }
        return now < end ? .ongoing : .finished
    }

    /// The lesson to show first: the ongoing one, else the next one, preferring lessons that aren't cancelled.
    static func focusIndex(in lessons: [Lesson], at now: Date = Date()) -> Int {
        let preferences: [(Lesson) -> Bool] = [
            { !$0.atom.isCancelled && $0.status(at: now) == .ongoing },
            { !$0.atom.isCancelled && $0.status(at: now) == .upcoming },
            { $0.status(at: now) == .ongoing },
            { $0.status(at: now) == .upcoming }
        ]
        for matches in preferences {
            if let index = lessons.firstIndex(where: matches) { return index }
        }
        return 0
    }
}

extension TimetableResponse {
    /// The lessons of a day in hour order. Each hour shows one atom that has a subject, change or theme,
    /// preferring one that isn't cancelled (split groups list several atoms per hour).
    func lessons(in day: Day) -> [Lesson] {
        guard let dayDate = BakiDate.parse(day.date) else { return [] }
        return Dictionary(grouping: day.atoms, by: \.hourId)
            .sorted { $0.key < $1.key }
            .compactMap { hourId, atoms in
                let candidates = atoms.filter { $0.subjectId != nil || $0.change != nil || $0.theme != nil }
                guard let atom = candidates.first(where: { !$0.isCancelled }) ?? candidates.first,
                      let hour = hour(id: hourId),
                      let dates = hour.dates(on: dayDate) else { return nil }
                return Lesson(
                    atom: atom,
                    day: day,
                    hour: hour,
                    subject: subject(id: atom.subjectId),
                    teacher: teacher(id: atom.teacherId),
                    room: room(id: atom.roomId),
                    start: dates.start,
                    end: dates.end
                )
            }
    }
}
