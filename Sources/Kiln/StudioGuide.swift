import SwiftUI

typealias StudioDestination = StudioArea
extension StudioArea {
    var key: KeyEquivalent { KeyEquivalent(shortcut) }
}

// The checked-in manual doubles as offline help. Each section has a short purpose,
// numbered instructions and a way to tell whether the task worked.
struct GuideTopic: Identifiable {
    let area: String
    let title: String
    let purpose: String
    let steps: [String]
    let check: String
    let tool: StudioTool?
    var id: String { tool?.id ?? title }
    var destination: String? {
        switch title {
        case "Activity": return "activity"
        case "VM settings and sharing": return "vms"
        case "Terminal and automation": return "runs"
        default: return tool?.id
        }
    }
    func matches(_ query: String) -> Bool {
        ([area, title, purpose, check, tool?.terms ?? ""] + steps)
            .joined(separator: " ").containsSearchTerms(query)
    }
    static let manual = URL(string: "https://github.com/dbbaskette/kiln/blob/main/docs/getting-started.md")!
    static let bundled: [GuideTopic] = {
        if let url = Bundle.main.url(forResource: "getting-started", withExtension: "md"),
           let source = try? String(contentsOf: url, encoding: .utf8) { return parse(source) }
        #if DEBUG
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        if let source = try? String(contentsOf: root.appendingPathComponent("docs/getting-started.md"),
                                    encoding: .utf8) { return parse(source) }
        #endif
        return []
    }()

    static func parse(_ source: String) -> [Self] {
        var result: [Self] = []
        var area = "", title = "", purpose = ""
        var steps: [String] = []
        for line in source.components(separatedBy: .newlines) where !line.isEmpty {
            if line.hasPrefix("## ") { area = String(line.dropFirst(3)) }
            else if line.hasPrefix("### ") {
                title = String(line.dropFirst(4))
                purpose = ""
                steps = []
            } else if !title.isEmpty {
                if line.hasPrefix("**Check** ") {
                    let tool = StudioTool.all.first { $0.title == title && $0.area.rawValue == area }
                    result.append(Self(area: area, title: title, purpose: purpose, steps: steps,
                                       check: String(line.dropFirst("**Check** ".count)), tool: tool))
                    title = ""
                } else if let marker = line.firstIndex(of: "."), Int(line[..<marker]) == steps.count + 1 {
                    steps.append(String(line[line.index(after: marker)...]).trimmingCharacters(in: .whitespaces))
                } else if purpose.isEmpty { purpose = line }
            }
        }
        return result
    }
}

struct StudioGuide: View {
    let resources: LibraryResources
    let navigate: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selection: String
    @State private var search = ""
    @FocusState private var focused: Bool

    init(resources: LibraryResources, initial: String = "Choose a first task", navigate: @escaping (String) -> Void) {
        self.resources = resources
        self.navigate = navigate
        _selection = State(initialValue: initial)
    }

    var body: some View {
        let matches = GuideTopic.bundled.filter { $0.matches(search) }
        let active = matches.first { $0.id == selection } ?? matches.first
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                KilnMark(size: 38, artwork: resources.brandMark)
                Text("Kiln Guide").font(.system(.title2, design: .rounded).bold())
                Spacer()
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Find a task, tool or shortcut", text: $search)
                        .textFieldStyle(.plain).focused($focused)
                    if !search.isEmpty {
                        Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).accessibilityLabel("Clear guide search")
                    }
                }.padding(8).frame(width: 265)
                    .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 9))
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(16)
            Divider()
            HStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(["First steps"] + StudioArea.allCases.map(\.rawValue), id: \.self) { area in
                                let topics = matches.filter { $0.area == area }
                                if !topics.isEmpty {
                                    Text(area).font(.callout.bold()).foregroundStyle(.secondary)
                                        .padding(.leading, 10).padding(.top, 12).padding(.bottom, 3)
                                    ForEach(topics) { topic in
                                        let selected = active?.id == topic.id
                                        Button { selection = topic.id } label: {
                                            HStack(spacing: 9) {
                                                Image(systemName: topic.tool?.icon ?? "book")
                                                    .frame(width: 18).foregroundStyle(selected ? LibraryTheme.berry : Color.secondary)
                                                Text(topic.title).multilineTextAlignment(.leading)
                                            }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
                                                .contentShape(Rectangle())
                                                .background(selected ? LibraryTheme.berry.opacity(0.13) : Color.clear,
                                                            in: RoundedRectangle(cornerRadius: 9))
                                        }.id(topic.id).buttonStyle(.plain)
                                            .accessibilityAddTraits(selected ? .isSelected : [])
                                    }
                                }
                            }
                        }.padding(.horizontal, 10).padding(.bottom, 12)
                    }
                    .onAppear { proxy.scrollTo(selection, anchor: .center) }
                    .onChange(of: search) { _ in
                        let exact = matches.first { $0.title.localizedCaseInsensitiveCompare(search) == .orderedSame }
                        if let match = exact ?? active {
                            if exact != nil { selection = match.id }
                            proxy.scrollTo(match.id, anchor: .center)
                        }
                    }
                }.frame(width: 217).background(Color.primary.opacity(0.03))
                Divider()
                if let topic = active {
                    article(topic).id(topic.id)
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "book.closed").font(.largeTitle).foregroundStyle(.secondary)
                        Text(GuideTopic.bundled.isEmpty ? "Offline guide unavailable" : "No matching topics").font(.headline)
                        if !search.isEmpty { Button("Show all topics") { search = "" } }
                        Link("Open the online guide", destination: GuideTopic.manual)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            Divider()
            HStack {
                Text(resources.version).foregroundStyle(.secondary)
                Spacer()
                Text("⌘K  Find a tool").foregroundStyle(.secondary)
                Link("Getting started online", destination: GuideTopic.manual)
            }.font(.callout).padding(.horizontal, 18).padding(.vertical, 12)
        }.frame(width: 808, height: 552).onAppear { focused = true }
    }

    private func formatted(_ text: String) -> Text {
        Text((try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text))
    }

    private func article(_ topic: GuideTopic) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(topic.title).font(.system(.title, design: .rounded).bold())
                Spacer()
                if let area = topic.tool?.area {
                    Text(area.rawValue + "  ⌃⌘" + String(area.shortcut)).help("Open " + area.rawValue)
                        .foregroundStyle(.secondary).accessibilityLabel("Area shortcut, Control Command " + String(area.shortcut))
                }
            }.padding(.horizontal, 23).padding(.top, 19)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    formatted(topic.purpose).font(.system(size: 15, weight: .medium))
                    ForEach(Array(topic.steps.enumerated()), id: \.offset) { index, step in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text("\(index + 1).").bold().foregroundStyle(LibraryTheme.berry).frame(width: 18)
                            formatted(step).lineSpacing(2)
                        }
                    }
                    Divider()
                    Label("What to check", systemImage: "checkmark.circle").font(.headline)
                    formatted(topic.check).lineSpacing(2)
                }.textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 23).padding(.vertical, 15)
            }
            if let route = topic.destination {
                Divider()
                HStack {
                    Text("Opens the tool without starting a job.").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        navigate(route)
                    } label: {
                        Label("Open " + (StudioTool.find(route)?.title ?? topic.title), systemImage: "arrow.right")
                    }.buttonStyle(CIActionStyle())
                }.padding(.horizontal, 22).padding(.vertical, 12)
            }
        }
    }
}
