import XCTest
@testable import KeaCore

final class MailCardsTests: XCTestCase {
    // MARK: Parcels

    func testParcelWithClearNumberAndLink() {
        let html = """
            <p>Good news, Sam: your order has shipped with UPS.</p>
            <p>Tracking number: <a href="https://track.carrier.example/t/1Z999AA10123456784">1Z999AA10123456784</a></p>
            <p><a href="https://shop.fernhill.example/orders/48291">View order</a></p>
            """
        let cards = MailCards.find(in: Sample.mail(from: "Fernhill Store <orders@shop.fernhill.example>", subject: "Your order has shipped", html: html))
        XCTAssertEqual(cards.parcels, [MailParcel(carrier: "UPS", number: "1Z999AA10123456784",
                                                   link: URL(string: "https://track.carrier.example/t/1Z999AA10123456784"))])
    }

    func testLabelledNumberWithNamedCarrierAndTrackButton() {
        let html = """
            <p>Your parcel is on its way with Pos Laju.</p>
            <table><tr><td>Tracking no.</td><td>EN123456785MY</td></tr></table>
            <a href="https://shop.fernhill.example/track?o=48291" style="padding:10px">Track your parcel</a>
            """
        let cards = MailCards.find(in: Sample.mail(subject: "Shipped!", html: html))
        XCTAssertEqual(cards.parcels, [MailParcel(carrier: "Pos Malaysia", number: "EN123456785MY",
                                                   link: URL(string: "https://shop.fernhill.example/track?o=48291"))])
    }

    func testDigitGroupsAfterALabelInPlainText() {
        let text = "Your package was dispatched today.\nTracking number: 9400 1000 0000 0000 0000 00\nTrack it: https://post.example/go?n=9400100000000000000000\n"
        let cards = MailCards.find(in: Sample.mail(subject: "Dispatched", text: text))
        XCTAssertEqual(cards.parcels.first?.number, "9400100000000000000000")
        XCTAssertNil(cards.parcels.first?.carrier)
        XCTAssertEqual(cards.parcels.first?.link?.host, "post.example")
    }

    func testNoParcelWithoutShippingWordsOrAClearNumber() {
        XCTAssertTrue(MailCards.find(in: Sample.mail(subject: "Part list", text: "Part 1Z999AA10123456784 is in the drawer.")).parcels.isEmpty)
        XCTAssertTrue(MailCards.find(in: Sample.mail(subject: "Shipped", text: "Your parcel is on its way. Tracking number: available soon.")).parcels.isEmpty)
        XCTAssertTrue(MailCards.find(in: Sample.mail(subject: "Delivery", text: "Delivery on 21 Dec. Order 48291. Call 5550134.")).parcels.isEmpty)
    }

    // MARK: Trips

    func testFlightWithDayTimeAndBooking() {
        let text = """
            Thank you for flying Hala Air.

            Booking reference: K7XQ2P
            Passenger: Sam Okafor

            Flight HA 482
            Honolulu (HNL) to Los Angeles (LAX)
            Departs 21 Dec 2026 at 2:35 PM, arrives 9:50 PM

            Total paid: USD 412.60
            """
        let cards = MailCards.find(in: Sample.mail(from: "Hala Air <bookings@halaair.example>", subject: "Your booking confirmation", text: text))
        var day = DateComponents()
        day.year = 2026
        day.month = 12
        day.day = 21
        day.hour = 14
        day.minute = 35
        XCTAssertEqual(cards.trips, [MailTrip(flight: "HA 482", when: day, booking: "K7XQ2P")])
        XCTAssertEqual(cards.receipts, [MailReceipt(total: Decimal(string: "412.60")!, currency: "USD", order: nil)])
    }

    func testTwoLegsShareTheBooking() {
        let text = "Confirmation code\nQ9ZT4M\n\nFlight: HA482 on December 21, 2026, 08:05\nFlight: B6 17 on Dec 28 at 16:40\n"
        let trips = MailCards.find(in: Sample.mail(subject: "Itinerary", text: text)).trips
        XCTAssertEqual(trips.map(\.flight), ["HA 482", "B6 17"])
        XCTAssertEqual(trips.map(\.booking), ["Q9ZT4M", "Q9ZT4M"])
        XCTAssertEqual(trips[0].when?.month, 12)
        XCTAssertEqual(trips[0].when?.hour, 8)
        XCTAssertEqual(trips[1].when?.day, 28)
        XCTAssertNil(trips[1].when?.year)
        XCTAssertEqual(trips[1].when?.hour, 16)
    }

    func testThingsThatLookLikeFlightCodesAreNotFlights() {
        let text = "Lunch was RM 45 at 12 PM. Meet at gate B6 17 minutes early. US 2026 sales grew. See page AB 12."
        XCTAssertTrue(MailCards.find(in: Sample.mail(subject: "Notes", text: text)).trips.isEmpty)
        XCTAssertTrue(MailCards.find(in: Sample.mail(subject: "Trip", text: "Booking reference: K7XQ2P\nHotel Seaview, 2 nights")).trips.isEmpty)
    }

    func testBookingCodeTraps() {
        let text = "BOOKING REFERENCE   STATUS\nFlight HA 482 on 2026-12-21\n"
        XCTAssertEqual(MailCards.find(in: Sample.mail(subject: "Trip", text: text)).trips, [
            MailTrip(flight: "HA 482", when: DateComponents(year: 2026, month: 12, day: 21), booking: nil),
        ])
    }

    // MARK: Receipts

    func testReceiptTotalIsNotTheSubtotal() {
        let html = """
            <h2>Receipt</h2><p>Order number: 112-4829133-0021</p>
            <table>
            <tr><td>Desk lamp</td><td>$39.00</td></tr>
            <tr><td>Subtotal</td><td>$39.00</td></tr>
            <tr><td>Shipping</td><td>$6.00</td></tr>
            <tr><td>Total tax</td><td>$3.12</td></tr>
            <tr><td><b>Order total</b></td><td><b>US$48.12</b></td></tr>
            <tr><td>Total savings</td><td>$5.00</td></tr>
            </table>
            """
        let cards = MailCards.find(in: Sample.mail(subject: "Your Fernhill Store receipt", html: html))
        XCTAssertEqual(cards.receipts, [MailReceipt(total: Decimal(string: "48.12")!, currency: "USD", order: "112-4829133-0021")])
    }

    func testPlainTotalLineUsesTheLastOne() {
        let text = "Invoice #INV-2026-0042\n\nDesign work   1.200,00 €\nTotal 1.200,00 €\nVAT 19% 228,00 €\nTotal 1.428,00 €\n"
        let cards = MailCards.find(in: Sample.mail(subject: "Invoice", text: text))
        XCTAssertEqual(cards.receipts, [MailReceipt(total: Decimal(1428), currency: "EUR", order: "INV-2026-0042")])
    }

    func testAmountOnTheLineUnderTheLabel() {
        let text = "Payment received\n\nAmount paid\nRM 1,299.00\n\nOrder ID: 48291\n"
        XCTAssertEqual(MailCards.find(in: Sample.mail(subject: "Resit", text: text)).receipts,
                       [MailReceipt(total: Decimal(1299), currency: "MYR", order: "48291")])
    }

    func testSharedSignsStayAsWritten() {
        XCTAssertEqual(MailCards.find(in: Sample.mail(subject: "Receipt", text: "Total: $45.00")).receipts.first?.currency, "$")
        XCTAssertEqual(MailCards.find(in: Sample.mail(subject: "Receipt", text: "Total: 45,00 SGD")).receipts.first?.currency, "SGD")
        XCTAssertEqual(MailCards.find(in: Sample.mail(subject: "Receipt", text: "Total: £1,045")).receipts.first?.total, Decimal(1045))
    }

    func testNoReceiptWithoutCurrencyOrReceiptWords() {
        XCTAssertTrue(MailCards.find(in: Sample.mail(subject: "Receipt", text: "Total: 45 items")).receipts.isEmpty)
        XCTAssertTrue(MailCards.find(in: Sample.mail(subject: "Scores", text: "Total: $45.00 raised at the bake sale")).receipts.isEmpty)
        XCTAssertTrue(MailCards.find(in: Sample.mail(subject: "Receipt", text: "Subtotal: $45.00\nTotal savings: $5.00")).receipts.isEmpty)
    }

    func testAmountReading() {
        XCTAssertEqual(MailCards.amount("1,299.00"), Decimal(1299))
        XCTAssertEqual(MailCards.amount("1.299,00"), Decimal(1299))
        XCTAssertEqual(MailCards.amount("1 299,50"), Decimal(string: "1299.5"))
        XCTAssertEqual(MailCards.amount("1,299"), Decimal(1299))
        XCTAssertEqual(MailCards.amount("12.5"), Decimal(string: "12.5"))
        XCTAssertEqual(MailCards.amount("45"), Decimal(45))
        XCTAssertNil(MailCards.amount(""))
        XCTAssertNil(MailCards.amount("."))
    }

    func testOrdinaryMailHasNoCards() {
        let facts = Sample.mail(from: "Dana Reyes <dana@fernhill.example>", subject: "Lunch on Friday?", text: "Are you free at 12:30? My treat.")
        XCTAssertTrue(MailCards.find(in: facts).isEmpty)
        for odd in ["", "\n", "Total", "Total:", "Flight", "Flight:", "Tracking number:", String(repeating: "Total $1 ", count: 3000)] {
            _ = MailCards.find(in: Sample.mail(subject: odd, text: odd, html: odd))
        }
    }
}
