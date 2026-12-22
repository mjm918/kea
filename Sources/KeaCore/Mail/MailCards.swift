import Foundation

/// A parcel on its way.
public struct MailParcel: Equatable, Sendable {
    /// The carrier, when the mail names it or the number's shape gives it away ("UPS").
    public var carrier: String?
    /// The tracking number, without spaces.
    public var number: String
    /// The https tracking link, when the mail has one.
    public var link: URL?

    public init(carrier: String? = nil, number: String, link: URL? = nil) {
        self.carrier = carrier
        self.number = number
        self.link = link
    }
}

/// One flight of a trip.
public struct MailTrip: Equatable, Sendable {
    /// The flight code, like "HA 482".
    public var flight: String
    /// The day and time written near the flight code, as far as the mail gives them
    /// (year, month, day, hour, minute). No time zone: it is the time as printed.
    public var when: DateComponents?
    /// The booking reference, like "K7XQ2P".
    public var booking: String?

    public init(flight: String, when: DateComponents? = nil, booking: String? = nil) {
        self.flight = flight
        self.when = when
        self.booking = booking
    }
}

/// What was paid.
public struct MailReceipt: Equatable, Sendable {
    public var total: Decimal
    /// The currency code ("USD", "EUR", "MYR"). When the mail shows only a sign that several
    /// currencies share, this is the sign as written ("$", "¥", "Rs").
    public var currency: String
    public var order: String?

    public init(total: Decimal, currency: String, order: String? = nil) {
        self.total = total
        self.currency = currency
        self.order = order
    }
}

/// Light facts for cards above a mail. Only clear patterns are taken; anything loose is left out.
public struct MailCards: Equatable, Sendable {
    public var parcels: [MailParcel]
    public var trips: [MailTrip]
    public var receipts: [MailReceipt]

    public init(parcels: [MailParcel] = [], trips: [MailTrip] = [], receipts: [MailReceipt] = []) {
        self.parcels = parcels
        self.trips = trips
        self.receipts = receipts
    }

    public var isEmpty: Bool { parcels.isEmpty && trips.isEmpty && receipts.isEmpty }

    /// Finds parcels, flights and receipts in one mail.
    public static func find(in facts: MailFacts) -> MailCards {
        let subject = MailText.tidy(facts.subject)
        let body = MailText.tidy(String(facts.words.prefix(30_000)))
        let anchors = facts.html.isEmpty ? [] : MailMarkup.anchors(in: facts.html).anchors
        return MailCards(parcels: parcels(subject: subject, body: body, facts: facts, anchors: anchors),
                         trips: trips(subject: subject, body: body),
                         receipts: receipts(subject: subject, body: body))
    }

    // MARK: Parcels

    private static let shipWords = MailPattern(
        #"(?<![a-z])(?:shipped|shipping|shipment|tracking|track your|delivery|delivered|out for delivery|parcel|package|dispatched|on its way|on the way|courier|consignment|versand|sendung|colis|livraison|envío|spedizione|penghantaran|bungkusan|dihantar)(?![a-z])"#)
    private static let upsNumber = MailPattern(#"(?<![A-Z0-9])1Z[0-9A-Z]{16}(?![A-Za-z0-9])"#, caseBlind: false)
    private static let postNumber = MailPattern(#"(?<![A-Z0-9])[A-Z]{2}[0-9]{9}[A-Z]{2}(?![A-Za-z0-9])"#, caseBlind: false)
    private static let labelledNumber = MailPattern(
        #"(?i:tracking|consignment|waybill|awb|shipment|parcel|sendungs?|suivi|seguimiento|penjejakan)\s*(?i:number|no\.?|num\.?|nr\.?|id|code|#|nummer|:)\s*(?i:is)?\s*[#=:]?\s*\n?\s*((?:[0-9]{4} ){3,5}[0-9]{2,4}|[A-Z0-9]{8,34})(?![A-Za-z0-9])"#,
        caseBlind: false)
    private static let trackLabel = MailPattern(#"(?<![a-z])(?:track|tracking|lacak|jejak|verfolgen|suivre|rastrear|seguimiento)(?![a-z])"#)
    private static let carriers: [(pattern: MailPattern, name: String)] = [
        (MailPattern(#"(?<![A-Za-z])UPS(?![A-Za-z])|(?<![a-z])ups\.com"#, caseBlind: false), "UPS"),
        (MailPattern(#"(?<![A-Za-z])USPS(?![A-Za-z])|(?<![a-z])usps\.com"#, caseBlind: false), "USPS"),
        (MailPattern(#"(?<![A-Za-z])DHL(?![A-Za-z])|(?<![a-z])dhl\."#, caseBlind: false), "DHL"),
        (MailPattern(#"(?<![A-Za-z])DPD(?![A-Za-z])|(?<![a-z])dpd\."#, caseBlind: false), "DPD"),
        (MailPattern(#"(?<![A-Za-z])GLS(?![A-Za-z])"#, caseBlind: false), "GLS"),
        (MailPattern(#"(?<![A-Za-z])J&T(?![A-Za-z])"#, caseBlind: false), "J&T"),
        (MailPattern(#"(?<![a-z])fedex(?![a-z])"#), "FedEx"),
        (MailPattern(#"(?<![a-z])royal mail(?![a-z])"#), "Royal Mail"),
        (MailPattern(#"(?<![a-z])pos ?laju(?![a-z])|(?<![a-z])pos malaysia(?![a-z])"#), "Pos Malaysia"),
        (MailPattern(#"(?<![a-z])ninja ?van(?![a-z])"#), "Ninja Van"),
        (MailPattern(#"(?<![a-z])canada post(?![a-z])"#), "Canada Post"),
        (MailPattern(#"(?<![a-z])australia post(?![a-z])|(?<![a-z])auspost(?![a-z])"#), "Australia Post"),
        (MailPattern(#"(?<![a-z])aramex(?![a-z])"#), "Aramex"),
        (MailPattern(#"(?<![a-z])sf express(?![a-z])"#), "SF Express"),
        (MailPattern(#"(?<![a-z])la poste(?![a-z])|(?<![a-z])colissimo(?![a-z])"#), "La Poste"),
        (MailPattern(#"(?<![a-z])deutsche post(?![a-z])"#), "Deutsche Post"),
        (MailPattern(#"(?<![a-z])postnl(?![a-z])"#), "PostNL"),
        (MailPattern(#"(?<![a-z])purolator(?![a-z])"#), "Purolator"),
        (MailPattern(#"(?<![a-z])evri(?![a-z])"#), "Evri"),
    ]

    private static func carrier(in text: String) -> String? {
        carriers.first { $0.pattern.has(text) }?.name
    }

    private static func parcels(subject: String, body: String, facts: MailFacts, anchors: [MailAnchor]) -> [MailParcel] {
        let words = subject + "\n" + body
        guard shipWords.has(words) else { return [] }
        let whole = words as NSString
        var found: [(number: String, carrier: String?, place: Int)] = []
        func add(_ number: String, _ carrier: String?, _ place: Int) {
            if !found.contains(where: { $0.number == number }) { found.append((number, carrier, place)) }
        }
        for hit in upsNumber.all(in: words) { add(hit[0], "UPS", hit.start) }
        for hit in postNumber.all(in: words) { add(hit[0], nil, hit.start) }
        for hit in labelledNumber.all(in: words) {
            let number = hit[1].filter { $0 != " " }
            // Six digits at least, and written in capitals: this keeps plain words out.
            guard number.filter(\.isNumber).count >= 6, let range = hit.range(1) else { continue }
            add(number, nil, range.location)
        }
        guard !found.isEmpty else { return [] }

        let sender = carrier(in: facts.from.name + " " + facts.from.domain)
        var parcels: [MailParcel] = []
        for entry in found.sorted(by: { $0.place < $1.place }).prefix(3) {
            let near = whole.mailBefore(entry.place, 120) + " " + whole.mailAfter(entry.place, 120)
            let name = entry.carrier ?? carrier(in: near) ?? sender ?? carrier(in: subject)
            parcels.append(MailParcel(carrier: name, number: entry.number, link: trackingLink(for: entry.number, anchors: anchors, text: facts.text)))
        }
        return parcels
    }

    private static func trackingLink(for number: String, anchors: [MailAnchor], text: String) -> URL? {
        func secure(_ address: String) -> URL? {
            let tidy = MailHTML.tidy(address: address)
            guard MailHTML.scheme(of: tidy) == "https", let url = URL(string: tidy), url.host != nil else { return nil }
            return url
        }
        if let anchor = anchors.first(where: { $0.href.contains(number) }), let url = secure(anchor.href) { return url }
        if let anchor = anchors.first(where: { trackLabel.has($0.label) }), let url = secure(anchor.href) { return url }
        let lines = MailText.tidy(text).split(separator: "\n").map(String.init)
        for line in lines where line.contains(number) || trackLabel.has(line) {
            for address in MailText.addresses(in: line) where address.text.contains(number) || trackLabel.has(line) {
                if let url = secure(address.text) { return url }
            }
        }
        return nil
    }

    // MARK: Trips

    private static let flightCode = MailPattern(
        #"(?<![A-Za-z])(?i:flight|flug|vol|vuelo|volo|penerbangan)\s*(?i:number|no\.?|nr\.?)?\s*[#:]?\s*((?:[A-Z]{2}|[A-Z][0-9]|[0-9][A-Z]))\s?([0-9]{1,4})(?![0-9A-Za-z])"#,
        caseBlind: false)
    private static let bookingCode = MailPattern(
        #"(?i:booking (?:reference|ref\.?|code|number|no\.?)|confirmation (?:code|number|no\.?)|record locator|reservation (?:code|number|no\.?)|(?<![a-z])pnr|buchungscode|buchungsnummer|référence de réservation|código de reserva|nombor tempahan|kod tempahan)\s*(?i:is)?\s*[#:]?\s*\n?\s*([A-Z0-9]{5,8})(?![A-Za-z0-9])"#,
        caseBlind: false)
    private static let notBooking: Set<String> = [
        "STATUS", "NUMBER", "DETAILS", "FLIGHT", "FLIGHTS", "DEPART", "ARRIVE", "CLASS", "TOTAL", "TICKET", "BOOKING",
        "PASSENGER", "TRAVEL", "ECONOMY", "BUSINESS", "CONFIRMED", "PENDING", "ISSUED", "BELOW", "ABOVE",
    ]
    private static let monthNames = "jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|jun(?:e)?|jul(?:y)?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?"
    private static let dayFirst = MailPattern("(?<![0-9])([0-9]{1,2})(?:st|nd|rd|th)?\\s(\(monthNames))\\.?(?![a-z]),?(?:\\s((?:19|20)[0-9]{2}))?")
    private static let monthFirst = MailPattern("(?<![a-z])(\(monthNames))\\.?\\s([0-9]{1,2})(?:st|nd|rd|th)?(?![0-9]),?(?:\\s((?:19|20)[0-9]{2}))?")
    private static let isoDay = MailPattern(#"(?<![0-9])((?:19|20)[0-9]{2})-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])(?![0-9])"#)
    private static let clock = MailPattern(#"(?<![0-9:])([01]?[0-9]|2[0-3]):([0-5][0-9])(?::[0-5][0-9])?\s?(am|pm|a\.m\.|p\.m\.)?(?![0-9:])"#)

    private static func month(_ name: String) -> Int? {
        let names = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
        return names.firstIndex(of: String(name.lowercased().prefix(3))).map { $0 + 1 }
    }

    /// The first day and time written in a piece of text, or nil when it has neither.
    static func when(in text: String) -> DateComponents? {
        var parts = DateComponents()
        var dayPlace = Int.max
        if let hit = isoDay.first(in: text) {
            parts.year = Int(hit[1])
            parts.month = Int(hit[2])
            parts.day = Int(hit[3])
            dayPlace = hit.start
        }
        if let hit = dayFirst.first(in: text), hit.start < dayPlace, let day = Int(hit[1]), (1...31).contains(day) {
            parts.year = Int(hit[3])
            parts.month = month(hit[2])
            parts.day = day
            dayPlace = hit.start
        }
        if let hit = monthFirst.first(in: text), hit.start < dayPlace, let day = Int(hit[2]), (1...31).contains(day) {
            parts.year = Int(hit[3])
            parts.month = month(hit[1])
            parts.day = day
            dayPlace = hit.start
        }
        if let hit = clock.first(in: text), var hour = Int(hit[1]), let minute = Int(hit[2]) {
            let half = hit[3].lowercased()
            if half.hasPrefix("p"), hour < 12 { hour += 12 }
            if half.hasPrefix("a"), hour == 12 { hour = 0 }
            parts.hour = hour
            parts.minute = minute
        }
        return parts.day == nil && parts.hour == nil ? nil : parts
    }

    private static func trips(subject: String, body: String) -> [MailTrip] {
        let words = subject + "\n" + body
        let whole = words as NSString
        let flights = flightCode.all(in: words)
        guard !flights.isEmpty else { return [] }

        var booking: String?
        for hit in bookingCode.all(in: words) {
            let code = hit[1]
            let letters = code.allSatisfy(\.isLetter)
            // A word in capitals is not a booking code. Codes of letters only are six long.
            if notBooking.contains(code) || (letters && code.count != 6) { continue }
            booking = code
            break
        }

        var trips: [MailTrip] = []
        for hit in flights {
            let flight = hit[1] + " " + hit[2]
            guard !["AM", "PM"].contains(hit[1]), !trips.contains(where: { $0.flight == flight }) else { continue }
            let after = when(in: whole.mailAfter(hit.end, 250))
            trips.append(MailTrip(flight: flight, when: after ?? when(in: whole.mailBefore(hit.start, 120)), booking: booking))
            if trips.count == 4 { break }
        }
        return trips
    }

    // MARK: Receipts

    private static let receiptWords = MailPattern(
        #"(?<![a-z])(?:receipt|invoice|order|payment|purchase|paid|resit|rechnung|bestellung|facture|commande|recibo|pedido|factura|ricevuta|pesanan|bayaran)(?![a-z])"#)
    private static let firstTotal = MailPattern(
        #"(?<![a-z])(?:grand total|order total|total paid|amount paid|total charged|amount charged|total amount|payment total|you paid|gesamtsumme|gesamtbetrag|total ttc|importe total|jumlah keseluruhan|jumlah bayaran)(?![a-z])"#)
    private static let anyTotal = MailPattern(#"(?<![a-z\-])(?:total|amount due|jumlah|summe|montant total|totale)(?![a-z])"#)
    private static let notTotal = MailPattern(
        #"sub[ \-]?total|total\s+(?:tax|vat|gst|savings?|saved|discount|items?|points|weight|qty|quantity)|(?:tax|vat|gst|shipping|discount|items?)[\s\-]+total|zwischensumme|sous-total"#)
    private static let number = #"((?:[0-9]{1,3}(?:[.,' ][0-9]{3})+|[0-9]+)(?:[.,][0-9]{1,2})?)"#
    private static let codes = "usd|eur|gbp|myr|sgd|aud|cad|inr|jpy|chf|cny|hkd|nzd|sek|nok|dkk|krw|thb|idr|php|aed|brl|mxn|pln|zar"
    private static let moneyFirst = MailPattern("(US\\$|AU\\$|CA\\$|A\\$|C\\$|S\\$|HK\\$|NZ\\$|[$€£¥₹₩]|(?<![A-Za-z])(?:(?i:\(codes))|RM|Rs\\.?)(?![A-Za-z]))\\s?\(number)(?![0-9])", caseBlind: false)
    private static let moneyLast = MailPattern("(?<![0-9.,])\(number)\\s?([€£¥₹₩]|(?i:\(codes))(?![A-Za-z]))", caseBlind: false)
    private static let orderNumber = MailPattern(
        #"(?<![A-Za-z])(?i:order|invoice|receipt|bestell(?:ung)?|commande|pedido|pesanan)\s*(?:(?i:number|no\.?|num\.?|nr\.?|id|nummer|n°)\s*(?i:is)?\s*[#:]?|[#:])\s*\n?\s*#?\s*((?=[A-Z0-9\-]*[0-9])[A-Z0-9][A-Z0-9\-]{2,24}[A-Z0-9])(?![A-Za-z0-9])"#,
        caseBlind: false)
    private static let signs: [String: String] = [
        "US$": "USD", "AU$": "AUD", "A$": "AUD", "CA$": "CAD", "C$": "CAD", "S$": "SGD", "HK$": "HKD", "NZ$": "NZD",
        "€": "EUR", "£": "GBP", "₹": "INR", "₩": "KRW", "RM": "MYR",
    ]

    /// Reads "1,299.00", "1.299,00" or "1 299,00" as a number.
    static func amount(_ text: String) -> Decimal? {
        var whole = text
        var cents = ""
        if let mark = text.lastIndex(where: { $0 == "." || $0 == "," }) {
            let tail = text[text.index(after: mark)...]
            // One or two digits after the last mark are cents. Three are a thousands group.
            if tail.count <= 2 {
                cents = String(tail)
                whole = String(text[..<mark])
            }
        }
        let digits = whole.filter(\.isNumber)
        guard !digits.isEmpty, digits.count <= 12 else { return nil }
        return Decimal(string: cents.isEmpty ? digits : digits + "." + cents)
    }

    /// The first amount with its currency in a piece of text.
    static func money(in text: String) -> (total: Decimal, currency: String)? {
        let first = moneyFirst.first(in: text)
        let last = moneyLast.first(in: text)
        if let first, last == nil || first.start <= last!.start, let total = amount(first[2]) {
            let sign = first[1]
            return (total, signs[sign] ?? (sign.count == 3 && sign.allSatisfy(\.isLetter) ? sign.uppercased() : sign.replacingOccurrences(of: ".", with: "")))
        }
        if let last, let total = amount(last[1]) {
            let sign = last[2]
            return (total, signs[sign] ?? sign.uppercased())
        }
        return nil
    }

    private static func receipts(subject: String, body: String) -> [MailReceipt] {
        guard receiptWords.has(subject) || receiptWords.has(body) else { return [] }
        let lines = body.split(separator: "\n").map(String.init)
        var best: (total: Decimal, currency: String)?
        var loose: (total: Decimal, currency: String)?
        for (index, line) in lines.enumerated() {
            let isFirst = firstTotal.has(line)
            guard isFirst || anyTotal.has(line), !notTotal.has(line) else { continue }
            // The amount stands on the same line after the label, or alone on the next line.
            let label = (isFirst ? firstTotal : anyTotal).first(in: line)
            let rest = (line as NSString).mailCut(label?.end ?? 0, (line as NSString).length)
            var found = money(in: rest)
            if found == nil, MailText.squash(rest).count <= 3, index + 1 < lines.count, lines[index + 1].count <= 24 {
                found = money(in: lines[index + 1])
            }
            guard let found else { continue }
            if isFirst {
                best = found
                break
            }
            // Of plain "Total" lines the last one counts: it comes after tax and shipping.
            loose = found
        }
        guard let total = best ?? loose else { return [] }
        let order = orderNumber.first(in: subject)?[1] ?? orderNumber.first(in: body)?[1]
        return [MailReceipt(total: total.total, currency: total.currency, order: order)]
    }
}
