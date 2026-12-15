import SwiftUI
import Supabase

private struct CloudSnapshotRow: Decodable {
    let payload: PersistedStore
}

private struct CloudSnapshotWrite: Encodable {
    let user_id: UUID
    let payload: PersistedStore
    let device_id: String
}

/// Supabase account and explicit, recoverable cloud backup.
/// Local JSON remains the app's working copy; restoring always creates a local backup first.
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
    private let deviceID: String = {
        let key = "artjournal.cloud.device-id"
        if let existing = UserDefaults.standard.string(forKey: key) { return existing }
        let value = UUID().uuidString
        UserDefaults.standard.set(value, forKey: key)
        return value
    }()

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
            try await client.auth.verifyOTP(email: pendingEmail, token: code, type: .email)
            let session = try await client.auth.session
            accountEmail = session.user.email
            verificationCode = ""
            hasPendingCode = false
            message = "云端账号已连接。"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func uploadLocalBackup(from store: JournalStore) async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        message = nil
        defer { isLoading = false }

        do {
            let session = try await client.auth.session
            let snapshot = store.cloudSnapshot()
            let imageNames = store.cloudImageNames(in: snapshot)

            // Upload every referenced image before publishing the JSON snapshot.
            for name in imageNames {
                let fileURL = store.cloudImageURL(named: name)
                guard FileManager.default.fileExists(atPath: fileURL.path) else {
                    throw NSError(
                        domain: "ArtJournalCloud",
                        code: 10,
                        userInfo: [NSLocalizedDescriptionKey: "本机图片文件缺失：\(name)。为避免云端备份不完整，已停止上传。"]
                    )
                }
                let fileData = try Data(contentsOf: fileURL)
                try await client.storage.from("journal-images").upload(
                    path: "\(session.user.id.uuidString.lowercased())/\(name)",
                    file: fileData,
                    options: FileOptions(contentType: "image/jpeg", upsert: true)
                )
            }

            let row = CloudSnapshotWrite(
                user_id: session.user.id,
                payload: snapshot,
                device_id: deviceID
            )
            try await client.from("journal_snapshots")
                .upsert(row, onConflict: "user_id")
                .execute()

            message = "云端备份完成：\(snapshot.savedPages.count) 个已保存作品，\(imageNames.count) 张图片。"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func restoreCloudBackup(to store: JournalStore) async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        message = nil
        defer { isLoading = false }

        do {
            let session = try await client.auth.session
            let response = try await client.from("journal_snapshots")
                .select("payload")
                .eq("user_id", value: session.user.id.uuidString)
                .single()
                .execute()
            let row = try JSONDecoder().decode(CloudSnapshotRow.self, from: response.data)

            // Download all referenced images first. A failed download never replaces the local JSON.
            let imageNames = store.cloudImageNames(in: row.payload)
            for name in imageNames {
                let path = "\(session.user.id.uuidString.lowercased())/\(name)"
                let data = try await client.storage.from("journal-images").download(path: path)
                try data.write(to: store.cloudImageURL(named: name), options: .atomic)
            }

            try store.restoreCloudSnapshot(row.payload)
            message = "云端存档已恢复。本机旧存档已另行备份。"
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
