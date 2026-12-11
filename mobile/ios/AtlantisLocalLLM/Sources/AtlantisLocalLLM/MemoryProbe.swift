import Darwin
import Foundation

/// The numbers iOS uses to decide whether to kill the process.
public enum MemoryProbe {
  /// `phys_footprint`, what Xcode's memory gauge and jetsam count.
  public static func footprintBytes() -> UInt64 {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
      }
    }
    return result == KERN_SUCCESS ? info.phys_footprint : 0
  }

  /// How much more this process may use before iOS kills it (0 on macOS).
  public static func availableBytes() -> UInt64 {
    #if os(iOS)
    return UInt64(os_proc_available_memory())
    #else
    return 0
    #endif
  }

  public static func megabytes(_ bytes: UInt64) -> String {
    String(format: "%.0f MB", Double(bytes) / 1_048_576)
  }
}
