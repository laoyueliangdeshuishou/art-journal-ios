import SwiftUI
import Supabase
import Combine
import Network

private struct CloudSnapshotRow: Decodable {
    let payload: PersistedStore
    let version: Int64
    let device_id: String?
}

private struct CloudSnapshotMetaRow: Decodable {
    let version: Int64
    let device_id: String?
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
    @Published private(set) var autoSyncEnabled = UserDefaults.standard.bool(forKey: "artjournal.cloud.auto-sync")
    @Published private(set) var hasSyncConflict = false

    let client: SupabaseClient
    private var storeObservation: AnyCancellable?
    private var autoSyncTask: Task<Void, Never>?
    private var pathMonitor: NWPathMonitor?
    private var ignoreStoreChangesUntil = Date.distantPast
    private weak var observedStore: JournalStore?
    private let initializedKey = "artjournal.cloud.initialized"
    private let pendingUploadKey = "artjournal.cloud.pending-upload"
    private let lastVersionKey = "artjournal.cloud.last-version"

    private var lastSyncedVersion: Int64 {
        Int64(UserDefaults.standard.integer(forKey: lastVersionKey))
    }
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
            disableAutoSync()
        }
    }

    /// 自动同步只有在用户明确完成首次备份或恢复后才允许启动。
    func startAutoSync(for store: JournalStore) {
        guard autoSyncEnabled, UserDefaults.standard.bool(forKey: initializedKey), accountEmail != nil else { return }
        observeStore(store)
        startNetworkMonitor()
        Task { await checkRemoteVersion() }
        if UserDefaults.standard.bool(forKey: pendingUploadKey) { scheduleAutoUpload(from: store) }
    }

    func enableAutoSync(for store: JournalStore) {
        guard UserDefaults.standard.bool(forKey: initializedKey) else {
            message = "请先完成一次本机备份或云端恢复，建立首次同步基准。"
            return
        }
        guard accountEmail != nil else {
            errorMessage = "请先登录云端账号。"
            return
        }
        autoSyncEnabled = true
        UserDefaults.standard.set(true, forKey: "artjournal.cloud.auto-sync")
        observeStore(store)
        startNetworkMonitor()
        message = "自动云同步已开启。"
    }

    func disableAutoSync() {
        autoSyncEnabled = false
        UserDefaults.standard.set(false, forKey: "artjournal.cloud.auto-sync")
        storeObservation = nil
        autoSyncTask?.cancel()
        autoSyncTask = nil
        pathMonitor?.cancel()
        pathMonitor = nil
    }

    private func observeStore(_ store: JournalStore) {
        observedStore = store
        guard storeObservation == nil else { return }
        storeObservation = store.objectWillChange.sink { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.autoSyncEnabled, Date() >= self.ignoreStoreChangesUntil else { return }
                self.scheduleAutoUpload(from: store)
            }
        }
    }

    private func scheduleAutoUpload(from store: JournalStore) {
        guard autoSyncEnabled, !hasSyncConflict else { return }
        UserDefaults.standard.set(true, forKey: pendingUploadKey)
        autoSyncTask?.cancel()
        autoSyncTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled, let self else { return }
            await self.performAutomaticUpload(from: store)
        }
    }

    private func startNetworkMonitor() {
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        pathMonitor = monitor
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor [weak self] in
                guard let self, self.autoSyncEnabled else { return }
                await self.checkRemoteVersion()
                if UserDefaults.standard.bool(forKey: self.pendingUploadKey), let store = self.observedStore {
                    self.scheduleAutoUpload(from: store)
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "artjournal.cloud.network"))
    }

    private func fetchCloudMeta(userID: UUID) async throws -> CloudSnapshotMetaRow? {
        let response = try await client.from("journal_snapshots")
            .select("version,device_id")
            .eq("user_id", value: userID.uuidString)
            .execute()
        let rows = try JSONDecoder().decode([CloudSnapshotMetaRow].self, from: response.data)
        return rows.first
    }

    private func checkRemoteVersion() async {
        guard autoSyncEnabled else { return }
        do {
            let session = try await client.auth.session
            guard let remote = try await fetchCloudMeta(userID: session.user.id) else { return }
            if remote.version > lastSyncedVersion, remote.device_id != deviceID {
                hasSyncConflict = true
                message = "检测到其他设备有更新的云端存档。为防止覆盖，自动上传已暂停；请先检查并手动恢复云端版本。"
            }
        } catch {
            if UserDefaults.standard.bool(forKey: pendingUploadKey) {
                errorMessage = "云端检查暂不可用，待网络恢复后会重试。"
            }
        }
    }

    private func performAutomaticUpload(from store: JournalStore) async {
        guard autoSyncEnabled, !isLoading, !hasSyncConflict else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let session = try await client.auth.session
            let remote = try await fetchCloudMeta(userID: session.user.id)
            if let remote, remote.version > lastSyncedVersion, remote.device_id != deviceID {
                hasSyncConflict = true
                message = "发现其他设备的新版本，已暂停自动上传，避免覆盖云端数据。"
                return
            }
            try await uploadSnapshot(from: store, userID: session.user.id, automatic: true, expectedVersion: remote?.version)
            UserDefaults.standard.set(false, forKey: pendingUploadKey)
            errorMessage = nil
            message = "自动同步完成。"
        } catch {
            let nsError = error as NSError
            if nsError.domain == "ArtJournalCloud" && nsError.code == 409 {
                hasSyncConflict = true
                message = "同步期间云端版本发生变化，自动上传已暂停。请先检查云端存档。"
            } else {
                UserDefaults.standard.set(true, forKey: pendingUploadKey)
                errorMessage = "自动同步暂未完成，已保留待同步状态：\(error.localizedDescription)"
            }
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
            try await uploadSnapshot(from: store, userID: session.user.id)
            UserDefaults.standard.set(true, forKey: initializedKey)
            UserDefaults.standard.set(false, forKey: pendingUploadKey)
            hasSyncConflict = false
            enableAutoSync(for: store)
            message = "首次云端备份完成，自动同步基准已建立。"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func uploadSnapshot(from store: JournalStore, userID: UUID, automatic: Bool = false, expectedVersion: Int64? = nil) async throws {
        let snapshot = store.cloudSnapshot()
        let imageNames = store.cloudImageNames(in: snapshot)
        // 所有图片上传成功后才发布 JSON 快照，避免云端出现半份存档。
        for name in imageNames {
            let fileURL = store.cloudImageURL(named: name)
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                throw NSError(domain: "ArtJournalCloud", code: 10,
                    userInfo: [NSLocalizedDescriptionKey: "本机图片文件缺失：\(name)。为避免云端备份不完整，已停止上传。"])
            }
            let fileData = try Data(contentsOf: fileURL)
            try await client.storage.from("journal-images").upload(
                path: "\(userID.uuidString.lowercased())/\(name)",
                file: fileData,
                options: FileOptions(contentType: "image/jpeg", upsert: true)
            )
        }
        let row = CloudSnapshotWrite(user_id: userID, payload: snapshot, device_id: deviceID)
        if automatic {
            if let expectedVersion {
                let response = try await client.from("journal_snapshots")
                    .update(row)
                    .eq("user_id", value: userID.uuidString)
                    .eq("version", value: Int(expectedVersion))
                    .select("version,device_id")
                    .execute()
                let updated = try JSONDecoder().decode([CloudSnapshotMetaRow].self, from: response.data)
                guard !updated.isEmpty else {
                    throw NSError(domain: "ArtJournalCloud", code: 409,
                        userInfo: [NSLocalizedDescriptionKey: "云端版本已被其他设备更新。"])
                }
            } else {
                try await client.from("journal_snapshots").insert(row).execute()
            }
        } else {
            try await client.from("journal_snapshots").upsert(row, onConflict: "user_id").execute()
        }
        let meta = try await fetchCloudMeta(userID: userID)
        if let version = meta?.version {
            UserDefaults.standard.set(Int(version), forKey: lastVersionKey)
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
                .select("payload,version,device_id")
                .eq("user_id", value: session.user.id.uuidString)
                .single()
                .execute()
            let cloudDecoder = JSONDecoder()
            cloudDecoder.dateDecodingStrategy = .custom { decoder in
                let value = try decoder.singleValueContainer()
                if let seconds = try? value.decode(Double.self) {
                    return Date(timeIntervalSinceReferenceDate: seconds)
                }
                let raw = try value.decode(String.self)

                let iso = ISO8601DateFormatter()
                iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                if let date = iso.date(from: raw) { return date }
                iso.formatOptions = [.withInternetDateTime]
                if let date = iso.date(from: raw) { return date }

                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.timeZone = TimeZone(secondsFromGMT: 0)
                formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS"
                if let date = formatter.date(from: raw) { return date }
                formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
                if let date = formatter.date(from: raw) { return date }

                throw DecodingError.dataCorruptedError(
                    in: value,
                    debugDescription: "无法解析云端日期：\(raw)"
                )
            }
            let row = try cloudDecoder.decode(CloudSnapshotRow.self, from: response.data)

            // Download all referenced images first. A failed download never replaces the local JSON.
            let imageNames = store.cloudImageNames(in: row.payload)
            for name in imageNames {
                let path = "\(session.user.id.uuidString.lowercased())/\(name)"
                let data = try await client.storage.from("journal-images").download(path: path)
                try data.write(to: store.cloudImageURL(named: name), options: .atomic)
            }

            try store.restoreCloudSnapshot(row.payload)
            UserDefaults.standard.set(Int(row.version), forKey: lastVersionKey)
            UserDefaults.standard.set(true, forKey: initializedKey)
            UserDefaults.standard.set(false, forKey: pendingUploadKey)
            hasSyncConflict = false
            ignoreStoreChangesUntil = Date().addingTimeInterval(3)
            enableAutoSync(for: store)
            message = "云端存档已恢复，自动同步基准已更新。本机旧存档已另行备份。"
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
            disableAutoSync()
            hasPendingCode = false
            verificationCode = ""
            message = "已退出云端账号。本机数据不会受到影响。"
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
