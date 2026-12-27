// ============================================================================
// AppLockManagerTests.swift
// ============================================================================
// 应用级锁状态机测试。
// ============================================================================

import Combine
import Foundation
import Testing
@testable import ETOSCore

@Suite("应用锁状态机测试")
@MainActor
struct AppLockManagerTests {
    @Test("启用应用锁后需要正确密码才能解锁")
    func testEnableAndUnlock() throws {
        let backup = backupAppLockConfig()
        defer { restoreAppLockConfig(backup) }

        let store = InMemoryAppLockCredentialStore()
        let manager = AppLockManager(credentialStore: store)

        try manager.enable(password: "passcode", confirmation: "passcode")

        #expect(AppConfigStore.shared.appLockEnabled == true)
        #expect(manager.state == .unlocked)

        manager.lock()
        #expect(manager.state == .locked)
        #expect(throws: AppLockManager.AppLockError.invalidPassword) {
            try manager.unlock(password: "wrong")
        }

        try manager.unlock(password: "passcode")
        #expect(manager.state == .unlocked)
    }

    @Test("数字密码会启用数字输入模式")
    func testNumericPasswordMetadata() throws {
        let backup = backupAppLockConfig()
        defer { restoreAppLockConfig(backup) }

        let manager = AppLockManager(credentialStore: InMemoryAppLockCredentialStore())

        try manager.enable(password: "123456", confirmation: "123456")

        #expect(manager.usesNumericPassword == true)
    }

    @Test("非纯数字密码会保持普通输入模式")
    func testNonNumericPasswordMetadata() throws {
        let backup = backupAppLockConfig()
        defer { restoreAppLockConfig(backup) }

        let manager = AppLockManager(credentialStore: InMemoryAppLockCredentialStore())

        try manager.enable(password: "passcode1", confirmation: "passcode1")

        #expect(manager.usesNumericPassword == false)
    }

    @Test("旧版应用锁凭据缺少输入模式时默认普通密码")
    func testLegacyCredentialDecodesAsTextPassword() throws {
        let legacyRecord = LegacyAppLockCredentialRecord(
            version: 1,
            iterations: 1,
            salt: Data([1, 2, 3]),
            hash: Data([4, 5, 6])
        )
        let data = try JSONEncoder().encode(legacyRecord)
        let decoded = try JSONDecoder().decode(AppLockCredentialRecord.self, from: data)

        #expect(decoded.isNumericPassword == false)
    }

    @Test("旧版数字密码成功解锁后会补写数字输入模式")
    func testLegacyNumericPasswordMetadataMigratesAfterUnlock() throws {
        let backup = backupAppLockConfig()
        defer { restoreAppLockConfig(backup) }

        let store = InMemoryAppLockCredentialStore()
        let manager = AppLockManager(credentialStore: store)
        try manager.enable(password: "123456", confirmation: "123456")

        let credential = try #require(store.loadCredential())
        _ = store.saveCredential(AppLockCredentialRecord(
            version: credential.version,
            iterations: credential.iterations,
            salt: credential.salt,
            hash: credential.hash,
            isNumericPassword: false
        ))
        manager.refreshState()
        manager.lock()

        #expect(manager.usesNumericPassword == false)

        try manager.unlock(password: "123456")

        #expect(manager.usesNumericPassword == true)
        #expect(store.loadCredential()?.isNumericPassword == true)
    }

    @Test("设置密码会拒绝空密码与确认不一致")
    func testEnableValidatesPassword() {
        let backup = backupAppLockConfig()
        defer { restoreAppLockConfig(backup) }

        let manager = AppLockManager(credentialStore: InMemoryAppLockCredentialStore())

        #expect(throws: AppLockManager.AppLockError.emptyPassword) {
            try manager.enable(password: "", confirmation: "")
        }
        #expect(throws: AppLockManager.AppLockError.passwordMismatch) {
            try manager.enable(password: "one", confirmation: "two")
        }
        #expect(AppConfigStore.shared.appLockEnabled == false)
        #expect(manager.state == .disabled)
    }

    @Test("应用锁已关闭时，切换前后台不重复刷新根视图")
    func disabledLockDoesNotRepublishOnSceneChanges() {
        let manager = AppLockManager(credentialStore: InMemoryAppLockCredentialStore())
        var changes = 0
        let subscription = manager.$state.dropFirst().sink { _ in changes += 1 }
        defer { subscription.cancel() }

        manager.handleSceneDidEnterBackground()
        manager.handleSceneDidBecomeActive()

        #expect(manager.state == .disabled)
        #expect(changes == 0)
    }

    @Test("后台超过超时时间后会重新锁定")
    func testBackgroundTimeoutLocksApp() throws {
        let backup = backupAppLockConfig()
        defer { restoreAppLockConfig(backup) }

        var currentDate = Date(timeIntervalSince1970: 1_000)
        let manager = AppLockManager(
            credentialStore: InMemoryAppLockCredentialStore(),
            now: { currentDate }
        )
        try manager.enable(password: "passcode", confirmation: "passcode")
        manager.setTimeout(seconds: 10)

        manager.handleSceneDidEnterBackground()
        currentDate = Date(timeIntervalSince1970: 1_009)
        manager.handleSceneDidBecomeActive()
        #expect(manager.state == .unlocked)

        manager.handleSceneDidEnterBackground()
        currentDate = Date(timeIntervalSince1970: 1_020)
        manager.handleSceneDidBecomeActive()
        #expect(manager.state == .locked)
    }

    @Test("后台快捷指令不会延长解锁时限")
    func shortcutAccessHonorsBackgroundTimeout() throws {
        let backup = backupAppLockConfig()
        defer { restoreAppLockConfig(backup) }
        var date = Date(timeIntervalSince1970: 1_000)
        let manager = AppLockManager(credentialStore: InMemoryAppLockCredentialStore(), now: { date })
        try manager.enable(password: "passcode", confirmation: "passcode")
        manager.setTimeout(seconds: 10)
        manager.handleSceneDidEnterBackground()
        date = date.addingTimeInterval(9)
        try manager.requireUnlockedForShortcut()
        date = date.addingTimeInterval(1)
        #expect(throws: AppLockManager.AppLockError.locked) { try manager.requireUnlockedForShortcut() }
    }

    @Test("禁用应用锁会删除凭据并进入 disabled")
    func testDisableDeletesCredential() throws {
        let backup = backupAppLockConfig()
        defer { restoreAppLockConfig(backup) }

        let store = InMemoryAppLockCredentialStore()
        let manager = AppLockManager(credentialStore: store)
        try manager.enable(password: "passcode", confirmation: "passcode")

        try manager.disable()

        #expect(AppConfigStore.shared.appLockEnabled == false)
        #expect(manager.state == .disabled)
        #expect(store.loadCredential() == nil)
    }

    @Test("关闭应用锁会同时关闭生物识别开关")
    func testDisableAlsoTurnsOffBiometrics() throws {
        let backup = backupAppLockConfig()
        defer { restoreAppLockConfig(backup) }

        let manager = AppLockManager(credentialStore: InMemoryAppLockCredentialStore())
        try manager.enable(password: "passcode", confirmation: "passcode")
        manager.setBiometricEnabled(true)

        #expect(AppConfigStore.shared.appLockBiometricEnabled == true)

        try manager.disable()

        #expect(AppConfigStore.shared.appLockBiometricEnabled == false)
        #expect(manager.isBiometricEnabled == false)
    }

    @Test("应用锁设置不会进入 AppConfig 同步快照")
    func testAppLockSettingsAreLocalOnly() {
        let backup = backupAppLockConfig()
        defer { restoreAppLockConfig(backup) }

        AppConfigStore.shared.appLockEnabled = true
        AppConfigStore.shared.appLockTimeoutSeconds = 60
        AppConfigStore.shared.appLockBiometricEnabled = true

        let snapshot = AppConfigStore.shared.snapshot()

        #expect(snapshot[AppConfigKey.appLockEnabled.rawValue] == nil)
        #expect(snapshot[AppConfigKey.appLockTimeoutSeconds.rawValue] == nil)
        #expect(snapshot[AppConfigKey.appLockBiometricEnabled.rawValue] == nil)
    }

    private func backupAppLockConfig() -> (enabled: Bool, timeout: Int, biometricEnabled: Bool) {
        (
            enabled: AppConfigStore.shared.appLockEnabled,
            timeout: AppConfigStore.shared.appLockTimeoutSeconds,
            biometricEnabled: AppConfigStore.shared.appLockBiometricEnabled
        )
    }

    private func restoreAppLockConfig(_ backup: (enabled: Bool, timeout: Int, biometricEnabled: Bool)) {
        AppConfigStore.shared.appLockEnabled = backup.enabled
        AppConfigStore.shared.appLockTimeoutSeconds = backup.timeout
        AppConfigStore.shared.appLockBiometricEnabled = backup.biometricEnabled
    }
}

private final class InMemoryAppLockCredentialStore: AppLockCredentialStore {
    private var credential: AppLockCredentialRecord?

    func loadCredential() -> AppLockCredentialRecord? {
        credential
    }

    func saveCredential(_ credential: AppLockCredentialRecord) -> Bool {
        self.credential = credential
        return true
    }

    func deleteCredential() -> Bool {
        credential = nil
        return true
    }
}

private struct LegacyAppLockCredentialRecord: Encodable {
    let version: Int
    let iterations: UInt32
    let salt: Data
    let hash: Data
}
