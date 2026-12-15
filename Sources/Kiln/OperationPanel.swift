import SwiftUI
import UserNotifications

struct OperationPanel: View {
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.dismiss) private var dismiss

    @AppStorage(JobNotice.preference) private var notify = false
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Activity").font(.title2.weight(.semibold))
                Spacer()
                Toggle("Notify when away", isOn: Binding(
                    get: { notify },
                    set: { enabled in if enabled { JobNotice.enable() } else { notify = false } }
                )).toggleStyle(.switch).controlSize(.small)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    MacSlotPanel()
                    UbuntuDownloadStatus(downloads: store.ubuntuDownloads)
                    if let operation = store.operation {
                        HStack(spacing: 10) {
                            if operation.finishedAt == nil { ProgressView().controlSize(.small) }
                            if let task = store.quickTask { Button("Cancel install") { task.cancel() }.disabled(task.isCancelled) }
                            else { Image(systemName: operation.succeeded == true ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundStyle(operation.succeeded == true ? .green : .red) }
                            VStack(alignment: .leading, spacing: 3) {
                                Text(operation.title).fontWeight(.semibold)
                                Text(operation.stage).font(.subheadline).foregroundStyle(.secondary)
                            }
                            Spacer()
                            TimelineView(.periodic(from: .now, by: 1)) { context in
                                let elapsed = max(0, Int((operation.finishedAt ?? context.date).timeIntervalSince(operation.startedAt)))
                                Text(String(format: "%d:%02d elapsed", elapsed / 60, elapsed % 60))
                                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                        if operation.finishedAt == nil {
                            if let progress = operation.progress {
                                ProgressView(value: progress) {
                                    Text(operation.progressSummary ?? "Transfer progress")
                                }
                            } else {
                                Text("Working in the background…").font(.caption).foregroundStyle(.secondary)
                            }
                        } else if operation.succeeded == false, operation.retryArguments != nil {
                            Button("Retry command") { store.retryOperation() }
                                .disabled(store.isBusy)
                        }
                        if operation.finishedAt == nil && operation.title == "Create stacked clone"
                            && operation.stage != "Creating stacked clone…" {
                            Button(store.stopAfterCurrentCloneStep ? "Stopping after this step…" : "Stop after current step") {
                                store.stopAfterCurrentCloneStep = true
                            }.disabled(store.stopAfterCurrentCloneStep)
                        }
                        if !operation.detail.isEmpty {
                            ScrollView {
                                Text(operation.detail)
                                    .font(.system(.caption, design: .monospaced))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(height: 150)
                            .padding(10)
                            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                    if let key = store.completedVM, let vm = store.machines.first(where:{ $0.key == key }) {
                        Button("Show \(vm.Name) in Library") { dismiss(); store.revealName = key }.buttonStyle(LibraryPrimaryButtonStyle())
                    }
                    Divider()
                    Text("Recent activity").font(.headline)
                    if store.activity.isEmpty {
                        Text("No commands yet.").foregroundStyle(.secondary)
                        Spacer()
                    } else {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            ForEach(store.activity.prefix(20)) { entry in
                                HStack(alignment: .top) {
                                    Image(systemName: entry.status == 0 ? "checkmark.circle" : "xmark.circle")
                                        .foregroundStyle(entry.status == 0 ? .green : .red)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(entry.label)
                                            .font(.system(.caption, design: .monospaced))
                                            .textSelection(.enabled)
                                        if entry.status != 0 || entry.storage {
                                            Text(entry.output).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                                        }
                                    }
                                    Spacer()
                                    Text(entry.date, style: .time).font(.caption2).foregroundStyle(.tertiary)
                                }
                            }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(24)
        .frame(width: 700, height: 520)
    }
}
