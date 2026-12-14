import Foundation

extension LibraryPreferences {
    mutating func reconcile(_ name: String, identity: String) -> Bool {
        guard let saved = machines[name], saved.machineIdentity != identity else { return false }
        if saved.credentialID != nil || !saved.shares.isEmpty || saved.runOptions != nil {
            if pendingAccess == nil { pendingAccess = [:] }
            pendingAccess?[name] = saved
        }
        if saved.machineIdentity != nil {
            machines[name] = VMPreferences(machineIdentity: identity)
        } else {
            machines[name]?.machineIdentity = identity
            machines[name]?.shares = []
            machines[name]?.credentialID = nil
            machines[name]?.signInOnConnect = nil
            machines[name]?.runOptions = nil
        }
        return true
    }
}

extension LibraryStore {
    static func identity(_ name: String) -> String? {
        ToolCatalog.vm(CloneInference.vmRoot.appendingPathComponent(name))
    }

    func checkIdentity(_ name: String) -> Bool {
        guard let identity = Self.identity(name), !PreferenceFile.needsRepair else {
            errorMessage = "Cannot confirm this machine’s identity or library settings. Check the Tart directory and library.json."
            return false
        }
        if let saved = preferences.machines[name], saved.machineIdentity != identity {
            _ = preferences.reconcile(name, identity: identity)
            settingsDrafts = settingsDrafts.filter { !$0.key.hasPrefix("local:" + name + "/") }
            guard savePreferences() else { return false }
            if preferences.pendingAccess?[name] != nil {
                errorMessage = "\(name) needs approval before reusing earlier permissions. Review access in Overview."
                return false
            }
        }
        if preferences.pendingAccess?[name] != nil {
            errorMessage = "Review previous access for \(name) in Overview before continuing."
            return false
        }
        return true
    }

    func decideAccess(_ name: String, restore: Bool) {
        guard let identity = Self.identity(name), preferences.machines[name]?.machineIdentity == identity,
              let previous = preferences.pendingAccess?[name] else { return }
        let before = preferences
        if restore {
            preferences.machines[name]?.shares = previous.shares
            preferences.machines[name]?.runOptions = previous.runOptions
            preferences.machines[name]?.credentialID = previous.credentialID
            preferences.machines[name]?.signInOnConnect = previous.signInOnConnect
        }
        preferences.pendingAccess?[name] = nil
        if !savePreferences() { preferences = before }
    }
}
