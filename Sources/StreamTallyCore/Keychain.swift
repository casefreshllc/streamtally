import Foundation
import Security

/// Keeps the Whatnot token in the Mac's Keychain (encrypted), not in a file.
///
/// The app is signed without an Apple developer certificate, so every new version looks like a
/// different app to the Keychain: after an update macOS asks once for the Mac's password
/// ("Always Allow"), then never again until the next update.
public enum Keychain {
    static let service = "com.casefresh.streamtally"
    static let account = "whatnot-token"

    static func base() -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    /// The saved token. With allowPrompt false it never asks for the Mac's password (it just
    /// returns nil if the Keychain would ask).
    public static func read(allowPrompt: Bool = false) -> String? {
        var q = base()
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        if !allowPrompt { q[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail }
        var out: CFTypeRef?
        let status = withPrompts(allowPrompt) { SecItemCopyMatching(q as CFDictionary, &out) }
        guard status == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static func withPrompts<T>(_ allowed: Bool, _ work: () -> T) -> T {
        var was: DarwinBoolean = true
        SecKeychainGetUserInteractionAllowed(&was)
        SecKeychainSetUserInteractionAllowed(allowed)
        defer { SecKeychainSetUserInteractionAllowed(was.boolValue) }
        return work()
    }

    /// The Keychain ties a new entry to this exact build of the app ("partition"), so the
    /// next version would have to ask for the Mac's password. Remove that tie (never asks;
    /// if the Keychain won't allow it, the entry stays as it is). Returns what happened.
    @discardableResult
    static func untieFromThisBuild() -> String {
        withPrompts(false) {
            var item: CFTypeRef?
            var q = base()
            q[kSecReturnRef as String] = true
            q[kSecMatchLimit as String] = kSecMatchLimitOne
            guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let it = item else { return "no item" }
            let kcItem = it as! SecKeychainItem
            var access: SecAccess?
            guard SecKeychainItemCopyAccess(kcItem, &access) == errSecSuccess, let a = access else { return "no access" }
            var list: CFArray?
            guard SecAccessCopyACLList(a, &list) == errSecSuccess, let acls = list as [AnyObject]? else { return "no acls" }
            var removed = 0
            for obj in acls {
                let acl = obj as! SecACL
                let auths = SecACLCopyAuthorizations(acl) as [AnyObject]
                if auths.contains(where: { ($0 as? String) == (kSecACLAuthorizationPartitionID as String) }) {
                    if SecACLRemove(acl) == errSecSuccess { removed += 1 }
                }
            }
            if removed == 0 { return "no partition" }
            let st = SecKeychainItemSetAccess(kcItem, a)
            return st == errSecSuccess ? "untied" : "set access failed (\(st))"
        }
    }


    @discardableResult
    public static func save(_ token: String) -> Bool {
        delete()
        if token.isEmpty { return true }
        var q = base()
        q[kSecValueData as String] = Data(token.utf8)
        q[kSecAttrLabel as String] = "StreamTally Whatnot token"
        if let access = openAccess() { q[kSecAttrAccess as String] = access }
        let ok = withPrompts(false) { SecItemAdd(q as CFDictionary, nil) } == errSecSuccess
        if ok { untieFromThisBuild() }   // works only where the Keychain allows it
        return ok
    }

    public static func delete() {
        var q = base()
        q[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        _ = withPrompts(false) { SecItemDelete(q as CFDictionary) }
    }

    /// An access rule that doesn't tie the entry to this exact build of the app.
    static func openAccess() -> SecAccess? {
        var access: SecAccess?
        guard SecAccessCreate("StreamTally" as CFString, nil, &access) == errSecSuccess, let a = access else { return nil }
        var list: CFArray?
        guard SecAccessCopyACLList(a, &list) == errSecSuccess, let acls = list as [AnyObject]? else { return a }
        for obj in acls {
            let acl = obj as! SecACL
            var apps: CFArray?
            var desc: CFString?
            var prompt = SecKeychainPromptSelector()
            SecACLCopyContents(acl, &apps, &desc, &prompt)
            SecACLSetContents(acl, nil, desc ?? ("StreamTally" as CFString), prompt)
        }
        return a
    }
}
