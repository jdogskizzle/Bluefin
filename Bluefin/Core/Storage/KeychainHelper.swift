//
//  KeychainHelper.swift
//  Bluefin
//
//  Created by Jacob Marcuson on 8/19/26.
//

import Foundation
import Security

class KeychainHelper {
    static let shared = KeychainHelper()

    /// Readable while the device is locked (after its first unlock since boot). iOS relaunches the
    /// app in the background to finish downloads, usually with the screen locked — under the default
    /// (`WhenUnlocked`) the credentials read as missing then, and the app signed itself out.
    private static let accessibility = kSecAttrAccessibleAfterFirstUnlock

    private init() {}

    /// True when the last `read` failed only because the device was locked, not because the item
    /// doesn't exist — callers must not treat that as "signed out".
    private(set) var lastReadWasLocked = false
    
    func save(_ data: Data, service: String, account: String) {
        let query = [
            kSecValueData: data,
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecAttrAccessible: Self.accessibility
        ] as [CFString: Any]

        SecItemDelete(query as CFDictionary)
        SecItemAdd(query as CFDictionary, nil)
    }
    
    func read(service: String, account: String) -> Data? {
        let query = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne
        ] as [CFString: Any]
        
        var dataTypeRef: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &dataTypeRef)
        lastReadWasLocked = status == errSecInteractionNotAllowed

        guard status == errSecSuccess else { return nil }
        migrateAccessibility(service: service, account: account)
        return dataTypeRef as? Data
    }
    
    /// Items saved before `accessibility` was set still use the default, unreadable while locked —
    /// upgrade them in place the first time they're read while unlocked.
    private func migrateAccessibility(service: String, account: String) {
        let query = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account
        ] as [CFString: Any]
        let attributes = [kSecAttrAccessible: Self.accessibility] as [CFString: Any]
        SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    }

    func delete(service: String, account: String) {
        let query = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account
        ] as [CFString: Any]
        
        SecItemDelete(query as CFDictionary)
    }
}
