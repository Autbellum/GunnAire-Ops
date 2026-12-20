//
//  JobDriveCardPolicyTests.swift
//  GunnAire OpsTests
//
//  The drive card (Live Activity shown on the Lock Screen and, on iOS 26, the
//  CarPlay Dashboard) carries only the customer, a one-line address and the
//  technician's arrival estimate, and ends once the job is no longer en route.
//

import Foundation
import Testing
@testable import GunnAire_Ops

struct JobDriveCardPolicyTests {
    private let arrival = Date(timeIntervalSince1970: 1_797_780_000)

    @Test func prefersTheJobSiteAddressOverTheCustomerAddress() {
        let content = JobDriveCardPolicy.content(
            customerName: "Pat Rivera",
            siteAddress: "12 Oak St\nPfafftown, NC 27040",
            customerAddress: "PO Box 9\nWinston-Salem, NC",
            expectedArrival: arrival
        )
        #expect(content.customerName == "Pat Rivera")
        #expect(content.destinationLine == "12 Oak St, Pfafftown, NC 27040")
        #expect(content.expectedArrival == arrival)
    }

    @Test func fallsBackToTheCustomerAddressWhenTheSiteAddressIsBlank() {
        let content = JobDriveCardPolicy.content(
            customerName: "Pat Rivera",
            siteAddress: " \n  ",
            customerAddress: "  44 Elm Rd  ",
            expectedArrival: arrival
        )
        #expect(content.destinationLine == "44 Elm Rd")
    }

    @Test func showsNoAddressLineWhenNeitherAddressExists() {
        let content = JobDriveCardPolicy.content(
            customerName: "Customer syncing",
            siteAddress: nil,
            customerAddress: nil,
            expectedArrival: arrival
        )
        #expect(content.destinationLine == nil)
    }

    @Test func expectedArrivalComesFromTheTechniciansEstimate() {
        let markedAt = Date(timeIntervalSince1970: 1_797_778_200)
        #expect(EnRouteArrivalEstimate.thirty.expectedArrival(from: markedAt) == markedAt.addingTimeInterval(1_800))
    }

    @Test func cardGoesStaleTwoHoursAfterTheEstimatedArrival() {
        #expect(JobDriveCardPolicy.staleDate(expectedArrival: arrival) == arrival.addingTimeInterval(7_200))
    }

    @Test(arguments: [
        (true, true, true),
        (true, false, false),
        (false, true, false),
        (false, false, false),
    ])
    func cardStaysOnlyWhileTheJobExistsAndIsEnRoute(jobExists: Bool, enRoute: Bool, keeps: Bool) {
        #expect(JobDriveCardPolicy.keepsCard(jobExists: jobExists, jobIsEnRoute: enRoute) == keeps)
    }

    @Test func cardContentRoundTripsThroughCoding() throws {
        let content = JobDriveCardContent(customerName: "Pat Rivera", destinationLine: "12 Oak St", expectedArrival: arrival)
        let decoded = try JSONDecoder().decode(JobDriveCardContent.self, from: JSONEncoder().encode(content))
        #expect(decoded == content)
    }
}
