import Foundation
import Testing
@testable import CastDockCore

struct AirPlaySlotConfigurationTests {
    @Test func defaultsAreUniquePerSlot() {
        let slots = AirPlaySlotConfiguration.defaults(count: 6)
        #expect(slots.count == 6)
        #expect(Set(slots.map(\.serviceName)).count == 6)
        #expect(Set(slots.map(\.portBase)).count == 6)
        #expect(Set(slots.map(\.deviceMAC)).count == 6)

        for (index, slot) in slots.enumerated() {
            #expect(slot.id == index)
            #expect(slot.serviceName == "CastDock \(index + 1)")
            #expect(slot.portBase == UInt16(8200 + index * 30))
            #expect(slot.deviceMAC == String(format: "02:4D:44:55:58:%02X", index + 1))
            #expect(slot.maxWidth == 1920)
            #expect(slot.maxHeight == 1080)
            #expect(slot.maxFPS == 60)
        }
    }

    @Test func defaultsClampToSupportedRange() {
        #expect(AirPlaySlotConfiguration.defaults(count: 0).count == 1)
        #expect(AirPlaySlotConfiguration.defaults(count: 1).count == 1)
        #expect(AirPlaySlotConfiguration.defaults(count: 99).count == AirPlaySlotConfiguration.maxSlots)
    }

    @Test func uxplayArgumentsCarryUniqueIdentityAndBridgeSocket() {
        let slot = AirPlaySlotConfiguration(id: 2)
        let args = slot.uxplayArguments(bridgeSocketPath: "/tmp/slot-2.sock")
        #expect(args.contains("-n"))
        #expect(args.contains(slot.serviceName))
        #expect(args.contains("-nh"))
        #expect(args.contains("-m"))
        #expect(args.contains(slot.deviceMAC))
        #expect(args.contains("-p"))
        #expect(args.contains("\(slot.portBase)"))
        #expect(args.contains("-s"))
        #expect(args.contains("1920x1080@60"))
        #expect(args.contains("-vs"))
        #expect(args.contains("-as"))
        #expect(args.filter { $0 == "fakesink" }.count == 2)
        #expect(args.contains("-bridge-socket"))
        #expect(args.last == "/tmp/slot-2.sock")
    }
}

@MainActor
struct AirPlaySlotManagerTests {
    @Test func addRemoveSlotsKeepsAtLeastOneAndAtMostSix() {
        let manager = AirPlaySlotManager(
            initialSlotCount: 1,
            helperURL: nil,
            socketDirectory: URL(fileURLWithPath: "/tmp/castdock-tests")
        )
        #expect(manager.slots.count == 1)
        #expect(!manager.canRemoveSlot)
        #expect(manager.canAddSlot)

        for _ in 0 ..< 10 { manager.addSlot() }
        #expect(manager.slots.count == AirPlaySlotConfiguration.maxSlots)
        #expect(!manager.canAddSlot)

        for _ in 0 ..< 10 { manager.removeLastSlot() }
        #expect(manager.slots.count == 1)
        #expect(!manager.canRemoveSlot)
    }

    @Test func startWithoutHelperReportsEngineUnavailableWithoutCrash() {
        let manager = AirPlaySlotManager(
            initialSlotCount: 1,
            helperURL: nil,
            socketDirectory: URL(fileURLWithPath: "/tmp/castdock-tests")
        )
        manager.startSlot(id: 0)
        #expect(manager.slot(id: 0)?.phase == .failed)
        #expect(manager.lastError?.contains("UxPlay helper") == true)
    }
}
