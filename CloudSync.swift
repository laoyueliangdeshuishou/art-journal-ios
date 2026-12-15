import SwiftUI
import Supabase

/// Supabase account foundation. Local JSON persistence remains independent and unchanged.
@MainActor
final class CloudSyncManager: ObservableObject {
    @Published private(set) var accountEmail: String?
    @Published var emailInput = ""
    @Published var verificationCode = ""
    @Published private(set) var isLoading = false
    @Published private(set) var message: String?
    @Published private(set) var errorMessage: String?
    @Published private(set) var hasPendingCode = false

    let client: SupabaseClient
    private var pendingEmail = ""

    init() {
        client = SupabaseClient(
            supabaseURL: URL(string: "https://fcwgtmsqavauioijelmx.supabase.co")!,
            supabaseKey: "sb_publishable_Jw52kxNa0m7A0tKyh2EZpg_vOI7O7nt"
        )
    }

    func restoreSession() async {
        do {
            let session = try await client.auth.session
            accountEmail = session.user.email
        } catch {
            accountEmail = nil
        }
    }

    func sendVerificationCode() async {
        let normalized = emailInput.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard normalized.contains("@"), normalized.contains(".") else {
            errorMessage = "请输入有效的邮箱地址。"
            return
        }
        isLoading = true
        errorMessage = nil
        message = nil
        defer { isLoading = false }
        do {
            try await client.auth.signInWithOTP(email: normalized, shouldCreateUser: true)
            pendingEmail = normalized
            hasPendingCode = true
            message = "验证码已发送，请检查邮箱。"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func verifyCode() async {
        let code = verificationCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pendingEmail.isEmpty, !code.isEmpty else {
            errorMessage = "请输入邮箱收到的验证码。"
            return
        }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            try await client.auth.verifyOTP(
                email: pendingEmail,
                token: code,
                type: .email
            )
            let session = try await client.auth.session
            accountEmail = session.user.email
            verificationCode = ""
            hasPendingCode = false
            message = "云端账号已连接。"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func signOut() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            try await client.auth.signOut()
            accountEmail = nil
            hasPendingCode = false
            verificationCode = ""
            message = "已退出云端账号。本机数据不会受到影响。"
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
