import Foundation
import MacCore
import VaultStore

/// The licence on this Mac. Only the key and a plain label are sent to Dodo Payments.
@MainActor
final class LicenceModel: ObservableObject {
    @Published private(set) var record: LicenceRecord?
    @Published private(set) var isBusy = false
    @Published var message = ""

    private let defaults: UserDefaults
    private let network: URLSession

    init(defaults: UserDefaults, network config: URLSessionConfiguration = .ephemeral) {
        self.defaults = defaults
        config.timeoutIntervalForRequest = 20
        network = URLSession(configuration: config)
        record = defaults.data(forKey: "licence").flatMap { try? JSONDecoder().decode(LicenceRecord.self, from: $0) }
    }

    var isLicensed: Bool { record != nil }
    var limits: FrameLimits? { isLicensed ? nil : FreeLimits.frames }

    private struct Activation: Decodable {
        struct Product: Decodable { let product_id: String }
        let id: String
        let product: Product?
    }
    private struct Validation: Decodable { let valid: Bool }

    func activate(_ text: String) {
        let key = LicenceKey.normalise(text)
        guard LicenceKey.looksValid(key) else {
            message = "That doesn't look like a licence key. It looks like 1a2b3c4d-…"
            return
        }
        perform {
            let (status, data) = try await self.post("activate", ["license_key": key, "name": "Mac"])
            guard (200..<300).contains(status), let activation = try? JSONDecoder().decode(Activation.self, from: data) else {
                self.message = switch status {
                case 404: "That key wasn't found. Check it against the one in your email."
                case 403: "That key is no longer active."
                case 422: "That key is already on 2 Macs. Remove it from one of them first, in Settings there."
                default: "The licence server couldn't answer. Try again in a minute."
                }
                return
            }
            guard let product = activation.product?.product_id, LicenceProducts.ids.contains(product) else {
                _ = try? await self.post("deactivate", ["license_key": key, "license_key_instance_id": activation.id])
                self.message = "That key is for a different app."
                return
            }
            self.save(LicenceRecord(key: key, instanceId: activation.id, lastChecked: Date()))
            self.message = ""
        }
    }

    func checkIfDue() {
        guard let record, record.needsCheck(now: Date()) else { return }
        perform {
            let (status, data) = try await self.post("validate", ["license_key": record.key, "license_key_instance_id": record.instanceId])
            guard (200..<300).contains(status), let answer = try? JSONDecoder().decode(Validation.self, from: data) else { return }
            if answer.valid {
                self.save(LicenceRecord(key: record.key, instanceId: record.instanceId, lastChecked: Date()))
            } else {
                self.save(nil)
                self.message = "This licence is no longer active. Everything in your vault still opens and exports."
            }
        }
    }

    func deactivate() {
        guard let record else { return }
        perform {
            let (status, _) = try await self.post("deactivate", ["license_key": record.key, "license_key_instance_id": record.instanceId])
            if (200..<300).contains(status) || status == 404 { self.save(nil) } else { self.message = "Couldn't remove the licence. Try again." }
        }
    }

    private func perform(_ work: @escaping @MainActor () async throws -> Void) {
        guard !isBusy else { return }
        isBusy = true
        Task {
            defer { isBusy = false }
            do { try await work() } catch { message = "Couldn't reach the licence server. Check your connection and try again." }
        }
    }

    private func save(_ new: LicenceRecord?) {
        record = new
        if let new, let data = try? JSONEncoder().encode(new) { defaults.set(data, forKey: "licence") } else { defaults.removeObject(forKey: "licence") }
    }

    private func post(_ action: String, _ body: [String: String]) async throws -> (Int, Data) {
        var request = URLRequest(url: LicenceProducts.server.appendingPathComponent("licenses/\(action)"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        let (data, response) = try await network.data(for: request)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
    }
}
