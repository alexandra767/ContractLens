import Foundation

// Checks the model's answers against the contract before anyone sees them.
// Graded on an iPhone 11-29 (9 test contracts, answer keys): about 40 statements were wrong,
// mostly who-does-what swapped, invented automatic renewals, and wrong numbers. Wrong is
// worse than missing in a contract app, so anything the contract text can't back up is removed,
// and since 11-30 every clause is shown with its own words from the contract instead of the
// model's explanation.

// MARK: - Whose side

/// The side the analysis is written for, in the contract's own words ("Tenant", "Designer").
struct SignerPerspective: Equatable, Sendable {
    /// Defined term for the reader, "you" when the contract talks to the reader, "" when unknown.
    var signer: String
    var otherSide: String?
    /// Roles found in the contract, most used first, for the "Reviewed for" switcher.
    var candidates: [String]
    /// Duties mostly bind both sides ("each party", "mutual"), as in a mutual NDA.
    var isMutual = false

    static let unknown = SignerPerspective(signer: "", otherSide: nil, candidates: [])

    /// "the Tenant", "you", or "the person signing".
    var readerName: String {
        switch signer {
        case "": return "the person signing"
        case "you": return "you"
        default: return "the \(signer)"
        }
    }

    /// Added to every request so risk is judged for the right side. Kept short: the longer
    /// version ("Rate every risk for the Tenant…") came back as an invented duty, "you must rate every risk".
    var promptLine: String {
        let mutual = isMutual ? " This contract is mutual: a duty that binds both sides the same way is low risk unless it is unusual." : ""
        switch signer {
        case "":
            return "The reader signs this contract.\(mutual)"
        case "you":
            return "The reader is the person this contract calls \"you\". Risk means risk to them.\(mutual)"
        default:
            let other = otherSide.map { ", not the \($0)" } ?? ""
            return "The reader is the \(signer)\(other). Risk means risk to the \(signer).\(mutual)"
        }
    }
}

enum SignerRoleDetector {
    /// The side that usually receives the contract to sign comes first.
    static let readerRoles = [
        "Subtenant", "Sublessee", "Tenant", "Renter", "Resident", "Lessee", "Employee", "Member",
        "Customer", "Subscriber", "Buyer", "Purchaser", "Borrower", "Homeowner", "Owner", "Patient",
        "Student", "Designer", "Consultant", "Freelancer", "Contractor", "Licensee", "Client"
    ]
    static let otherRoles = [
        "Landlord", "Sublandlord", "Subletter", "Sublessor", "Lessor", "Employer", "Company", "Club",
        "Provider", "Vendor", "Seller", "Lender", "Licensor", "Agency", "Dealer", "Studio"
    ]

    static func detect(in text: String) -> SignerPerspective {
        var counts: [String: Int] = [:]
        for role in readerRoles + otherRoles where counts[role] == nil {
            let found = occurrences(of: "\\b\(role)\\b", in: text)
            if found >= 3 { counts[role] = found }
        }
        let byUse = counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map(\.key)
        let youCount = occurrences(of: "\\b[Yy]ou(r)?\\b", in: text)
        let mutualCount = occurrences(of: "(?i)\\b(each|either|both) part(y|ies)\\b|\\bmutual(ly)?\\b", in: text)
        let isMutual = mutualCount >= 4

        if let signer = readerRoles.first(where: { counts[$0] != nil }) {
            let other = byUse.first { $0 != signer }
            return SignerPerspective(signer: signer, otherSide: other, candidates: Array(byUse.prefix(4)), isMutual: isMutual && mutualCount >= 8)
        }
        if youCount >= 10 {
            return SignerPerspective(signer: "you", otherSide: byUse.first, candidates: Array(byUse.prefix(4)))
        }
        return SignerPerspective(signer: "", otherSide: nil, candidates: Array(byUse.prefix(4)), isMutual: isMutual)
    }

    /// The reader picked a side on the results screen.
    static func perspective(choosing role: String, in text: String) -> SignerPerspective {
        let detected = detect(in: text)
        guard !role.isEmpty, role != detected.signer else { return detected }
        let other = detected.candidates.first { $0 != role } ?? (detected.signer == "you" ? nil : detected.signer)
        return SignerPerspective(signer: role, otherSide: other, candidates: detected.candidates, isMutual: detected.isMutual)
    }

    private static func occurrences(of pattern: String, in text: String) -> Int {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return 0 }
        return regex.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
    }
}

// MARK: - Fact check

enum FactCheck {

    /// Lowercased with typographic quotes and dashes made plain and whitespace collapsed.
    static func plain(_ text: String) -> String {
        var s = text.lowercased()
        for (from, to) in [("\u{2019}", "'"), ("\u{2018}", "'"), ("\u{201C}", "\""), ("\u{201D}", "\""),
                           ("\u{2013}", "-"), ("\u{2014}", "-"), ("\u{00A0}", " ")] {
            s = s.replacingOccurrences(of: from, with: to)
        }
        return s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    // MARK: Topics the model invents

    /// If an answer talks about the claim, the contract text must contain the evidence.
    static let topics: [(claim: [String], evidence: [String])] = [
        (["renew"], ["renew"]),
        (["arbitrat"], ["arbitrat"]),
        ([" jury"], [" jury"]),   // with the space: "injury" is not a jury
        (["class action", "class-action"], ["class"]),
        (["non-compete", "noncompete", "compete with", "competing business"], ["compet"]),
        (["solicit"], ["solicit"]),
        (["indemnif", "indemnity"], ["indemn", "hold harmless", "defend"]),
        (["late fee", "late charge", "late payment fee"], ["late"]),
        (["security deposit"], ["deposit"]),
        (["interest"], ["interest"]),
        (["insurance"], ["insur"]),
        (["background check"], ["background"]),
        (["attorney"], ["attorney", "legal fee", "lawyer"])
    ]

    /// The first topic a piece of text claims that the evidence text doesn't support, if any.
    static func unsupportedTopic(in claimText: String, evidence: String) -> String? {
        let claim = " " + plain(claimText)
        let source = " " + plain(evidence)
        for topic in topics {
            guard let word = topic.claim.first(where: { claim.contains($0) }) else { continue }
            if topic.evidence.contains(where: source.contains) { continue }
            if isNegated(word, in: claim) { continue }
            return word
        }
        return nil
    }

    /// "no automatic renewal", "does not include a non-compete" are true statements about absence.
    static func isNegated(_ word: String, in text: String) -> Bool {
        guard let range = text.range(of: word) else { return false }
        let before = text[..<range.lowerBound].suffix(40)
        let window = " " + before.split(separator: " ").suffix(5).joined(separator: " ") + " "
        return [" no ", " not ", "n't ", " without ", " never ", " nor ", " none "].contains(where: window.contains)
    }

    // MARK: Numbers

    /// Amounts in an answer ("$450", "18%", "60 days"), normalized to bare digits.
    static func numbers(in text: String) -> [String] {
        let pattern = #"\$\s?\d[\d,]*(?:\.\d+)?|\d[\d,]*(?:\.\d+)?\s?%|\b\d[\d,]*(?:\.\d+)?\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            guard let r = Range(match.range, in: text) else { return nil }
            let raw = String(text[r])
            let isMoneyOrPercent = raw.contains("$") || raw.contains("%")
            let digits = normalizeNumber(raw)
            guard !digits.isEmpty else { return nil }
            // Small counts ("two months", "1 year") are often restated or derived; check
            // money, percentages, and numbers of 13 or more, where invented values show up.
            if !isMoneyOrPercent, let value = Double(digits), value < 13 { return nil }
            return digits
        }
    }

    static func normalizeNumber(_ raw: String) -> String {
        var s = raw.filter { $0.isNumber || $0 == "." }
        if s.hasSuffix(".00") { s.removeLast(3) }
        if s.hasSuffix(".0") { s.removeLast(2) }
        if s.hasSuffix(".") { s.removeLast() }
        return s
    }

    private static let unitWords: [String: Int] = [
        "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9,
        "ten": 10, "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16,
        "seventeen": 17, "eighteen": 18, "nineteen": 19
    ]
    private static let tensWords: [String: Int] = [
        "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90
    ]

    /// Every number the contract states, in digits or in words ("forty-five").
    static func statedNumbers(in text: String) -> Set<String> {
        var result = Set(numbers(in: text))
        // Include small ones too, so restated counts never count against an answer.
        if let regex = try? NSRegularExpression(pattern: #"\d[\d,]*(?:\.\d+)?"#) {
            for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                if let r = Range(match.range, in: text) { result.insert(normalizeNumber(String(text[r]))) }
            }
        }
        let words = plain(text).split(whereSeparator: { !$0.isLetter }).map(String.init)
        for (index, word) in words.enumerated() {
            if let tens = tensWords[word] {
                if index + 1 < words.count, let unit = unitWords[words[index + 1]], unit < 10 {
                    result.insert(String(tens + unit))
                } else {
                    result.insert(String(tens))
                }
            } else if let unit = unitWords[word] {
                result.insert(String(unit))
            }
        }
        return result
    }

    // MARK: Sentences

    /// Lines joined back into running text. PDFs and scans break lines mid-sentence
    /// ("between Ophelia⏎Brandvold", "Mas-⏎ter Lease"), which cut contract sentences in half.
    /// Blank lines and lines that start a numbered term stay breaks; page footers and repeated
    /// running headers are dropped.
    static func unwrapped(_ text: String) -> String {
        var out = ""
        var seen = Set<String>()
        var afterHeading = false
        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmed
            defer { afterHeading = isHeadingLine(line) }
            if line.isEmpty {
                if !out.isEmpty, !out.hasSuffix("\n") { out += "\n" }
                continue
            }
            let lower = line.lowercased()
            if lower.range(of: #"^page \d+( of \d+)?$"#, options: .regularExpression) != nil { continue }
            // Repeated page headers and footers go; a one- or two-word line stays, because it is
            // usually the end of a sentence ("…of this⏎Agreement." was deleted from the HUD lease).
            let wordCount = line.split(separator: " ").count
            if (3...10).contains(wordCount), !seen.insert(lower).inserted { continue }
            // "3. RENT", "(b) …", "4.2 …"; not "No. 7" or "Mr. Ruiz".
            let startsTerm = line.range(of: #"^(\(?(\d{1,3}|[a-z]|[ivx]{1,4})[.)]|\d+\.\d+|section \d+|article [ivx\d]+)\s"#,
                                        options: [.regularExpression, .caseInsensitive]) != nil
            let startsSentence = line.first?.isUppercase == true && line.dropFirst().first?.isLowercase == true
            if out.isEmpty || out.hasSuffix("\n") {
                out += line
            } else if startsTerm || (afterHeading && startsSentence) {
                // "PAYMENT AUTHORIZATION⏎Member authorizes…": the heading stays its own line.
                out += "\n" + line
            } else if out.hasSuffix("-"), let first = line.first, first.isLowercase {
                out.removeLast()
                out += line
            } else if out.hasSuffix("-"), out.dropLast().last?.isLetter == true, line.first?.isUppercase == true {
                out += line   // "T-⏎Mobile"
            } else {
                out += " " + line
            }
        }
        return out
    }

    /// "3. PAYMENT AUTHORIZATION": short, all capitals, no sentence punctuation at the end.
    static func isHeadingLine(_ line: String) -> Bool {
        let letters = line.filter(\.isLetter)
        guard letters.count >= 3, letters == letters.uppercased(), line.split(separator: " ").count <= 8 else { return false }
        return !(line.hasSuffix(",") || line.hasSuffix(";") || line.hasSuffix("-"))
    }

    /// For matching only, on both sides alike: lowercase letters and digits, with common scan
    /// mix-ups folded together ("rnonth" and "month", "DEP0SIT" and "deposit").
    static func loose(_ text: String) -> String {
        var s = plain(text)
        for (from, to) in [("rn", "m"), ("0", "o"), ("1", "l"), ("|", " ")] {
            s = s.replacingOccurrences(of: from, with: to)
        }
        return s.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
    }

    static func sentences(_ rawText: String) -> [String] {
        sentencesWithParagraphs(rawText).sentences
    }

    /// Sentences of the unwrapped text, with the paragraph (usually one numbered term) each is in.
    /// "P.O. Box" and "U.S. law" don't end a sentence.
    static func sentencesWithParagraphs(_ rawText: String) -> (sentences: [String], paragraphs: [Int]) {
        var result: [String] = []
        var paragraphs: [Int] = []
        let abbreviation = #"\b(p\.o|u\.s|no|nos|inc|co|corp|ltd|llc|st|ave|mr|mrs|ms|dr|sec|e\.g|i\.e|etc|approx|a\.m|p\.m|c\.f\.r|part|pt)\.$"#
        for (index, paragraph) in unwrapped(rawText).components(separatedBy: "\n").enumerated() where !paragraph.trimmed.isEmpty {
            var joinNext = false
            paragraph.enumerateSubstrings(in: paragraph.startIndex..., options: .bySentences) { sub, _, _, _ in
                guard let sentence = sub?.trimmed, !sentence.isEmpty else { return }
                if joinNext, let last = result.last {
                    result[result.count - 1] = last + " " + sentence
                } else {
                    result.append(sentence)
                    paragraphs.append(index)
                }
                joinNext = sentence.range(of: abbreviation, options: [.regularExpression, .caseInsensitive]) != nil
                    || sentence.range(of: #"^\(?([a-z]|\d{1,2}|[ivx]{1,4})[.)]$"#, options: [.regularExpression, .caseInsensitive]) != nil
            }
        }
        if result.isEmpty, !rawText.trimmed.isEmpty { return ([rawText.trimmed], [0]) }
        return (result, paragraphs)
    }

    // MARK: Quotes

    private static let stopWords: Set<String> = [
        "the", "and", "for", "that", "this", "with", "from", "any", "all", "are", "was", "will", "shall",
        "may", "must", "not", "its", "their", "such", "each", "other", "have", "has", "been", "you", "your",
        "which", "into", "than", "then", "upon", "under", "agreement", "contract"
    ]

    static func stems(_ text: String) -> Set<String> {
        Set(loose(text).split(separator: " ")
            .map(String.init)
            .filter { $0.count > 2 && !stopWords.contains($0) }
            .map { String($0.prefix(6)) })
    }

    /// The model's quote if the contract really says it; otherwise the contract sentence that
    /// best matches the clause; "" if nothing matches well.
    static func groundedQuote(_ quote: String, explanation: String, in section: String) -> String {
        let cleanedQuote = quote.trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”'‘’…. "))
        let looseQuote = loose(cleanedQuote)
        if looseQuote.count >= 15, loose(unwrapped(section)).contains(looseQuote) { return cleanedQuote }

        let target = stems(cleanedQuote).count >= 4 ? stems(cleanedQuote) : stems(cleanedQuote + " " + explanation)
        guard target.count >= 3 else { return "" }
        var best: (score: Double, sentence: String) = (0, "")
        for sentence in sentences(section) where sentence.count >= 20 {
            let overlap = Double(stems(sentence).intersection(target).count) / Double(target.count)
            if overlap > best.score { best = (overlap, sentence) }
        }
        guard best.score >= 0.5 else { return "" }
        let words = best.sentence.split(separator: " ")
        return words.count > 45 ? words.prefix(45).joined(separator: " ") + "…" : best.sentence
    }

    /// The contract sentence that best matches a clause's title and explanation, if one clearly does.
    static func bestSentence(matching text: String, in sentences: [String], threshold: Double = 0.4) -> String? {
        let target = stems(text)
        guard target.count >= 3 else { return nil }
        var best: (score: Double, sentence: String) = (0, "")
        for sentence in sentences where sentence.count >= 20 {
            let overlap = Double(stems(sentence).intersection(target).count) / Double(target.count)
            if overlap > best.score { best = (overlap, sentence) }
        }
        return best.score >= threshold ? best.sentence : nil
    }

    /// The contract sentence a clause's quote comes from, plus the next sentence when it is
    /// short ("Late Charges." on its own says nothing), so the double-check reads the full term.
    static func sourcePassage(for quote: String, in sentences: [String], maxWords: Int = 110) -> String? {
        locatedPassage(for: quote, in: sentences, maxWords: maxWords)?.passage
    }

    /// The passage, with the first and last sentence it is made of. (Looking the passage up again
    /// by its opening words matched "2." for "2.1 Owner will pay…" and pulled in the heading.)
    static func locatedPassage(for quote: String, in sentences: [String], maxWords: Int = 110) -> (passage: String, start: Int, end: Int)? {
        let q = loose(quote)
        guard q.count >= 12 else { return nil }
        let plainSentences = sentences.map(loose)
        let probes = [String(q.prefix(60)), String(q.prefix(30))]
        // Two sentences can open alike ("The Receiving Party may disclose Confidential Information
        // to its employees…" / "…to the extent required by law"): take the one that matches furthest.
        func matchLength(_ sentence: String, _ probe: String) -> Int {
            guard let range = sentence.range(of: probe) else { return 0 }
            return zip(sentence[range.lowerBound...], q).prefix(while: { $0 == $1 }).count
        }
        guard let index = probes.lazy.compactMap({ probe -> Int? in
            let hits = plainSentences.indices.filter { plainSentences[$0].contains(probe) }
            return hits.max { matchLength(plainSentences[$0], probe) < matchLength(plainSentences[$1], probe) }
                .flatMap { best in hits.first { matchLength(plainSentences[$0], probe) == matchLength(plainSentences[best], probe) } }
        }).first ?? {
            // "…the Tenant agrees to pay: a. The cost of all repairs…" crosses a sentence break,
            // so no single sentence holds its opening: look for the part before the colon, then after.
            guard quote.contains(":") else { return nil }
            for part in quote.split(separator: ":").map({ loose(String($0)) }) where part.count >= 20 {
                let probe = String(part.suffix(40))
                if let hit = plainSentences.firstIndex(where: { $0.contains(probe) }) { return hit }
                if let hit = plainSentences.firstIndex(where: { $0.contains(String(part.prefix(40))) }) { return hit }
            }
            return nil
        }() else { return nil }
        var passage = sentences[index]
        // Only a heading-like fragment ("Late Charges.") borrows the next sentence; a full sentence
        // stands alone, and a numbered next sentence ("3.1 …", "(a) …") is another term.
        // "…as follows:" takes the list after it.
        var next = index + 1
        while next < sentences.count {
            let words = passage.split(separator: " ").count
            let introducesList = passage.hasSuffix(":") && words < 70
            guard words < 8 || introducesList else { break }
            let following = sentences[next]
            let numbered = following.range(of: #"^(\(?[a-z0-9]{1,3}[.)]|\d+\.\d+)\s"#, options: [.regularExpression, .caseInsensitive]) != nil
            if numbered, words >= 3, !introducesList { break }
            passage += " " + following
            next += 1
            if introducesList, !following.hasSuffix(";"), !following.hasSuffix(":"), numbered == false { break }
        }
        let words = passage.split(separator: " ")
        return (words.count > maxWords ? words.prefix(maxWords).joined(separator: " ") + "…" : passage, index, next - 1)
    }

    // MARK: Boilerplate

    /// Titles of standard boilerplate that pad the list (severability, counterparts…).
    static let boilerplateTitles: Set<String> = [
        "notices", "notice", "noticemethods", "waiver", "nowaiver",
        "survival", "headings", "counterparts", "severability",
        "entireagreement", "integration", "acknowledgment", "acknowledgement", "signatures",
        "electronicsignatures", "definitions", "interpretation", "entireagreementandamendments"
    ]
    static let boilerplateStems = ["severab", "counterpart", "entireagreement", "acknowledg", "signature", "heading", "noticemethod", "signingmethod"]

    static func isBoilerplate(_ title: String) -> Bool {
        let key = ContractResultMerger.normalizedKey(title)
        return boilerplateTitles.contains(key) || boilerplateStems.contains(where: key.contains)
    }

    // MARK: Sections

    /// Checks one section's answer against that section's text.
    static func verify(_ output: SectionAnalysisOutput, against section: String) -> (output: SectionAnalysisOutput, removed: [String]) {
        var removed: [String] = []
        var checked = output

        checked.clauses = output.clauses.compactMap { original in
            var clause = original
            if isBoilerplate(clause.title) {
                removed.append("boilerplate: \(clause.title)")
                return nil
            }
            // Wrong drawer, real clause ("no portfolio use" filed as a non-compete): re-file it.
            // An invented one is still caught below by its title or explanation.
            if let missing = categoryEvidenceMissing(clause.category, section: section) {
                removed.append("re-filed \(missing) clause as other: \(clause.title)")
                clause.category = .other
            }
            if let topic = unsupportedTopic(in: clause.title, evidence: section) {
                // Real quoted words under a wrong label (the model filed warranty exclusions as
                // "Indemnity") stay, under a title taken from the words; an invented clause goes.
                let quoted = groundedQuote(clause.quote, explanation: "", in: section)
                guard clause.quote.split(separator: " ").count >= 6, !quoted.isEmpty else {
                    removed.append("\(topic) in title: \(clause.title)")
                    return nil
                }
                removed.append("retitled, \(topic) not in the words: \(clause.title)")
                clause.title = neutralTitle(for: quoted, category: .other)
                if [.indemnification, .autoRenewal, .nonCompete, .disputeResolution].contains(clause.category) { clause.category = .other }
            }
            clause.quote = groundedQuote(clause.quote, explanation: clause.title, in: section)
            guard !clause.quote.isEmpty else {
                removed.append("no matching contract words: \(clause.title)")
                return nil
            }
            // A duty on both sides alike isn't one-sided (the fair NDA's standard terms came back "high").
            if clause.risk == .high, isMutualDuty(clause.quote) {
                clause.risk = .medium
            }
            return clause
        }
        return (checked, removed)
    }

    static func isMutualDuty(_ text: String) -> Bool {
        let t = plain(text)
        let mutual = ["each party", "both parties", "either party", "both sides", "each side", "mutual"].contains(where: t.contains)
        let stillSerious = ["waive", "arbitrat", "jury", "class action", "penalt", "liquidated"].contains(where: t.contains)
        return mutual && !stillSerious
    }

    /// A clause filed as auto-renewal, non-compete, or indemnification needs those words in the text.
    /// Words a clause of each kind contains, in the order used to pick a better kind.
    static let categoryWords: [(AIClauseCategory, [String])] = [
        (.autoRenewal, ["renew", "automatically extend"]),
        (.nonCompete, [" compete ", " compete,", " compete.", " competes", " competing", " competit", "non-compet", "noncompet", "solicit"]),
        (.indemnification, ["indemn", "hold harmless", " defend"]),
        (.confidentiality, ["confidential", "disclos", "secret", "proprietary"]),
        (.intellectualProperty, ["intellectual property", "copyright", "patent", "trademark", "ownership", "license", "work product",
                                 "invention", "portfolio", "moral rights", "deliverable", "rights in", "title to", " assign"]),
        (.liability, ["liab", "responsible for", "damages", "loss", "injur", "release", "negligen", "assume", "warrant"]),
        (.disputeResolution, ["arbitrat", "dispute", " jury", "class action", "court", " mediat", "venue", "governing law", "lawsuit", "legal action"]),
        (.termination, ["terminat", "cancel", "expire", "expiration", "end this", " ends ", "vacate", "move out"]),
        (.penalty, ["penalt", "forfeit", "liquidated", " late", "interest", "returned payment", "cancellation fee", "termination fee"]),
        (.payment, ["$", "pay", "fee", "dues", " rent", "price", "invoice", "deposit", "refund", "charge", "cost"])
    ]

    static func fits(_ category: AIClauseCategory, words passage: String) -> Bool {
        guard let words = categoryWords.first(where: { $0.0 == category })?.1 else { return true }
        // Leading space = start of a word (" jury" is not in "injury").
        let text = " " + plain(passage) + " "
        return words.contains(where: text.contains)
    }

    /// Where a clause goes when its own kind doesn't fit its words. Only kinds whose words are
    /// unmistakable; anything else gets the general note ("Revisions" with the word "Deliverables"
    /// went to intellectual property and showed the ownership note).
    static func bestCategory(for passage: String) -> AIClauseCategory {
        let safe: [AIClauseCategory] = [.autoRenewal, .nonCompete, .indemnification, .liability, .disputeResolution, .termination, .payment]
        return categoryWords.first(where: { safe.contains($0.0) && fits($0.0, words: passage) })?.0 ?? .other
    }

    /// A title that can't be wrong: the kind of clause, or the clause's first words.
    static func neutralTitle(for passage: String, category: AIClauseCategory) -> String {
        // The clause's own opening words: a kind name ("Payment") sat over unrelated words.
        _ = category
        // Without the list marker, stars or dot leaders ("4. …", "a. …", "*HOW…", "........").
        let cleaned = passage
            .replacingOccurrences(of: #"^[\s*•\-]*(\(?([a-z]|\d{1,3}(\.\d{1,3})*|[ivx]{1,4})[.)])?\s*"#, with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"\.{3,}"#, with: " ", options: .regularExpression)
        let words = cleaned.split(separator: " ")
        return words.prefix(6).joined(separator: " ") + (words.count > 6 ? "…" : "")
    }

    static func categoryEvidenceMissing(_ category: AIClauseCategory, section: String) -> String? {
        let text = plain(section)
        switch category {
        case .autoRenewal where !(text.contains("renew") || text.contains("automatically extend")):
            return "renewal"
        case .nonCompete where !(text.contains("compet") || text.contains("solicit")):
            return "non-compete"
        case .indemnification where !(text.contains("indemn") || text.contains("hold harmless") || text.contains("defend")):
            return "indemnification"
        default:
            return nil
        }
    }

    // MARK: Whole contract

    /// Every clause is shown with its own words from the contract: the sentence its quote comes
    /// from (or, with no quote, the sentence that best matches its title). A clause with no words
    /// in the contract is dropped, and two clauses on the same words are one clause.
    static func attachPassages(_ clauses: [AnalyzedClause], contract: String, perspective: SignerPerspective = .unknown) -> (clauses: [AnalyzedClause], removed: [String]) {
        let parsed = sentencesWithParagraphs(contract)
        let all = parsed.sentences
        var kept: [AnalyzedClause] = []
        var cores: [(start: Int, end: Int, words: String)] = []
        var removed: [String] = []
        var weakClauses: [Bool] = []

        // 1. The sentence each clause's quote comes from (its "core").
        for var clause in clauses {
            // The model sometimes returns the prompt's own words as the quote or the title.
            let quoteEcho = isPromptEcho(clause.quote), titleEcho = isPromptEcho(clause.title)
            if quoteEcho { clause.quote = "" }
            if titleEcho, clause.quote.isEmpty {
                removed.append("prompt echo, no contract words: \(clause.title)")
                continue
            }
            // Found by its title alone: shown, but a guess at the sentence can't carry a high rating.
            var weak = clause.quote.isEmpty
            let anchor = clause.quote.isEmpty
                ? bestSentence(matching: clause.title + " " + clause.explanation, in: all) ?? ""
                : clause.quote
            guard var located = locatedPassage(for: anchor, in: all) else {
                removed.append("no contract words found: \(clause.title)")
                continue
            }
            // A lettered item returned on its own ("d. Determination made by the Landlord that…")
            // goes back to the sentence that introduces the list; its siblings then merge into it.
            if isLetteredItem(located.passage) {
                var intro = located.start - 1
                while intro >= 0, intro >= located.start - 15, isLetteredItem(all[intro]) { intro -= 1 }
                if intro >= 0, intro >= located.start - 15, all[intro].hasSuffix(":") {
                    located = (all[intro], intro, intro)
                } else {
                    weak = true   // an orphan fragment
                }
            }
            if titleEcho { clause.title = neutralTitle(for: located.passage, category: clause.category) }
            // The quote pointed at the sentence next to the term its title names ("Late fee" →
            // "If the fifth day falls on a weekend…"): use the neighbor that says it.
            if unsupportedTopic(in: clause.title, evidence: located.passage) != nil {
                for offset in [1, -1, 2, -2] where all.indices.contains(located.start + offset) {
                    let at = located.start + offset
                    let neighbor = all[at]
                    // A bare heading ("25. DISPUTE RESOLUTION; CLASS ACTION WAIVER") names it but says nothing.
                    guard neighbor.split(separator: " ").count >= 6, !isHeadingLine(neighbor) else { continue }
                    if unsupportedTopic(in: clause.title, evidence: neighbor) == nil {
                        located = (neighbor, at, at)
                        removed.append("moved \(clause.title) to the sentence that names it")
                        break
                    }
                }
            }
            let passage = located.passage
            if isBoilerplatePassage(passage) {
                removed.append("boilerplate words: \(clause.title)")
                continue
            }
            // Same words, or one clause's words inside the other's ("Late Charges. Tenant shall pay
            // $75…" and "Tenant shall pay $75…"): one clause, at the higher of the two ratings.
            let words = plain(passage)
            if let index = cores.firstIndex(where: { $0.words.contains(words) || words.contains($0.words) }) {
                removed.append("same words as \(kept[index].title): \(clause.title)")
                if ContractResultMerger.rank(clause.risk) > ContractResultMerger.rank(kept[index].risk) { kept[index].risk = clause.risk }
                continue
            }
            clause.quote = passage
            kept.append(clause)
            weakClauses.append(weak)
            cores.append((located.start, located.end, words))
        }

        // 2. The rest of the same term, up to the next clause's own sentence: the risky part is
        // often the sentence after the quote ("…due on the 1st." / "Any payment received after the
        // 3rd shall incur a late charge of $50.00…").
        let starts = Set(cores.map(\.start))
        // List items that were returned as clauses of their own ("d. Determination made by the
        // Landlord that…") go back under the sentence that introduces the list.
        var absorbedBy: [Int: Int] = [:]
        for index in kept.indices {
            var clause = kept[index]
            var passage = clause.quote
            var next = cores[index].end + 1
            // "…may impose the following penalties:" takes its lettered items with it, even though
            // each item is its own paragraph (the HUD lease showed "penalties: a." and stopped).
            var inList = passage.hasSuffix(":") || passage.range(of: #":\s*\(?[a-z0-9]{1,2}[.)](\s|$)"#, options: [.regularExpression, .caseInsensitive]) != nil
            while !passage.hasSuffix("…"), next < all.count {
                let following = all[next]
                // "a.", "(b)", "(2)", "iv." are items; "22. Hazards" is the next section.
                let item = isLetteredItem(following) || following.range(of: #"^\(\d{1,2}\)\s"#, options: .regularExpression) != nil
                if starts.contains(next), !(inList && item) { break }
                if following.range(of: #"^\d{1,3}\.\s+[A-Z]"#, options: .regularExpression) != nil { break }
                let numbered = following.range(of: #"^(\(?[a-z0-9]{1,3}[.)]|\d+\.\d+)\s"#, options: [.regularExpression, .caseInsensitive]) != nil
                let sameParagraph = parsed.paragraphs[next] == parsed.paragraphs[next - 1]
                if inList {
                    guard item || sameParagraph else { break }
                } else {
                    guard parsed.paragraphs[next] == parsed.paragraphs[cores[index].start], !numbered else { break }
                    if following.hasSuffix(":") { inList = true }
                }
                // Severability and counterparts trailed an Assignment clause.
                if isBoilerplatePassage(following) { break }
                if (passage + " " + following).split(separator: " ").count > (inList ? 170 : 130) { break }
                passage += " " + following
                if starts.contains(next) { absorbedBy[next] = index }
                next += 1
            }
            clause.quote = passage
            if clause.risk == .high, isMutualDuty(passage) { clause.risk = .medium }
            if clause.risk == .medium, !isMutualDuty(passage), ContractResultMerger.hasOneSidedWords(passage) {
                clause.risk = .high
                removed.append("raised \(clause.title) to high: one-sided wording")
            }
            // A duty the other side takes on, with nothing asked of the reader, is not the reader's
            // top risk (HUD lease: the landlord's notice duties were rated high and led the summary).
            if clause.risk == .high, protectsSigner(passage, perspective: perspective) {
                clause.risk = .medium
                removed.append("lowered \(clause.title) to medium: binds the other side")
            }
            // A fragment, or a sentence found only by guessing from the title, is never the headline.
            let isFragment = passage.split(separator: " ").count < 8
                && !ContractResultMerger.hasOneSidedWords(passage) && !ContractResultMerger.hasCostlyWords(passage)
            if clause.risk == .high, weakClauses[index] || isFragment {
                clause.risk = .medium
                removed.append("lowered \(clause.title) to medium: too little to go on")
            }
            // "All dues and fees are non-refundable" came back "low".
            if clause.risk == .low, ContractResultMerger.hasCostlyWords(passage) {
                clause.risk = .medium
                removed.append("raised \(clause.title) to medium: its words include a costly term")
            }
            // Its kind and title must fit its own words, or it gets the wrong "What to Check" note
            // ("all dues are non-refundable" came back as auto-renewal, a liability release as a
            // dispute clause, a collection-costs clause titled "Indemnity").
            if !fits(clause.category, words: passage) {
                let better = bestCategory(for: passage)
                removed.append("re-filed \(clause.title) from \(clause.category) to \(better)")
                clause.category = better
            }
            if let topic = unsupportedTopic(in: clause.title, evidence: passage) {
                let title = neutralTitle(for: passage, category: clause.category)
                removed.append("retitled \(clause.title) (its words don't mention \(topic)) as \(title)")
                clause.title = title
            }
            // The title is the model's own wording, so it must be about these words: "Late Payment
            // Requirement" sat on a lien-waiver sentence, "Insurance failure" on the GAP waiver.
            let support = titleSupport(clause.title, in: passage)
            // Only when most of the title is missing from the words: a looser rule also replaced
            // good titles that used a synonym ("Return of Deposit" on "will refund the deposit").
            if support.total >= 2, support.matched * 2 < support.total {
                let heading = headingTitle(before: cores[index].start, in: all)
                let taken = heading.map { h in kept.contains { $0.title.caseInsensitiveCompare(h) == .orderedSame } } ?? true
                if let heading, !taken {
                    removed.append("retitled \(clause.title) from the contract's heading: \(heading)")
                    clause.title = heading
                } else {
                    let title = neutralTitle(for: passage, category: clause.category)
                    removed.append("retitled \(clause.title) (not in its words) as \(title)")
                    clause.title = title
                }
            }
            kept[index] = clause
        }
        for (index, core) in cores.enumerated() {
            guard let owner = absorbedBy[core.start], owner != index else { continue }
            if ContractResultMerger.rank(kept[index].risk) > ContractResultMerger.rank(kept[owner].risk) { kept[owner].risk = kept[index].risk }
            removed.append("list item shown under \(kept[owner].title): \(kept[index].title)")
        }
        kept = kept.enumerated().filter { index, _ in
            guard let owner = absorbedBy[cores[index].start] else { return true }
            return owner == index
        }.map(\.element)
        return (kept, removed)
    }

    /// How many of the title's own words (their first five letters) appear in the passage.
    static func titleSupport(_ title: String, in passage: String) -> (matched: Int, total: Int) {
        let skip: Set<String> = ["with", "from", "that", "this", "your", "their", "clause", "provision", "provisions", "terms",
                                 "term", "section", "requirement", "requirements", "rights", "right", "conditions", "other"]
        let words = title.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init).filter { $0.count >= 4 && !skip.contains($0) }
        let text = loose(passage)
        return (words.filter { text.contains(loose(String($0.prefix(5)))) }.count, words.count)
    }

    /// The contract's own heading above a sentence: "8.\nGAP WAIVER" or "3. RENT." → "Gap Waiver", "Rent".
    static func headingTitle(before index: Int, in sentences: [String]) -> String? {
        var i = index - 1
        while i >= 0, i >= index - 6 {
            let line = sentences[i].replacingOccurrences(of: #"^\(?\d{1,3}(\.\d{1,3})*[.)]?\s*"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet(charactersIn: " .:"))
            let letters = line.filter(\.isLetter)
            if letters.count >= 3, letters == letters.uppercased(), line.split(separator: " ").count <= 7,
               line.first?.isLetter == true, line.split(separator: " ").contains(where: { $0.filter(\.isLetter).count >= 3 }), !line.contains("C.F.R") {
                return PlainTextFormat.titleCased(line)
            }
            i -= 1
        }
        return nil
    }

    /// True when every duty in the words falls on the other side and none on the reader:
    /// "The Landlord agrees to give the Tenant written notice…". Conservative: any costly or
    /// one-sided wording, or any duty or loss for the reader, keeps the model's rating.
    static func protectsSigner(_ passage: String, perspective: SignerPerspective) -> Bool {
        guard !perspective.signer.isEmpty, let otherName = perspective.otherSide, !otherName.isEmpty else { return false }
        let t = (" " + plain(passage) + " ").replacingOccurrences(of: " may not ", with: " maynot ")
        // A right the other side holds, however it is worded ("shall have no obligation… may delete").
        if ["no obligation", "without further notice", "permanently", "cannot be recovered"].contains(where: t.contains) { return false }
        if ContractResultMerger.hasOneSidedWords(passage) || ContractResultMerger.hasCostlyWords(passage) { return false }
        func subject(_ role: String) -> [String] { role == "you" ? ["you"] : [role.lowercased()] }
        let readerDuty = subject(perspective.signer).contains { name in
            ["shall", "agrees to", "must", "will", "is required to", "is responsible", "maynot"].contains { t.contains(" \(name) \($0) ") }
        }
        // "The Landlord may not consider any increase…": a ban on the other side protects the
        // reader, whatever it names (terminate, increase, fee).
        let otherBanned = (subject(otherName) + (perspective.signer == "you" ? ["we"] : [])).contains { name in
            ["maynot", "shall not", "will not", "agrees not to"].contains { t.contains(" \(name) \($0) ") }
        }
        if otherBanned, !readerDuty { return true }
        if ["terminat", "evict", "penalt", "fee", "forfeit", "liable", "indemn", "increase", "arbitrat", "default", "option", "delet", "remov"].contains(where: t.contains) { return false }
        let duties = ["shall", "agrees to", "agrees that", "must", "will", "is required to", "is responsible", "maynot", "shall not"]
        let rights = ["may", "has the right", "reserves the right", "is entitled", "can"]
        func names(_ role: String) -> [String] {
            role == "you" ? ["you"] : [role.lowercased(), "the " + role.lowercased()]
        }
        let signerNames = names(perspective.signer)
        var otherNames = names(otherName)
        if perspective.signer == "you" { otherNames += ["we"] }
        func has(_ who: [String], _ verbs: [String]) -> Bool {
            who.contains { name in verbs.contains { t.contains(" \(name) \($0) ") } }
        }
        // The reader owes nothing here, the other side takes on a duty and claims no right.
        return has(otherNames, duties + ["will not"])
            && !has(signerNames, duties) && !has(otherNames, rights)
    }

    static func isPromptEcho(_ text: String) -> Bool {
        let lower = text.lowercased()
        return ["copied word for word", "the sentence that states", "when it happens", "what happens then", "title of 2 to 5"].contains(where: lower.contains)
    }

    /// "a. …", "(b) …", "iv. …": one item of a lettered list.
    static func isLetteredItem(_ sentence: String) -> Bool {
        sentence.range(of: #"^\(?([a-z]|[ivx]{2,4})[.)]\s"#, options: .regularExpression) != nil
    }

    static let unreadNote = "Apple Intelligence would not read this part, so ContractLens filed it by its wording. Read it closely."

    /// Clauses for the parts the model refused ("May contain sensitive content" on an indemnity
    /// section): each paragraph in its own words, filed and rated by its wording alone.
    static func unreadClauses(from parts: [String], existing: [AnalyzedClause], limit: Int = 6) -> [AnalyzedClause] {
        var result: [AnalyzedClause] = []
        let have = existing.map { plain($0.quote) }
        for part in parts {
            var heading = ""
            for paragraph in unwrapped(part).components(separatedBy: "\n").map(\.trimmed) where !paragraph.isEmpty {
                let words = paragraph.split(separator: " ")
                if words.count < 8 || isHeadingLine(paragraph) {
                    let letters = paragraph.filter { $0.isLetter || $0 == " " || $0 == ";" || $0 == "," }.trimmed
                    if letters.count >= 3 { heading = PlainTextFormat.titleCased(letters) }
                    continue
                }
                guard !isBoilerplatePassage(paragraph), result.count < limit else { continue }
                let quote = words.count > 130 ? words.prefix(130).joined(separator: " ") + "…" : paragraph
                let key = plain(String(quote.prefix(80)))
                if have.contains(where: { $0.contains(key) }) { continue }
                let category = bestCategory(for: paragraph)
                let risk: AIRisk = ContractResultMerger.hasOneSidedWords(paragraph) || category == .indemnification ? .high : .medium
                result.append(AnalyzedClause(title: heading.isEmpty ? neutralTitle(for: paragraph, category: category) : heading,
                                             quote: quote, explanation: "", risk: risk, riskReason: unreadNote, category: category))
                heading = ""
            }
        }
        return result
    }

    /// "Purchase Option at End of Lease Term" (the summary box) and "Purchase Option" (the full
    /// term): one clause, with the longer wording and the higher rating.
    static func mergeSameTerm(_ clauses: [AnalyzedClause], contract: String = "") -> (clauses: [AnalyzedClause], removed: [String]) {
        // Where each clause's words sit, so terms far apart are never joined with "…"
        // (HUD lease: a rent blank in §10 was stitched to §29(b), 24,000 characters later).
        let source = contract.isEmpty ? "" : unwrapped(contract)
        func position(_ quote: String) -> Int? {
            guard !source.isEmpty, let range = source.range(of: String(quote.prefix(40))) else { return nil }
            return source.distance(from: source.startIndex, to: range.lowerBound)
        }
        func near(_ a: String, _ b: String) -> Bool {
            guard !source.isEmpty else { return true }
            guard let first = position(a), let second = position(b) else { return false }
            return abs(first - second) <= 1500
        }
        let stop: Set<String> = ["a", "an", "the", "of", "and", "or", "at", "to", "for", "in", "on", "by", "your", "our"]
        func key(_ title: String) -> Set<String> {
            Set(title.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init).filter { !stop.contains($0) })
        }
        var kept: [AnalyzedClause] = []
        var removed: [String] = []
        for clause in clauses {
            let words = key(clause.title)
            if words.count >= 2, let index = kept.firstIndex(where: {
                let other = key($0.title)
                // Same kind too: "Rent" terms 19 paragraphs apart were stitched into one clause.
                return other.count >= 2 && $0.category == clause.category && (other.isSubset(of: words) || words.isSubset(of: other))
                    && near($0.quote, clause.quote)
            }) {
                // Both wordings are kept (a merge once dropped "Subletter may deduct such costs from the
                // security deposit"); too long together, and they stay two clauses.
                let both = kept[index].quote + " … " + clause.quote
                if both.split(separator: " ").count <= 160 {
                    removed.append("same term as \(kept[index].title): \(clause.title)")
                    if ContractResultMerger.rank(clause.risk) > ContractResultMerger.rank(kept[index].risk) { kept[index].risk = clause.risk }
                    if clause.title.count < kept[index].title.count { kept[index].title = clause.title }
                    if kept[index].riskReason.isEmpty { kept[index].riskReason = clause.riskReason }
                    kept[index].quote = both
                    continue
                }
            }
            kept.append(clause)
        }
        return (kept, removed)
    }

    /// Severability, entire agreement, counterparts, plain governing law: standard terms that pad
    /// the list (seen as "General", "Enforceability", and "No renewal" on an entire-agreement sentence).
    static func isBoilerplatePassage(_ text: String) -> Bool {
        let t = plain(text)
        // A table of contents written as questions ("HOW WILL I BE BILLED? … CAN I CANCEL? …").
        if text.filter({ $0 == "?" }).count >= 4 { return true }
        if ["arbitrat", "jury", "class action", "venue", "court", "jurisdiction", "renew", "fee", "$"].contains(where: t.contains) { return false }
        let markers = ["severab", "invalid or unenforceable", "held unenforceable", "is unenforceable", "no waiver", "waiver must be", "waivers must be", "failure to enforce", "entire agreement", "supersedes all prior",
                       "counterparts", "headings are for", "headings in this", "governed by the laws of", "governed by federal law"]
        return markers.contains(where: t.contains)
    }

    /// Party names must appear in the contract; role words the contract never uses are dropped
    /// ("Member (Tenant/Customer/Subscriber)" in a gym contract).
    /// Parties the opening paragraph names with a defined role: `Ophelia Brandvold ("Landlord")`.
    /// The model sometimes leaves one side out; these come straight from the contract.
    static func definedParties(in contract: String) -> [AnalyzedParty] {
        let opening = String(unwrapped(contract).prefix(2000))
        let roles = Set((SignerRoleDetector.readerRoles + SignerRoleDetector.otherRoles).map { $0.lowercased() })
        guard let paren = try? NSRegularExpression(pattern: #"\(\s*(?:(?:the|this|together|collectively|each|a|an|hereinafter),?\s+)*["“]([A-Za-z -]{3,25})["”]\s*\)"#),
              let nameRun = try? NSRegularExpression(pattern: #"(?:[A-Z0-9][\w.&'’-]*)(?:,? (?:[A-Z0-9&][\w.&'’-]*|and [A-Z][\w.&'’-]*|of [A-Z][\w.&'’-]*))*"#) else { return [] }
        let ns = opening as NSString
        var result: [AnalyzedParty] = []
        var cursor = 0
        for match in paren.matches(in: opening, range: NSRange(location: 0, length: ns.length)) {
            var segment = ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            cursor = match.range.location + match.range.length
            let role = ns.substring(with: match.range(at: 1))
            guard roles.contains(role.lowercased()) else { continue }
            if let between = segment.range(of: " between ", options: .backwards) { segment = String(segment[between.upperBound...]) }
            segment = segment.replacingOccurrences(of: #"^[\s,;]*(and\s+)?"#, with: "", options: .regularExpression)
            let runs = nameRun.matches(in: segment, range: NSRange(location: 0, length: (segment as NSString).length))
            guard let run = runs.first(where: { $0.range.location == 0 }) ?? runs.last else { continue }
            let name = (segment as NSString).substring(with: run.range).trimmingCharacters(in: CharacterSet(charactersIn: " ,.;"))
                + ((segment as NSString).substring(with: run.range).hasSuffix("Co.") || (segment as NSString).substring(with: run.range).hasSuffix("Inc.") ? "." : "")
            // Not the document's own title ("CLOSED-END MOTOR VEHICLE LEASE AGREEMENT").
            let lowerName = name.lowercased()
            guard name.split(separator: " ").count >= 2, !ContractResultMerger.hasCalendarDate(name), name != name.uppercased(),
                  !["agreement", "contract", "lease", "terms"].contains(where: lowerName.contains) else { continue }
            result.append(AnalyzedParty(name: name, role: role, obligations: []))
        }
        return result
    }

    /// The model's parties, plus any the opening paragraph defines that it left out.
    /// Last pass on the party list: no form numbers or agencies, no name that repeats another
    /// ("GitHub and our Affiliates" beside "GitHub"; both tenants together beside each alone),
    /// and the reader's own side is always on it.
    static func tidyParties(_ parties: [AnalyzedParty], perspective: SignerPerspective) -> [AnalyzedParty] {
        let agencyWords = ["department of", "office of", "bureau", "commission", "customer relations", "hud"]
        var result = parties.filter { party in
            let lower = party.name.lowercased()
            if lower.range(of: #"\d{3,}"#, options: .regularExpression) != nil { return false }
            return !agencyWords.contains { word in word == "hud" ? lower == "hud" : lower.contains(word) }
        }
        result = result.filter { party in
            let key = ContractResultMerger.partyKey(party.name)
            return !result.contains { other in
                let otherKey = ContractResultMerger.partyKey(other.name)
                return otherKey.count >= 4 && otherKey != key && key.contains(otherKey)
            }
        }
        let signer = perspective.signer
        if !signer.isEmpty {
            let role = signer == "you" ? "Customer" : signer
            let listed = result.contains { $0.role.lowercased().contains(role.lowercased()) || $0.name.lowercased() == role.lowercased() }
            // "You" is added only when the reader's side is missing, not beside a named second party.
            if !listed, result.count < 2, signer == "you" || !result.isEmpty {
                result.append(AnalyzedParty(name: "You", role: role, obligations: []))
            }
        }
        return result
    }

    static func withDefinedParties(_ parties: [AnalyzedParty], contract: String) -> [AnalyzedParty] {
        var result = parties
        for party in definedParties(in: contract) {
            let key = ContractResultMerger.partyKey(party.name)
            if result.contains(where: { let other = ContractResultMerger.partyKey($0.name); return other.contains(key) || key.contains(other) }) { continue }
            result.append(party)
        }
        return result
    }

    static func verify(_ parties: [AnalyzedParty], contract: String) -> [AnalyzedParty] {
        let source = plain(contract)
        let compactSource = ContractResultMerger.normalizedKey(contract)
        var result: [AnalyzedParty] = []
        for var party in parties {
            var name = party.name.trimmed
            var roleText = party.role
            if let open = name.firstIndex(of: "(") {
                roleText += "/" + name[name.index(after: open)...].replacingOccurrences(of: ")", with: "")
                name = String(name[..<open]).trimmed
            }
            let key = ContractResultMerger.normalizedKey(name)
            guard key.count >= 2, compactSource.contains(key) || source.contains(plain(name)) else { continue }
            let roles = roleText
                .components(separatedBy: CharacterSet(charactersIn: "/,()"))
                .flatMap { $0.components(separatedBy: " or ") }
                .map(\.trimmed)
                .filter { !$0.isEmpty && source.contains(plain($0)) && ContractResultMerger.normalizedKey($0) != key }
            var seen = Set<String>()
            party.name = name
            party.role = roles.filter { seen.insert(ContractResultMerger.normalizedKey($0)).inserted }.joined(separator: " / ")
            if result.contains(where: { ContractResultMerger.partyKey($0.name) == ContractResultMerger.partyKey(name) }) { continue }
            // "Member ()", "you ()", "Receiving Party (Party)": a role, not a party.
            if ContractResultMerger.genericPartyWords.contains(ContractResultMerger.partyKey(name)) { continue }
            // Long terms of service name many bystanders ("Government", "Collection agency", a
            // 25-word "you, on behalf of…"): a party is named up front or comes up again and again.
            guard name.split(separator: " ").count <= 7 else { continue }
            let needle = plain(name)
            let mentions = source.components(separatedBy: needle).count - 1
            guard mentions >= 3 || plain(String(contract.prefix(1500))).contains(needle) else { continue }
            result.append(party)
        }
        return Array(result.prefix(6))
    }

    /// A date's value must be stated in the contract (its numbers appear there).
    static func verify(_ dates: [AnalyzedDate], contract: String) -> [AnalyzedDate] {
        let stated = statedNumbers(in: contract)
        return dates.filter { date in
            numbers(in: date.value).allSatisfy(stated.contains)
        }
    }
}
