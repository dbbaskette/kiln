"""Edit only the named records in a Kubernetes configuration. No plugins run here."""

import copy
import hashlib
import json
import os
from pathlib import Path
import stat
import subprocess as sp
import tempfile
import kiln_ci as ci

# Psych ships with macOS. Use its syntax tree to splice block YAML without
# serializing unrelated credentials, paths, comments or unknown extensions.
PARSE = r"""
require 'psych'
require 'json'
source = STDIN.read
docs = Psych.parse_stream(source).children
raise if docs.length != 1
root = docs.first.root
raise unless root.mapping?
def validate(node)
  if node.mapping?
    keys = node.children.each_slice(2).map { |k,v| k.value }
    raise unless keys.uniq == keys
  end
  (node.children || []).each { |n| validate(n) }
end
validate(root)
data = Psych.safe_load(source)
lines = source.lines
ranges = {}
root.children.each_slice(2) do |key,value|
  next unless %w[clusters users contexts current-context].include?(key.value)
  raise if key.start_column != 0
  if value.sequence? && !value.children.empty?
    raise unless value.style == Psych::Nodes::Sequence::BLOCK
    ranges[key.value] = value.children.map do |item|
      raise unless item.mapping?
      first = item.start_line
      first -= 1 if first > 0 && lines[first-1].strip == '-'
      raise unless lines[first].match?(/^\s*-\s/)
      last = item.end_line
      last += 1 if item.end_column > 0 && lines[last] && !lines[last][0...item.end_column].strip.empty?
      [first,last]
    end
  else
    raise unless key.start_line == value.end_line
    ranges[key.value] = [value.start_column,value.end_column]
  end
end
puts JSON.generate([data,ranges])
"""

KEYS = ("clusters", "users", "contexts")
EMPTY = b"apiVersion: v1\nkind: Config\nclusters: []\nusers: []\ncontexts: []\n"
INVALID = "Unsupported kubeconfig. Choose a standard Kubernetes YAML or JSON file."
CHANGED = "The kubeconfig changed. Refresh before continuing."


def unique(pairs):
    d = dict(pairs)
    ci.check(len(d) == len(pairs), INVALID)
    return d


def parse(raw):
    try:
        return _parse(raw)
    except (ValueError, TypeError, UnicodeError, RecursionError, sp.TimeoutExpired):
        raise ci.Issue(INVALID) from None


def _parse(raw):
    if raw.lstrip().startswith(b"{"):
        data = json.loads(raw, object_pairs_hook=unique)
        ranges = None
    else:
        result = sp.run(
            ["/usr/bin/ruby", "--disable-gems", "-e", PARSE],
            input=raw,
            capture_output=True,
            timeout=8,
            env={"PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"},
        )
        ci.check(result.returncode == 0, INVALID)
        data, ranges = json.loads(result.stdout)
    ci.check(
        isinstance(data, dict)
        and data.get("kind", "Config") == "Config"
        and (data.get("kind") == "Config" or all(key in data for key in KEYS))
        and data.get("apiVersion", "v1") == "v1"
        and isinstance(data.get("current-context") or "", str),
        INVALID,
    )
    for key in KEYS:
        items = data.get(key)
        if items is None:
            continue
        ci.check(
            isinstance(items, list)
            and all(
                isinstance(row, dict)
                and isinstance(row.get("name"), str)
                and isinstance(row.get(key[:-1]), dict)
                for row in items
            )
            and len({row["name"] for row in items}) == len(items),
            INVALID,
        )
    return data, ranges


def encode(raw, data, ranges, updated):
    if ranges is None:
        return (json.dumps(updated, ensure_ascii=False, indent=2) + "\n").encode()
    lines = raw.decode().splitlines(keepends=True)
    edits = []
    for key in (*KEYS, "current-context"):
        if data.get(key) == updated.get(key):
            continue
        val = updated[key]
        if key not in ranges:
            anchor = next(
                (i for i, line in enumerate(lines) if line.strip() == "..."), len(lines)
            )
            edits.append(
                (
                    anchor,
                    anchor,
                    [key + ": " + json.dumps(val) + "\n"]
                    if key == "current-context"
                    else [key + ":\n"] + ["- " + json.dumps(row) + "\n" for row in val],
                )
            )
            continue
        if key == "current-context" or not data.get(key):
            i = next(i for i, line in enumerate(lines) if line.startswith(key + ":"))
            a, b = ranges[key]
            if key == "current-context":
                lines[i] = lines[i][:a].rstrip() + " " + json.dumps(val) + lines[i][b:]
            else:
                lines[i] = lines[i][:a].rstrip() + lines[i][b:]
                edits.append(
                    (i + 1, i + 1, ["- " + json.dumps(row) + "\n" for row in val])
                )
            continue
        byname = {row["name"]: row for row in val}
        for old, (first, end) in zip(data[key], ranges[key]):
            new = byname.pop(old["name"], None)
            if new == old:
                continue
            indent = lines[first].split("-", 1)[0]
            # Leave comments between Kubernetes entries alone.
            keep = [
                line
                for line in lines[first:end]
                if line.lstrip().startswith("#") or not line.strip()
            ]
            edits.append(
                (
                    first,
                    end,
                    ([indent + "- " + json.dumps(new) + "\n"] if new else []) + keep,
                )
            )
        if byname:
            first, end = ranges[key][-1]
            indent = lines[first].split("-", 1)[0]
            edits.append(
                (
                    end,
                    end,
                    [indent + "- " + json.dumps(row) + "\n" for row in byname.values()],
                )
            )
        if not val:
            i = next(i for i, line in enumerate(lines) if line.startswith(key + ":"))
            lines[i] = lines[i].replace(key + ":", key + ": []", 1)
    for a, b, replacement in sorted(edits, key=lambda x: x[0], reverse=True):
        lines[a:b] = replacement
    return "".join(lines).encode()


def read(path):
    ci.check(
        path.is_absolute()
        and path.parent.resolve() == path.parent
        and not path.is_symlink(),
        "Select a local kubeconfig without symlinks.",
    )
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except FileNotFoundError:
        return b""
    with os.fdopen(fd, "rb") as f:
        st = os.fstat(fd)
        ci.check(
            stat.S_ISREG(st.st_mode)
            and st.st_uid == os.getuid()
            and st.st_nlink == 1
            and not st.st_mode & 0o022
            and st.st_size <= 8 * 1024**2,
            "Check kubeconfig ownership, permissions and size.",
        )
        return f.read()


def atomic(path, content, original):
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    ci.check(
        path.parent.stat().st_uid == os.getuid()
        and not path.parent.stat().st_mode & 0o022,
        "Use a private kubeconfig directory.",
    )
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as f:
        temp = Path(f.name)
        try:
            if original:
                os.fchmod(f.fileno(), stat.S_IMODE(path.stat().st_mode) & 0o644)
            f.write(content)
            f.flush()
            os.fsync(f.fileno())
            ci.check(read(path) == original, CHANGED)
            if original:
                backup = path.with_name("." + path.name + ".kiln-backup")
                with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as save:
                    save.write(original)
                os.replace(save.name, backup)
            ci.check(read(path) == original, CHANGED)
            os.replace(temp, path)
        finally:
            temp.unlink(missing_ok=True)


class Config:
    def __init__(self, path):
        self.path = Path(path)
        self.raw = read(self.path)
        self.source = self.raw or EMPTY
        if not self.source.endswith(b"\n"):
            self.source += b"\n"
        self.data, self.ranges = parse(self.source)
        self.next = copy.deepcopy(self.data)
        self.version = hashlib.sha256(self.raw).hexdigest()
        self.current = self.data.get("current-context") or ""

    def entries(self, name):
        return {
            key: row
            for key in KEYS
            for row in self.data.get(key) or []
            if row["name"] == name
        }

    def change(self, name, records):
        for key in KEYS:
            rows = self.next.get(key) or []
            index = next(
                (i for i, row in enumerate(rows) if row["name"] == name), len(rows)
            )
            rows[index : index + 1] = [records[key]] if records else []
            self.next[key] = rows

    def commit(self):
        if self.data == self.next:
            return
        output = encode(self.source, self.data, self.ranges, self.next)
        ci.check(
            parse(output)[0] == self.next,
            "Cannot safely edit this kubeconfig. Choose another file.",
        )
        atomic(self.path, output, self.raw)
        ci.check(read(self.path) == output, CHANGED)
        self.version = hashlib.sha256(output).hexdigest()
        self.current = self.next.get("current-context") or ""
