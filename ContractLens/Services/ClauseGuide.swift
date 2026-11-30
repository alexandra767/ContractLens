import Foundation

// Text the app shows next to a clause's own words. None of it claims anything about a particular
// contract that its words don't say: graded on an iPhone 11-30, about 1 in 3 sentences the
// on-device model wrote about a clause swapped who does what, turned "may" into "must", or got a
// number wrong. These notes are written once, per kind of clause, and only quote the contract's
// own words back ("It says “non-refundable”…").

enum ClauseGuide {

    /// What to look at in a clause of this kind (category = the AIClauseCategory / ClauseCategory case name).
    static func checkNote(category: String) -> String {
        switch category {
        case "autoRenewal":
            return "Check whether this renews by itself, how long each renewal lasts, and the deadline and way you must cancel. If it renews, set a reminder before that deadline."
        case "termination":
            return "Check how each side can end the contract, how much notice it takes, and what you would still owe or lose if it ends early."
        case "penalty":
            return "Check the exact amount of each fee or penalty, what triggers it, and whether there is a limit. Fees are often the easiest thing to ask about before signing."
        case "nonCompete":
            return "Check what work this blocks, for how long, and where. Broad or long limits can keep you from earning a living; ask whether they can be narrowed."
        case "liability":
            return "Check who pays if something goes wrong, and whether one side limits what it owes. Caps and “not liable” wording can leave the other side covering the loss."
        case "indemnification":
            return "Check whose losses and legal costs would have to be covered, and by whom. Ask to limit it to problems that side actually causes."
        case "confidentiality":
            return "Check what counts as confidential, how long the duty lasts, and what can still be shared, such as with a lawyer or when the law requires it."
        case "intellectualProperty":
            return "Check who owns the work, when ownership passes (for example, before or after payment), and whether it can still be shown or reused."
        case "disputeResolution":
            return "Check where and how disagreements get settled. Arbitration, jury waivers, and class-action waivers can limit your options if something goes wrong."
        case "payment":
            return "Check each amount, when it is due, and what happens if a payment is late or disputed."
        default:
            return "Read the highlighted words closely: amounts and time limits, and words like “must” and “may” that say who has to do what."
        }
    }

    /// Extra notes for words this clause actually contains.
    static func wordNotes(for text: String) -> [String] {
        let t = FactCheck.plain(text)
        var notes: [String] = []
        if text.contains("____") {
            notes.append("This has a blank to fill in. Check what is written there before you sign, and don't sign with it empty.")
        }
        if t.contains("waive") {
            notes.append("It says “waive”: someone gives up a right here. Check which side, and which right.")
        }
        if t.contains("non-refundable") || t.contains("nonrefundable") || t.contains("non refundable") {
            notes.append("It says “non-refundable”: check which payments could not be returned.")
        }
        if renewsAutomatically(t) {
            notes.append("It says it renews automatically: note the cancel deadline.")
        }
        if t.contains("sole discretion") || t.contains("sole and absolute discretion") {
            notes.append("It says “sole discretion”: one side decides this alone. Check which one.")
        }
        if t.contains("without notice") || t.contains("without prior notice") || t.contains("at any time") {
            notes.append("It says “\(t.contains("at any time") ? "at any time" : "without notice")”: check what can change or happen without warning.")
        }
        if t.contains("jury") {
            notes.append("It mentions a jury: check whether a jury trial is being given up.")
        }
        if t.contains("class action") || t.contains("class-action") {
            notes.append("It mentions class actions: check whether group lawsuits are being given up.")
        }
        if t.contains("attorney") || t.contains("collection cost") || t.contains("costs of collection") {
            notes.append("It mentions legal or collection costs: check who pays them.")
        }
        return notes
    }

    /// Note shown under a clause: the per-kind note plus notes for the words it contains.
    static func notes(category: String, text: String) -> [String] {
        [isSolicitOnly(category: category, text: text)
            ? "Check who you may not hire or approach, and for how long. Ask whether it covers people who contact you first."
            : checkNote(category: category)] + wordNotes(for: text)
    }

    /// A no-hire / non-solicit term filed with non-competes: it doesn't limit the reader's own work.
    static func isSolicitOnly(category: String, text: String) -> Bool {
        let lower = text.lowercased()
        return category == "nonCompete" && lower.contains("solicit") && !lower.contains("compet") && !lower.contains("work") && !lower.contains("services")
    }

    static func renewsAutomatically(_ plainText: String) -> Bool {
        let says = ["automatically renew", "auto-renew", "auto renew", "renew automatically", "automatically extend"].contains(where: plainText.contains)
        let denies = ["not automatically renew", "not renew automatically", "does not auto-renew", "will not renew", "does not renew", "no automatic renewal"].contains(where: plainText.contains)
        return says && !denies
    }

    // MARK: Questions to ask before signing

    static func question(category: String) -> String? {
        switch category {
        case "autoRenewal": return "Does this renew automatically, and how and by when would I cancel?"
        case "termination": return "If I need to end this early, how much notice do I give and what would I owe?"
        case "penalty": return "Which fees or penalties could apply to me, and can any be lowered or removed?"
        case "nonCompete": return "Can the limit on other work be shortened or narrowed?"
        case "liability": return "If something goes wrong, who pays, and is there a cap on what you would owe me?"
        case "indemnification": return "Can the indemnity be limited to problems each side actually causes?"
        case "confidentiality": return "What exactly is confidential, and for how long?"
        case "intellectualProperty": return "Who owns the work, and when does ownership pass?"
        case "disputeResolution": return "If we disagree, how is it settled, and could I still go to court?"
        case "payment": return "When exactly is each payment due, and what happens if one is late?"
        default: return nil
        }
    }

    static func wordQuestions(for text: String) -> [String] {
        let t = FactCheck.plain(text)
        var result: [String] = []
        if t.contains("non-refundable") || t.contains("nonrefundable") || t.contains("non refundable") {
            result.append("Which payments are non-refundable, and could any be refunded if I cancel?")
        }
        if t.contains("sole discretion") || t.contains("sole and absolute discretion") {
            result.append("Could decisions left to one side's “sole discretion” use a reasonable standard instead?")
        }
        if t.contains("waive") {
            result.append("Which rights does this contract waive, and for which side?")
        }
        return result
    }

    /// Up to `limit` questions from the high-risk clauses first, then the medium ones, in contract order.
    static func questions(for clauses: [(category: String, risk: AIRisk, text: String)], limit: Int = 5) -> [String] {
        var result: [String] = []
        for level in [AIRisk.high, .medium] {
            for clause in clauses where clause.risk == level {
                let own = isSolicitOnly(category: clause.category, text: clause.text)
                    ? "Can the no-hire or non-solicit period be shortened?"
                    : question(category: clause.category)
                let candidates = [own].compactMap { $0 } + wordQuestions(for: clause.text)
                for candidate in candidates where !result.contains(candidate) {
                    result.append(candidate)
                    if result.count == limit { return result }
                }
            }
        }
        return result
    }
}

// MARK: - Highlighting the contract's own words

enum ContractHighlighter {
    enum Kind: Equatable {
        /// Money and percentages.
        case amount
        /// Dates and time limits ("thirty (30) days", "March 1, 2027").
        case time
        /// Who must or may act ("shall", "must not", "may").
        case duty
        /// Words that often cost the reader ("waive", "non-refundable", "sole discretion").
        case watch
    }

    struct Span: Equatable {
        var range: Range<String.Index>
        var kind: Kind
    }

    private static let numberWord = "(?:one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|nineteen|twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety|hundred)(?:[- ](?:one|two|three|four|five|six|seven|eight|nine))?"
    private static let unit = "(?:business |calendar |consecutive )?(?:days?|weeks?|months?|years?|hours?)\\b"
    private static let monthNames = "(?:January|February|March|April|May|June|July|August|September|October|November|December)"

    // Checked in this order; a later pattern never overlaps an earlier match.
    private static let patterns: [(Kind, NSRegularExpression)] = {
        let raw: [(Kind, String)] = [
            (.watch, #"\b(?:waives?|waived|waiver|non-?refundable|automatically (?:renews?|extends?)|auto-?renew(?:s|al)?|sole (?:and absolute )?discretion|without (?:prior )?notice|at any time|indemnify|indemnification|hold harmless|forfeit(?:s|ed)?|not (?:be )?(?:liable|responsible)|no liability|penalt(?:y|ies)|late (?:fee|charge)s?|liquidated damages|arbitration|class action|jury|whether or not|regardless of)\b"#),
            (.amount, #"\$\s?\d[\d,]*(?:\.\d+)?|\b\d[\d,]*(?:\.\d+)?\s?(?:%|percent\b)|\b\d[\d,]*(?:\.\d+)?\s(?:dollars|USD)\b"#),
            (.time, "\\b\(monthNames)\\s+\\d{1,2}(?:st|nd|rd|th)?,?\\s+\\d{4}\\b|\\b\\d{1,2}/\\d{1,2}/\\d{2,4}\\b"),
            (.time, "\\b(?:\(numberWord)\\s+)?\\(\\d+\\)\\s+\(unit)|\\b\\d+\\s+\(unit)|\\b\(numberWord)\\s+\(unit)"),
            (.duty, #"\b(?:shall not|shall|must not|must|will not|may not|may|is required to|are required to|agrees? to|is responsible for|are responsible for)\b"#)
        ]
        return raw.compactMap { kind, pattern in
            (try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])).map { (kind, $0) }
        }
    }()

    static func spans(in text: String) -> [Span] {
        let whole = NSRange(text.startIndex..., in: text)
        var taken: [Span] = []
        for (kind, regex) in patterns {
            for match in regex.matches(in: text, range: whole) {
                guard let range = Range(match.range, in: text), !range.isEmpty else { continue }
                if taken.contains(where: { $0.range.overlaps(range) }) { continue }
                taken.append(Span(range: range, kind: kind))
            }
        }
        return taken.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }
}
