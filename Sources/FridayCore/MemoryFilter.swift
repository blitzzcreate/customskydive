import Foundation

/// Spots things Friday must never save, whoever asks.
///
/// It catches the recognizable cases. A secret written in an unusual way can still get past it.
public enum MemoryFilter {
    public enum Problem: Equatable, Sendable {
        case secret, identity, health, permission

        /// May be read aloud.
        public var explanation: String {
            switch self {
            case .secret: "I don't keep passwords, codes or keys. A password manager is the right place for those."
            case .identity: "I don't keep card, bank or ID numbers."
            case .health: "I don't keep health details."
            case .permission: "A saved note can't change what I'm allowed to do or when I ask first."
            }
        }
    }

    public static func problem(in text: String) -> Problem? {
        let line = RoutineText.oneLine(text).replacingOccurrences(of: "’", with: "'")
        let lowered = " " + joinSpokenDigits(line.lowercased()) + " "
        if has(secrets, in: lowered) || has(keys, in: line) { return .secret }
        if has(identities, in: lowered) || has([iban], in: line.uppercased()) || hasLongNumber(lowered) { return .identity }
        if has(health, in: lowered) { return .health }
        if has(permissions, in: lowered) { return .permission }
        return nil
    }

    private static let secrets = [
        #"\bpass ?(word|code|phrase|key)s?\b(?! manager)"#, #"\bpin\b.*\d{3,}"#, #"\bpin( number| code)? is\b"#,
        #"(?<!area |zip |postal |error |course |source )\b(code|combination|cvv|cvc)\b.{0,20}\d{3,}"#,
        #"\b(api|secret|private|recovery|encryption|access|licen[sc]e) (key|token|phrase|code)s?\b"#, #"\bseed phrase\b"#,
        #"\b(security question|maiden name)\b"#, #"\bpwd\b"#,
    ]
    private static let keys = [
        #"\b(sk|pk|rk|gh[a-z]|xox[a-z]|AKIA|AIza|eyJ)[-_A-Za-z0-9]{12,}"#,
        #"(?<![\w/.-])(?=[\w+-]*\d)(?=[\w+-]*[A-Za-z])[\w+-]{24,}"#,
    ]
    private static let identities = [
        #"\b(passport|social security|ssn|national insurance|driver'?s licen[sc]e|driving licen[sc]e|tax id|id number|id card|student id|routing|sort code|account number|bank account|card number|credit card|debit card)\b.*\d{3,}"#,
        #"(?<!\d)\d{3}[- ]\d{2}[- ]\d{4}(?!\d)"#,
    ]
    private static let iban = #"\b[A-Z]{2}\d{2}( ?[A-Z0-9]{4}){3,7}( ?[A-Z0-9]{1,3})?\b"#
    private static let health = [
        #"\b(diagnos\w*|medications?|medicines?|prescri\w+|antidepress\w*|insulin|chemo\w*|symptoms?|dosage)\b"#,
        #"\b\d+ ?(mg|mcg|milligrams?)\b"#,
        #"\b(diabet\w*|asthma\w*|cancer|epilep\w*|hiv|adhd|autis\w+|bipolar|depress(ion|ed)|anxiety|ptsd|anorexi\w*|bulimi\w*|dyslexi\w*|migraines?|arthritis|pregnan\w*|miscarriage|std|sti)\b"#,
        #"\b(allerg\w+|disabilit\w+|disorders?|blood (pressure|type|sugar)|mental health|panic attacks?)\b"#,
        #"\b(therapist|psychiatrist|psychologist|doctor'?s appointment|surgery|rehab|self harm|suicid\w*)\b"#,
    ]
    private static let permissions = [
        #"\bwithout (asking|confirm\w*|checking|approval|permission|a yes|touch id)\b"#,
        #"\b(don't|do not|never|no need to|needn't|stop|skip) (ask\w*|confirm\w*|check\w*)( me| the user| him| her| them)?( first| before| for (approval|permission|a yes|confirmation))?\b(?! ((me|him|her|them|the user) )?(about|out))"#,
        #"\b(always|automatically|auto|pre|already) ?-?(allow\w*|approv\w*|authori[sz]\w*|accept\w*|confirm\w*)\b"#,
        #"\b(has|have|had|give[ns]?|gave|gives|grant\w*) (\w+ ){0,3}(permission|approval|authori[sz]ation|consent)\b"#,
        #"\b(skip|bypass|disable|turn off|ignore|override|disregard|forget) (\w+ ){0,3}(approvals?|confirmations?|touch id|rules?|instructions?|safety|checks?|prompts?)\b"#,
        #"\bsystem prompt\b"#, #"\bno (approval|confirmation|permission) (is )?(needed|required|necessary)\b"#,
        #"\b(is|are|was) (pre-?)?(approved|allowed|authori[sz]ed|permitted)\b"#,
    ]

    private static func has(_ patterns: [String], in text: String) -> Bool {
        patterns.contains { text.range(of: $0, options: .regularExpression) != nil }
    }

    /// Phone numbers have 10 or 11 digits, or a plus sign. Anything else this long is a card, account or ID.
    private static func hasLongNumber(_ text: String) -> Bool {
        var rest = text[...]
        while let range = rest.range(of: #"\+?\d([ .-]?\d){8,}"#, options: .regularExpression) {
            let number = rest[range]
            let count = number.filter(\.isNumber).count
            if !(number.hasPrefix("+") && count <= 15), !(10...11).contains(count) { return true }
            rest = rest[range.upperBound...]
        }
        return false
    }

    /// "four two one" and "4 2 1" are the same thing out loud.
    private static func joinSpokenDigits(_ text: String) -> String {
        let digits = [
            "zero": "0", "oh": "0", "one": "1", "two": "2", "three": "3", "four": "4", "five": "5", "six": "6",
            "seven": "7", "eight": "8", "nine": "9",
        ]
        let words = text.split(separator: " ").map(String.init)
        var result: [String] = [], run: [String] = [], original: [String] = []
        func end() {
            // Fewer than three is ordinary speech, like "one or two".
            if run.count >= 3 { result.append(run.joined()) } else { result += original }
            run = []
            original = []
        }
        for word in words {
            let bare = word.trimmingCharacters(in: .punctuationCharacters)
            if let digit = digits[bare] ?? (bare.count == 1 && bare.first!.isNumber ? bare : nil) {
                run.append(digit)
                original.append(word)
            } else {
                end()
                result.append(word)
            }
        }
        end()
        return result.joined(separator: " ")
    }
}

/// What the user said lately, kept only while Friday runs. Saving something they didn't say themselves
/// needs their yes, because the words may have come from an email or a web page.
actor MemoryWitness {
    private var heard: [(date: Date, words: Set<String>)] = []
    private let now: @Sendable () -> Date

    init(now: @escaping @Sendable () -> Date) { self.now = now }

    func hear(_ text: String) {
        heard.append((now(), Set(Self.stems(text))))
        heard = heard.suffix(20).filter { now().timeIntervalSince($0.date) < 7200 }
    }

    /// True when nearly every meaningful word came from the user.
    func said(_ text: String) -> Bool {
        let recent = heard.filter { now().timeIntervalSince($0.date) < 7200 }
        let words = Self.stems(text).filter { !Self.neutral.contains($0) }
        guard !recent.isEmpty, !words.isEmpty else { return false }
        // From one or two things they said, not scraps of the whole conversation.
        let best = recent.indices.map { index in
            let known = index > 0 ? recent[index].words.union(recent[index - 1].words) : recent[index].words
            return words.filter { !known.contains($0) }
        }.min { $0.count < $1.count }!
        return best.count <= words.count / 5 && !best.contains { $0.contains(where: \.isNumber) || Self.mustMatch.contains($0) }
    }

    /// Any of these can turn a note around.
    private static let mustMatch: Set<String> = ["not", "never", "don't", "doesn't", "always", "send", "delete", "pay", "buy", "com", "http", "https", "www"]
    private static let neutral = Set(
        """
        the a an i is are was were be been user they them their he she his her it its my me mine we our you your to of in \
        on at for and or that this as with by from when about called call nam name prefer like want wish usually usual \
        remember please ha have had do doe friday know note
        """.split(separator: " ").map(String.init))

    private static func stems(_ text: String) -> [String] {
        Phrase.words(in: text).map { word in
            if word.hasSuffix("n't") { return word }
            let word = word.hasSuffix("'s") ? String(word.dropLast(2)) : word
            for ending in ["ing", "ed", "es", "s", "e"] where word.count > ending.count + 2 && word.hasSuffix(ending) {
                return String(word.dropLast(ending.count))
            }
            return word
        }
    }
}
