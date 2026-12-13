import Foundation

/// Validation shared by the hardware form and the command it submits.
struct VMHardwareInput {
    let cpu: String
    let memory: String
    let display: String

    var validationMessage: String? {
        guard let cores = Int(cpu), cores > 0 else { return "Enter a positive whole number of processors." }
        guard let megabytes = Int(memory), megabytes > 0 else { return "Enter a positive amount of memory in MB." }
        guard display.range(of: #"^[1-9]\d*x[1-9]\d*(pt|px)?$"#, options: .regularExpression) != nil else {
            return "Enter a display size such as 1920x1080."
        }
        return nil
    }

    func arguments(for name: String) -> [String]? {
        guard validationMessage == nil, let cores = Int(cpu), let megabytes = Int(memory) else { return nil }
        return ["set", name, "--cpu", "\(cores)", "--memory", "\(megabytes)", "--display", display]
    }
}
