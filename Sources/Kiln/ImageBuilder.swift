import SwiftUI
import AppKit

struct ImageBuildRequest {
    var project = ""
    var tag = "my-app:dev"
    var arch = "arm64"
    var custom = false
    var recipe = ""
    var inputs: [String] = []
    var archive = ""

    var script: String {
        custom ? recipe : #"docker buildx build --load --platform "$DOCKER_DEFAULT_PLATFORM" -t "$KILN_IMAGE" ."#
    }

    var arguments: [String] {
        ["image", "build", "--path", project, "--tag", tag, "--arch", arch]
            + inputs.flatMap { ["--input", $0] } + (archive.isEmpty ? [] : ["--oci", archive])
    }

    mutating func add(_ file: URL) throws {
        let prefix = URL(fileURLWithPath: project).standardizedFileURL.path + "/"
        guard file.standardizedFileURL.path.hasPrefix(prefix) else {
            throw ContainerIssue("Choose a file inside this project.")
        }
        let path = String(file.standardizedFileURL.path.dropFirst(prefix.count))
        if !inputs.contains(path) { inputs.append(path) }
    }
}

struct ImageBuilderSheet: View {
    @ObservedObject var desk: ContainerDesk
    @Environment(\.dismiss) private var dismiss
    @State private var request = ImageBuildRequest()
    @State private var reviewing = false
    @State private var working = false
    @State private var error: String?
    @State private var ready = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                Image(systemName: "shippingbox.fill").font(.title)
                    .foregroundStyle(.white).frame(width: 50, height: 50)
                    .background(LibraryTheme.berry.gradient, in: RoundedRectangle(cornerRadius: 14))
                VStack(alignment: .leading) {
                    Text("Build an image").font(.title2.bold())
                    Text("Run Buildx in a disposable Linux VM on this Mac.").foregroundStyle(.secondary)
                }
                Spacer()
            }
            if ready {
                Form {
                    Section("Source") {
                        HStack {
                            Text(request.project.isEmpty ? "Choose a trusted Git project" : request.project)
                                .lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button("Choose…") { chooseProject() }
                        }
                        TextField("Output tag", text: $request.tag)
                        Picker("Linux platform", selection: $request.arch) {
                            Text("ARM64 · Native").tag("arm64")
                            Text("AMD64 · Rosetta").tag("amd64")
                        }.pickerStyle(.segmented)
                    }
                    Section {
                        Picker("Build with", selection: $request.custom) {
                            Text("Dockerfile").tag(false)
                            Text("Bash recipe").tag(true)
                        }
                        if request.custom {
                            TextEditor(text: $request.recipe).font(.body.monospaced()).frame(height: 76)
                            Text("Build the output tag in the guest. Use $KILN_IMAGE to refer to it.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Section {
                        ForEach(request.inputs, id: \.self) { item in
                            HStack {
                                Text(item).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Button { request.inputs.removeAll { $0 == item } } label: {
                                    Image(systemName: "minus.circle")
                                }.accessibilityLabel("Remove \(item)")
                            }
                        }
                        Button("Add private files…", action: chooseInputs).disabled(request.project.isEmpty)
                    } header: {
                        Label("Private inputs", systemImage: "lock.fill")
                    } footer: {
                        Text("Kiln sends tracked files and only the ignored files you select. Recipes have network access and can include files in the image. Review COPY and RUN instructions.")
                    }
                    Section {
                        HStack {
                            Text(request.archive.isEmpty ? "Save in Kiln" : request.archive).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            if !request.archive.isEmpty { Button("Clear") { request.archive = "" } }
                            Button("Also export OCI…") {
                                let panel = NSSavePanel()
                                panel.nameFieldStringValue = "image.oci.tar"
                                if panel.runModal() == .OK, let url = panel.url { request.archive = url.path }
                            }
                        }
                    }
                }.formStyle(.grouped).frame(height: 480)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Label("Set up Docker Buildx", systemImage: "shippingbox.and.arrow.backward")
                        .font(.headline)
                    Text("Download Ubuntu and install Docker and Buildx in a new protected VM. Each build gets a clean clone with 4 CPUs and 8 GB of memory. Setup requires Tart, Node and qemu-img.")
                        .fixedSize(horizontal: false, vertical: true)
                }.padding().modifier(LibraryGlassSurface())
            }
            if let error { Text(error).foregroundStyle(.red).lineLimit(4).textSelection(.enabled) }
            HStack {
                if working { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                if ready {
                    Button("Review Build") { review() }
                        .disabled(request.project.isEmpty || request.script.isEmpty || request.tag.isEmpty)
                        .buttonStyle(LibraryPrimaryButtonStyle())
                } else {
                    Button("Create Golden Image") { launch(setup: true) }.buttonStyle(LibraryPrimaryButtonStyle())
                }
            }
        }
        .disabled(working).padding(22).frame(width: 570)
        .onAppear {
            ready = (try? GoldenVault(root: CloneInference.vmRoot, pcStorage: .standard)
                .load().image("Docker Buildx")) != nil
        }
        .alert("Build \(request.tag) for Linux \(request.arch)?", isPresented: $reviewing) {
            Button("Cancel", role: .cancel) {}
            Button("Build Image") { launch(setup: false) }
        } message: {
            Text("Run the reviewed \(request.custom ? "recipe" : "Dockerfile") from \(request.project) with \(request.inputs.count) private file(s) in a networked clone. The image stays on this Mac." + (request.archive.isEmpty ? "" : " Also export to \(request.archive)."))
        }
    }

    private func chooseProject() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        if panel.runModal() == .OK, let url = panel.url {
            request.project = url.resolvingSymlinksInPath().path
            request.inputs = []
            request.archive = ""
            error = nil
        }
    }

    private func chooseInputs() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: request.project)
        panel.allowsMultipleSelection = true
        panel.resolvesAliases = false
        if panel.runModal() == .OK {
            do { for file in panel.urls { try request.add(file) } }
            catch { self.error = error.localizedDescription }
        }
    }

    private func review() {
        working = true
        error = nil
        Task {
            defer { working = false }
            do {
                _ = try await CITool.invoke(request.arguments + ["--dry-run"], input: request.script, cli: true)
                reviewing = true
            } catch { self.error = error.localizedDescription }
        }
    }

    private func launch(setup: Bool) {
        let args = setup ? ["image", "setup-builder", "--yes"] : request.arguments
        let input = setup ? nil : request.script
        desk.buildMessage = setup ? "Preparing Docker Buildx…" : "Building \(request.tag) · See All Runs for progress"
        desk.building = true
        dismiss()
        Task {
            defer { desk.building = false }
            do {
                let data = try await CITool.invoke(args, input: input, cli: true)
                if setup {
                    desk.buildMessage = "Docker Buildx is ready. Choose Build Image to get started."
                } else {
                    struct Result: Decodable { let image: String }
                    let image = try JSONDecoder().decode(Result.self, from: data).image
                    desk.buildMessage = "Built \(image)"
                    desk.library()
                }
            } catch {
                desk.buildMessage = nil
                desk.error = error.localizedDescription
            }
        }
    }
}
