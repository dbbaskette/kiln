import SwiftUI

struct MacSlotIndicator: View {
    @EnvironmentObject private var store: LibraryStore
    var body: some View {
        let slots = store.macSlots
        HStack(spacing: 5) {
            Image(systemName: "desktopcomputer")
            Text("\(slots.count)/2").font(.callout.monospacedDigit().weight(.semibold))
            if !store.macQueue.isEmpty {
                Label("\(store.macQueue.count)", systemImage: "clock.fill").labelStyle(.titleAndIcon)
                    .font(.caption.bold()).foregroundStyle(LibraryTheme.berry)
            }
        }.foregroundStyle(slots.full ? LibraryTheme.berry : Color.primary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(slots.summary + ", \(store.macQueue.count) waiting")
        .help(slots.summary + " • Show Activity (⌘⇧A)")
    }
}

struct MacSlotPanel: View {
    @EnvironmentObject private var store: LibraryStore
    @State private var owners: [String:String] = [:]

    var body: some View {
        let slots = store.macSlots
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Label(slots.summary, systemImage: "desktopcomputer").font(.headline)
                Spacer()
                ForEach(0..<2, id: \.self) { number in
                    Capsule().fill(number < slots.count ? LibraryTheme.berry : Color.secondary.opacity(0.18))
                        .frame(width: 40, height: 7)
                }
            }
            ForEach(slots.names, id: \.self) { name in
                let label = owners[name] ?? name
                HStack(spacing: 10) {
                    Image(systemName: store.activeMac?.name == name ? "arrow.triangle.2.circlepath" : "circle.fill")
                        .foregroundStyle(LibraryTheme.violet).font(.caption2)
                    Text(label).fontWeight(.medium).lineLimit(1)
                    if label != name { Text(name).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                    Spacer()
                    if let current = store.activeMac, current.name == name {
                        Text(current.action).font(.caption)
                    }
                }.help(name)
            }
            if slots.systemCount > slots.names.count {
                Text("Other macOS guests detected outside this library · \(slots.systemCount - slots.names.count)")
                    .foregroundStyle(.secondary)
            }
            if !store.macQueue.isEmpty {
                Divider()
                Text("Waiting for a macOS slot").font(.subheadline.bold())
                ForEach(Array(store.macQueue.enumerated()), id: \.element.id) { index, job in
                    HStack {
                        Text("\(index+1)").font(.caption.monospacedDigit().bold())
                            .frame(width: 22, height: 22).background(.quaternary, in: Circle())
                        Text(job.label).lineLimit(1).truncationMode(.middle).help(job.label)
                        if job.retries > 0 { Text("Retry \(job.retries)").font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                        Button("Cancel") { store.cancelMac(job.id) }
                            .accessibilityLabel("Cancel \(job.label)")
                    }
                }
                Text("Starts automatically in order as space opens. Quitting Kiln clears waiting requests.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if slots.full {
                Text("New macOS installs and starts will queue automatically. Linux guests can still start.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .background(LinearGradient(colors: [LibraryTheme.violet.opacity(0.11), LibraryTheme.berry.opacity(0.06)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 17))
        .task(id: slots.names) {
            let names = slots.names
            let labels = await Task.detached(priority: .utility) {
                Dictionary(uniqueKeysWithValues: names.map { ($0, MacOccupancy.owner($0)) })
            }.value
            if !Task.isCancelled { owners = labels }
        }
    }
}

struct MacQueueStrip: View {
    @EnvironmentObject private var store: LibraryStore
    let first: MacRequest
    let open: () -> Void
    var body: some View {
        Button(action: open) {
            HStack(spacing: 10) {
                Image(systemName: "clock.badge.checkmark").foregroundStyle(LibraryTheme.violet)
                Text("Queued · \(first.label)").fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                if store.macQueue.count > 1 { Text("+\(store.macQueue.count - 1)") }
                Spacer()
                Text(store.macSlots.full ? "Starts when a macOS slot opens" : "Waiting for startup checks")
                    .font(.caption).foregroundStyle(.secondary)
                Label("Activity", systemImage: "chevron.right").labelStyle(.titleAndIcon)
                    .font(.callout.weight(.medium)).foregroundStyle(LibraryTheme.berry)
            }
            .padding(.vertical, 11).padding(.horizontal, 16)
            .background(.regularMaterial).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}
