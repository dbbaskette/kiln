import Foundation

enum GuestTransfer {
    // Keep names in argv. The guest shell only evaluates this fixed script.
    static let receiver = #"""
    set -eu
    umask 077
    dir="$HOME/Tart Inbox"
    mkdir -p "$dir"
    dest="$dir/$1"
    if [ -e "$dest" ] || [ -L "$dest" ]; then
        echo "A file with this name already exists in guest Tart Inbox." >&2
        exit 1
    fi
    tmp=$(mktemp "$dir/.tart-transfer.XXXXXXXX")
    trap 'rm -f "$tmp"' EXIT
    if [ "$2" -gt 0 ]; then head -c "$2" > "$tmp"; fi
    if [ "$(wc -c < "$tmp")" -ne "$2" ]; then
        echo "Incomplete transfer. The partial file was discarded." >&2
        exit 1
    fi
    ln "$tmp" "$dest"
    printf 'Saved to %s\n' "$dest"
    """#

    static func regular(_ url: URL) -> Bool {
        var info = stat()
        return url.isFileURL && lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
    }

    static func send(_ url: URL, to vm: String) -> CommandResult {
        let name = url.lastPathComponent
        let summary = ["exec", vm, "Send file", name]
        do {
            let attributes = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard attributes.isRegularFile == true, attributes.isSymbolicLink != true,
                  !name.isEmpty, !vm.hasPrefix("-") else {
                return CommandResult(arguments: summary, output: "Choose one regular file.", status: -1)
            }
            let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { throw PCError("Cannot read this file.") }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw PCError("Choose regular files.") }
            defer { try? file.close() }
            let size = try file.seekToEnd()
            try file.seek(toOffset: 0)
            let result = TartProcess.run(["exec", "-i", vm, "/bin/sh", "-c", receiver, "receive", name, String(size)],
                                         inputFile: file, timeout: 120)
            return CommandResult(arguments: summary, output: result.output, status: result.status)
        } catch {
            return CommandResult(arguments: summary, output: error.localizedDescription, status: -1)
        }
    }
}
