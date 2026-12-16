import Foundation

extension LibraryStore {
    func verifyCI(_ image: GoldenImage) {
        guard !checkingCI.contains(image.id), image.pcID == nil, golden.image(image.key) == image,
              goldenVault.isIntact(image) else { return }
        ciIssues[image.id] = nil
        checkingCI.insert(image.id)
        Task {
            defer { checkingCI.remove(image.id) }
            do {
                let data = try await CITool.invoke(["ci-ready", image.name])
                let check = try JSONDecoder().decode(CIReadiness.self, from: data)
                guard check.name == image.name, check.stamp == image.stamp else { throw PCError("Check the selected version again.") }
                JobNotice.send("CI readiness · " + image.name, success: check.ready)
            } catch { ciIssues[image.id] = error.localizedDescription }
        }
    }

    func prepareLinked(_ image: GoldenImage) {
        guard preparingLinks.isEmpty, !storageBusy, !registryRuntimeBusy, goldenProblem == nil else {
            linkedIssues[image.id] = "Another operation is active. Retry after it finishes."
            return
        }
        preparingLinks[image.id] = "Checking local files…"
        linkedIssues[image.id] = nil
        Task {
            let title = "Prepare Linked Clones · " + image.name
            defer {
                preparingLinks[image.id] = nil
                JobNotice.send(title, success: linkedIssues[image.id] == nil)
                refresh()
            }
            do {
                _ = try await prepareSeed(image, foreground: false)
                logStorage(title, "Ready for offline cloning", true)
            } catch {
                linkedIssues[image.id] = error.localizedDescription
                logStorage(title, error.localizedDescription, false)
            }
        }
    }

    func clonePrepared(_ image: GoldenImage, target: String, includeShares: Bool, completion: ((Bool) -> Void)?) {
        busyCount += 1
        stopAfterCurrentCloneStep = false
        beginOperation("Create Linked Clone", stage: "Checking the protected version…")
        linkedIssues[image.id] = nil
        Task {
            var success = false
            defer {
                busyCount -= 1
                cloneWorkflowStage = nil
                finishOperation(success)
                completion?(success)
                refresh()
            }
            do {
                let seed = try await prepareSeed(image, foreground: true)
                guard continueClone() else { return }
                updateCloneStage("Creating a private writable disk…")
                let vault = goldenVault
                try await Task.detached(priority: .userInitiated) {
                    try vault.instantiate(image, seed: seed, target: target)
                }.value
                let settings = preferences.machines[image.key] ?? VMPreferences()
                var child = settings.cloneSettings(source: image.key, pinnedImage: seed.base.pin, includeShares: includeShares)
                child.machineIdentity = Self.identity(target)
                child.stackedGoldenID = image.id
                preferences.machines[target] = child
                if creating == nil { revealName = target }
                success = savePreferences()
            } catch is CancellationError {
                // continueClone already explains what was retained.
            } catch { errorMessage = error.localizedDescription }
        }
    }

    func prepareSeed(_ image: GoldenImage, foreground: Bool) async throws -> LinkedSeed {
        let vault = goldenVault
        func stage(_ message: String) throws {
            if foreground {
                guard continueClone() else { throw CancellationError() }
                updateCloneStage(message)
            } else { preparingLinks[image.id] = message }
            try vault.checkLinked(image)
        }
        try stage("Checking the protected version…")
        let known = LinkedBase.known(image, preferences.machines[image.key])
        if let known, let seed = vault.readySeed(image, base: known) { return seed }
        guard vault.root.standardizedFileURL.path == CloneInference.vmRoot.standardizedFileURL.path else {
            throw PCError("Check the Tart home directory.")
        }
        var base: LinkedBase
        if let known, FileManager.default.fileExists(atPath: vault.cacheFolder(known).path) {
            base = known
            try stage("Verifying the cached disk once…")
            let before = try vault.checkedCache(base)
            let cached = try await Task.detached(priority: .utility) {
                try LocalVMRevision.fingerprint(name: known.digest, root: vault.cacheFolder(known).deletingLastPathComponent())
            }.value
            guard cached == image.digest, try vault.checkedCache(base) == before else {
                throw PCError("The cached disk changed. Review its dependencies before replacing it.")
            }
        } else {
            try stage("Starting the local registry…")
            try await ensureLocalRegistry()
            var remote: LinkedBase?
            if let known {
                do {
                    if try await RegistryCatalog.manifestDigest(repository: known.repository, reference: known.digest, session: registrySession) == known.digest {
                        remote = known
                    }
                } catch RegistryCatalog.Error.badResponse(404) { }
            }
            if let remote {
                base = remote
                try stage("Restoring the pinned backing disk…")
                let result = await Task.detached(priority: .utility) { TartProcess.run(["pull","--insecure",remote.pin]) }.value
                record(result)
                guard result.succeeded else { throw PCError(String(result.redactedForActivity.output.suffix(500))) }
            } else {
                let plan = try LocalPublication(image.preparedRepository + ":base")
                try await plan.checkAvailable(session: registrySession)
                try stage("Publishing this version locally…")
                let result = await Task.detached(priority: .utility) {
                    TartProcess.run(plan.arguments(for: image.name, cache: true)) { chunk in
                        guard let percent = chunk.range(of: #"[0-9]{1,3}%"#, options: .regularExpression) else { return }
                        let stage = "Publishing locally · " + chunk[percent]
                        DispatchQueue.main.async {
                            if foreground { self.updateCloneStage(stage) }
                            else if self.preparingLinks[image.id] != nil { self.preparingLinks[image.id] = stage }
                        }
                    }
                }.value
                record(result)
                guard result.succeeded else { throw PCError(String(result.redactedForActivity.output.suffix(500))) }
                let digest = try await RegistryCatalog.manifestDigest(for: plan.image, session: registrySession)
                base = LinkedBase(version: image.id, repository: plan.image.repository, digest: digest)
                try vault.checkLinked(image)
                var saved = preferences.machines[image.key] ?? VMPreferences()
                saved.linkedBase = base
                saved.machineIdentity = image.identity
                try persistPublication(saved, key: image.key)
                refreshRegistry()
            }
        }
        try stage("Preparing the empty overlay…")
        let checked = try vault.checkedCache(base)
        let confirmed = base
        try await Task.detached(priority: .utility) {
            try vault.buildSeed(image, base: confirmed, checked: checked)
        }.value
        guard let ready = vault.readySeed(image, base: confirmed) else { throw PCError("Could not verify the new template.") }
        if preferences.machines[image.key]?.linkedBase != confirmed {
            var saved = preferences.machines[image.key] ?? VMPreferences()
            saved.linkedBase = confirmed
            try persistPublication(saved, key: image.key)
        }
        return ready
    }
}
