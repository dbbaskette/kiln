# Discover in Kiln 2.2

Try a small project first. Open **Stacks → Development Kits**, choose **Analyze project**, select a folder and choose **Web server**. Leave access off. Click **Review recipe**, save it, then check the port and memory estimate in Stacks. Starting the kit runs nginx with a dynamic Mac port. Your project files stay on the Mac. Stop the stack when finished.

Use **⌘K** anywhere in Kiln to find the tools below. Catalog requests happen as you browse. No background service is needed to keep the catalog open.

## Choose a VM

**VMs → Discover VMs** offers two ways to start.

- Install macOS using the latest compatible restore image or a local IPSW from [Apple](https://developer.apple.com/download/). For Linux, choose [Ubuntu Desktop](https://ubuntu.com/download/desktop) for a GUI or [Ubuntu Server](https://ubuntu.com/download/server/arm) for a command line.
- Clone a prepared [Tart image](https://tart.run/quick-start/). Choose Golden Gate (macOS 27), Tahoe, Sequoia or Sonoma in the Cirrus Labs picker, then select a base, vanilla or Xcode image. The picker also includes Ubuntu, Debian, and a custom OCI reference. Review the tag. Use the default Clone or open Advanced to request a Linked Clone from a supported standalone macOS image. A tag can change over time. Pin a digest when reproducibility matters.

Prepared images may have well-known login credentials. Change those before sharing access or signing into services.

### Download an Ubuntu installer

Choose **Download** on either Canonical card for the latest stable ARM64 ISO. To get the direct URL, right-click the button and choose **Copy ISO Download Link**. **Configure…** or **New VM → Install Linux** also offers the latest LTS when it differs. **Download & use** saves the ISO in ~/Downloads, checks Canonical’s SHA-256 checksum and selects the file for the new VM. **Verify & use** checks an existing copy without downloading it again. A failed check leaves existing files untouched.

Open **Activity** (⌘⇧A) to follow or cancel a transfer after closing setup. Keep Kiln open while downloading. **Choose ISO…** opens Downloads for other distributions, offline use or an older version. Finish the guest installation before ejecting the ISO.

### Build my Mac

Start with a **clean, stopped local Mac** with a logged-in Tart Guest Agent. Anything already on that disk can be copied to the new base, including accounts. Use a dedicated base without personal credentials. Start with an Xcode image if you need it.

1. Choose **Build my Mac**, name the new base and set CPU and memory.
2. Select the tools you need. Installation uses Homebrew inside the clone and requires guest network access. Kiln checks for each command before attempting installation. A tool selection requires Homebrew to already be present.
3. Optionally select a reviewed skill profile. This makes a **permanent copy** for the logged-in guest user with links for both Claude Code and Codex. It never signs into either service. Conflicting skills stop provisioning.
4. Review the exact shell script and confirm. Kiln boots a disposable clone, checks the guest, provisions it, then stops and renames it. Monitor the operation in **Manage → What’s Running**. The original stays stopped.

For temporary access use a profile assignment instead. A permanent copy remains after revocation, including on subsequent clones.

## Find containers

In **Containers → Images**, choose a preset, paste an image reference, or select **Browse**. The Docker Hub browser opens the official `library` namespace. Enter another public namespace to browse its repositories. The text filter applies to the current page. Use the [Docker Hub](https://hub.docker.com/) search link to search across namespaces.

Choose a repository and tag. Linux ARM64 and AMD64 variants show their reported sizes and abbreviated digests. Check architecture before pulling. Intel containers require compatible Rosetta support. **Use tag** fills in a reference. **Pull Image** downloads it. **Add to development kit** carries it into the kit editor. Comparison links open [Chainguard Images](https://images.chainguard.dev/) where available. Check entrypoints, available shells, user IDs, and licensing before swapping images.

## Review and share skills

1. Go to **Agents → Skill Library → Discover**. Browse the [Anthropic examples](https://github.com/anthropics/skills), [OpenAI plugin skills](https://github.com/openai/plugins), a public GitHub repository, built-in Kiln skills, or local folders. Public GitHub and Docker Hub browsing uses anonymous requests and can hit rate limits.
2. For [Chainguard public skills](https://www.chainguard.dev/docs/chainguard/agent-skills/public-registry), install `chainctl` on the Mac and sign in first. Choose a listing or enter its tagged public reference. Pulls require `--verify` and fail if verification fails. A signature identifies the publisher. It cannot determine whether a skill suits your project.
3. **Inspect** a skill. Review the source, license, flags, scripts and SHA-256 identifier. The inspector previews the first 64 KiB per file and compares the main instructions against a saved revision. Read large files at the source. Only individual skill folders are imported. Plugin hooks, external dependencies, MCP servers and credentials require separate setup. Treat downloaded instructions and code as untrusted.
4. **Save reviewed revision** rechecks the content. A change requires a fresh review. The library accepts up to 4 MiB per skill and 1 MiB per file. Links, some credential filenames and unsupported paths are rejected. This check cannot detect every secret. Review the entire folder before sharing it.
5. Optionally open a saved skill and test the mount or run a selected shell or Python script. The disposable Linux guest gets a sample directory and the skill mounted read-only. Networking is disabled in the guest. The Mac may need to pull the test image. A successful run only covers this sample.
6. Open **Profiles**, choose up to 12 skills and give the profile a lowercase name. Select one revision of each skill. Save, choose a recipient and confirm.

| Recipient | What receives access |
| --- | --- |
| Project and client | A new Hybrid or Isolated worker can request approved text through `kiln_skill`. Each read checks the current grant. Local mode uses the client’s own configuration. |
| Tart VM | A read-only `KilnSkills` share on the next normal start. Turn suspension off. On macOS look in `/Volumes/My Shared Files/KilnSkills`. Linux VM mount locations depend on guest setup. |
| Container | A read-only `/kiln-skills` mount on the next normal start. |
| Cached image | Matching user containers get the mount by image digest. An individual container assignment takes priority. A changed digest needs a new grant. |
| Stack | A pinned profile on the selected service or machine, with explicit launch approval. Automated CI steps reject these mounts. |

For macOS VMs and Linux containers use **Copy guest setup command**, choose the client and run it **inside the guest**. It links the mounted folders into the guest user’s skill directory, skipping existing entries. Restart the client. The guest needs its own client and sign-in. Image assignments leave the original OCI layers intact.

Editing profile membership revokes its assignments. Restart running guests to remove old mounts. Revocation cannot retract files or instructions already read. **Export folder** creates a standalone copy in a new directory. Check redistribution rights first. Removing library entries leaves the local content cache under `~/Library/Application Support/Tart Library/CI/skills` so active mounts can finish.

## Save a reusable kit

Kiln looks at top-level filenames for Node, Python, Maven, Go and Rust. It does not run the repository during detection. Review the suggested workload, add PostgreSQL or Redis, and optionally attach a disposable Tart clone. PostgreSQL reads `DB_PASSWORD` from the project’s local ignored `.env` file. Use a disposable password. Read-only project access includes ignored files. Leave it off for untrusted guests.

One-shot tests copy the mounted project into the guest, run the displayed command and tear down when the work service exits. Use a persistent work service if the kit includes a VM. Package caches, existing MCP permissions and skill access are separate options.

Review the proposed `kiln-kit.yaml` before saving. The generated document uses JSON syntax compatible with YAML. The editor checks the plan and refuses to overwrite an existing file. Use **Open existing kit** to manage an existing recipe in [Stacks](stacks.md).

The recipe carries a profile name and a hash of member revisions. Skill files and assignments stay local. A teammate needs the same profile and pin to run it. After an update, review the new revision and refresh the recipe. To preview from this checkout, run the following command.

```sh
CI/kiln stack plan --path /path/to/project -f kiln-kit.yaml
```

Use `stack up` with the same options to start. Only pass `--allow-skills` after checking the listed skill mounts. Without an explicit filename, standard Compose filenames take precedence. The CLI also supports `CI/kiln discover list` for local library metadata.
