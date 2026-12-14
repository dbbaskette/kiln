import Darwin
import SwiftUI

enum StudioMemory {
    static var footprintMiB: Int? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return Int(info.phys_footprint / 1_048_576)
    }

    static func budget(_ options: StudioLimits, total: Int, battery: Bool) -> Int {
        let ceiling = max(0, min(options.memory == 0 ? total : options.memory, total - options.reserve))
        return options.battery && battery ? ceiling / 2 : ceiling
    }
}

struct MemoryPanel: View {
    let overview: ProjectOverview
    let allocated: Int
    let preview: Bool
    private var limit: Int { StudioMemory.budget(overview.options, total: overview.total, battery: overview.battery) }
    private func stat(_ title: String, _ value: Int?, _ icon: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: icon).font(.callout).foregroundStyle(.white.opacity(0.82))
            Text(value.map { "\($0.formatted()) MiB" } ?? "—").font(
                .system(size: 22, weight: .semibold, design: .rounded)
            )
            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                TimelineView(.periodic(from: .now, by: 5)) { _ in
                    stat("Kiln app", preview ? 118 : StudioMemory.footprintMiB, "macwindow")
                }
                stat("Jobs reserved", allocated, "cube")
                stat("Guest limit", limit, "memorychip")
            }
            ProgressView(value: Double(min(allocated, limit)), total: Double(max(1, limit)))
                .tint(limit <= allocated ? .orange : .mint)
            Text(
                "App footprint excludes helpers and guests. Reservations cover Linux checks, development environments and stacks. The limit previews your settings."
            ).font(.callout)
                .foregroundStyle(.white.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
        }.padding(18).foregroundStyle(.white)
            .background(
                LinearGradient(
                    colors: [Color(red: 0.08, green: 0.095, blue: 0.21), Color(red: 0.16, green: 0.24, blue: 0.39)],
                    startPoint: .leading, endPoint: .trailing), in: RoundedRectangle(cornerRadius: 18))
    }
}
