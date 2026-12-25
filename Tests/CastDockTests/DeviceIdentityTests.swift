import Foundation
import Testing
@testable import CastDockCore

struct DeviceIdentityTests {
    @Test func normalizesNamesAndIdentifiers() {
        #expect(DeviceIdentityMatcher.normalizeIdentifier("0xAB:CD-EF") == "abcdef")
        #expect(DeviceIdentityMatcher.normalizeIdentifier("  ") == nil)
        #expect(DeviceIdentityMatcher.normalizeName("  Alex\u{2019}s   iPhone  ") == "alex's iphone")
    }

    @Test func matchesSamePhoneAcrossTransportsWithoutFalsePositives() {
        let airPlay = DeviceIdentity(name: "Alex\u{2019}s iPhone", identifier: "0xa4d1d2800b68")
        let sameUSBNamed = DeviceIdentity(name: "alex's iphone", identifier: "00008101-001A2B")
        // AirPlay uses a MAC-like ID while USB uses a UDID: name is the bridge.
        #expect(DeviceIdentityMatcher.matches(airPlay: airPlay, usb: sameUSBNamed))

        let sameIDDifferentName = DeviceIdentity(name: "Renamed Phone", identifier: "0xA4:D1:D2:80:0B:68")
        #expect(DeviceIdentityMatcher.matches(airPlay: airPlay, usb: sameIDDifferentName))

        let other = DeviceIdentity(name: "Bob's iPhone", identifier: "00008101-FFFFFF")
        #expect(!DeviceIdentityMatcher.matches(airPlay: airPlay, usb: other))

        #expect(!DeviceIdentityMatcher.matches(
            airPlay: DeviceIdentity(name: "iPhone", identifier: nil),
            usb: DeviceIdentity(name: "   ", identifier: nil)
        ))
    }

    @Test func detectorWarnsOnlyForMatchingActiveSessions() {
        let sessions = [
            AirPlayClientIdentity(slotID: 0, name: "Alex's iPhone", deviceID: "0xa4d1d2800b68"),
            AirPlayClientIdentity(slotID: 1, name: "Bob's iPhone", deviceID: "0xbbbb"),
        ]
        let usb = [
            DeviceIdentity(name: "Alex\u{2019}s iPhone", identifier: "00008101-001A2B"),
            DeviceIdentity(name: "Carol's iPad", identifier: "00008030-9999"),
        ]
        let warnings = SamePhoneWarningDetector.warnings(airPlaySessions: sessions, usbDevices: usb)
        #expect(warnings.count == 1)
        #expect(warnings.first?.slotID == 0)
        #expect(warnings.first?.airPlayName == "Alex's iPhone")
        #expect(warnings.first?.message.contains("Alex's iPhone") == true)
    }
}
