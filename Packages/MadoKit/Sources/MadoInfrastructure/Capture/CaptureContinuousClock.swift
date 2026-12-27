import Darwin
import Foundation

/// mach_continuous_time is shared by processes and counts sleep; its origin changes at reboot.
public enum CaptureContinuousClock {
    private static let scale: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom) / 1_000_000_000
    }()
    public static func seconds() -> TimeInterval { Double(mach_continuous_time()) * scale }
}
