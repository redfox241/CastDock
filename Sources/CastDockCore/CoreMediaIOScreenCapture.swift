import CoreMediaIO
import Foundation

/// Opts the process into CoreMediaIO's USB screen-capture devices so a
/// USB-connected, unlocked and trusted iPhone appears in AVFoundation as an
/// external muxed `AVCaptureDevice` (the same source QuickTime Player lists
/// under "New Movie Recording → Camera").
///
/// CoreMediaIO publishes screen-capture devices on the main run loop, so this
/// property must be set on the main thread before discovering `.external` +
/// `.muxed` devices. Mirrors the same gate used by QuickTime / MirDock: the
/// call is cheap after the first time and is reasserted before each refresh.
public enum CoreMediaIOScreenCapture {
    @discardableResult
    public static func enable() -> OSStatus {
        if Thread.isMainThread {
            return setAllowScreenCaptureDevices()
        }
        return DispatchQueue.main.sync {
            setAllowScreenCaptureDevices()
        }
    }

    private static func setAllowScreenCaptureDevices() -> OSStatus {
        var address = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyAllowScreenCaptureDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
        var allow: UInt32 = 1
        return CMIOObjectSetPropertyData(
            CMIOObjectID(kCMIOObjectSystemObject),
            &address,
            0,
            nil,
            UInt32(MemoryLayout<UInt32>.size),
            &allow
        )
    }
}
