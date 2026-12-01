import Foundation

/// Microsoft Entra tokens from the Azure CLI (`az account get-access-token`). No keys are stored: the CLI's own login is used,
/// tokens stay in memory and are refreshed five minutes before they expire. Apps opened from the Dock do not get a shell PATH,
/// so the usual install locations are searched.
enum AzureCLI {
    static let speechScope = "https://cognitiveservices.azure.com/.default"
    static let managementScope = "https://management.azure.com/.default"
    private static let lock = NSLock()
    private static var cache: [String: (token: String, expires: Date)] = [:]

    static var path: String? {
        ["/opt/homebrew/bin/az", "/usr/local/bin/az", "/usr/bin/az"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// A bearer token for `scope`. Blocks while `az` runs (about a second on a cache miss), so call it off the main thread.
    static func token(scope: String) throws -> String {
        lock.lock(); defer { lock.unlock() }
        if let hit = cache[scope], hit.expires.timeIntervalSinceNow > 300 { return hit.token }
        guard let az = path else {
            throw NSError(domain: "Sayso", code: 20, userInfo: [NSLocalizedDescriptionKey: "Azure CLI not found. Install it with `brew install azure-cli`, then run `az login`."])
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: az)
        process.arguments = ["account", "get-access-token", "--scope", scope, "--output", "json"]
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        process.environment = env
        let out = Pipe(), err = Pipe()
        process.standardOutput = out; process.standardError = err
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let errText = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        process.waitUntilExit()
        guard process.terminationStatus == 0,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = json["accessToken"] as? String else {
            let hint = errText.contains("az login") || errText.lowercased().contains("login") ? " Run `az login`." : ""
            throw NSError(domain: "Sayso", code: 21, userInfo: [NSLocalizedDescriptionKey: "Azure CLI could not get a token.\(hint) \(errText.split(separator: "\n").first ?? "")"])
        }
        let expires = (json["expires_on"] as? Double).map(Date.init(timeIntervalSince1970:))
            ?? (json["expires_on"] as? Int).map { Date(timeIntervalSince1970: Double($0)) }
            ?? Date().addingTimeInterval(1800)
        cache[scope] = (token, expires)
        return token
    }
}

/// The only network path for the Foundry engine. Like `DownloadGate`, it refuses any request or redirect outside its hosts:
/// Azure Resource Manager (resource lookup) and `*.cognitiveservices.azure.com` (transcription). It is used only while the
/// Azure AI Foundry engine is selected; with the default local engine SaySo makes no Azure calls at all.
final class AzureGate: NSObject, URLSessionTaskDelegate {
    static func allows(_ url: URL?) -> Bool {   // AzureGate
        guard let url = url, url.scheme == "https", let host = url.host?.lowercased() else { return false }
        return host == "management.azure.com" || host.hasSuffix(".cognitiveservices.azure.com")
    }
    static let session: URLSession = {   // AzureGate session
        let config = URLSessionConfiguration.ephemeral   // AzureGate
        config.httpCookieStorage = nil; config.urlCache = nil; config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 60
        return URLSession(configuration: config, delegate: AzureGate(), delegateQueue: nil)   // AzureGate
    }()
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,   // AzureGate
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {   // AzureGate
        guard AzureGate.allows(request.url) else { trace("blocked redirect to %@", request.url?.host ?? "?"); task.cancel(); completionHandler(nil); return }
        completionHandler(request)
    }

    /// Sends a request through the gate and waits for it. Call off the main thread.
    static func send(_ request: URLRequest) throws -> (Int, Data) {   // AzureGate
        guard allows(request.url) else { throw NSError(domain: "Sayso", code: 22, userInfo: [NSLocalizedDescriptionKey: "Blocked a request outside Azure."]) }
        let done = DispatchSemaphore(value: 0)
        var result: Result<(Int, Data), Error> = .failure(NSError(domain: "Sayso", code: 23))
        session.dataTask(with: request) { data, response, error in   // AzureGate
            if let error = error { result = .failure(error) }
            else { result = .success(((response as? HTTPURLResponse)?.statusCode ?? 0, data ?? Data())) }
            done.signal()
        }.resume()
        done.wait()
        return try result.get()
    }
}

/// Transcribes one chunk with MAI-Transcribe (Azure Speech fast transcription). Any failure, including not being signed in,
/// a network error or throttling, falls back to Phonon-2 on this Mac for that chunk, so a dictation never fails because of
/// the cloud. `onFallback` reports why (on the main queue) so the status line can say so.
final class FoundryEngine: SpeechEngine {
    let resource: String, model: String
    private let fallback: SpeechEngine
    private let onFallback: (String) -> Void
    private let queue = DispatchQueue(label: "sayso.foundry", qos: .userInitiated, attributes: .concurrent)

    init(resource: String, model: String, fallback: SpeechEngine, onFallback: @escaping (String) -> Void) {
        self.resource = resource; self.model = model; self.fallback = fallback; self.onFallback = onFallback
    }

    func transcribe(_ samples: [Float], completion: @escaping (Result<String, Error>) -> Void) {
        guard LocalTranscriber.peakLevel(samples) >= 0.01 else { DispatchQueue.main.async { completion(.success("")) }; return }
        queue.async {
            do {
                let text = try FoundryEngine.request(samples: samples, resource: self.resource, model: self.model)
                DispatchQueue.main.async { completion(.success(text)) }
            } catch {
                trace("foundry chunk failed, using Phonon-2: %@", error.localizedDescription)
                DispatchQueue.main.async {
                    self.onFallback(error.localizedDescription)
                    self.fallback.transcribe(samples, completion: completion)
                }
            }
        }
    }

    /// One transcription call, retried on 429 and 5xx (1 s, then 3 s). Throws with a readable reason otherwise.
    static func request(samples: [Float], resource: String, model: String) throws -> String {
        let boundary = "sayso-\(UUID().uuidString)"
        let body = FoundryConfig.multipart(wav: FoundryConfig.wav(samples), definition: FoundryConfig.definition(model: model), boundary: boundary)
        var lastError = ""
        for (attempt, delay) in [0.0, 1.0, 3.0].enumerated() {
            if delay > 0 { Thread.sleep(forTimeInterval: delay) }
            var req = URLRequest(url: FoundryConfig.transcribeURL(resource: resource))   // AzureGate
            req.httpMethod = "POST"
            req.setValue("Bearer \(try AzureCLI.token(scope: AzureCLI.speechScope))", forHTTPHeaderField: "Authorization")
            req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            req.httpBody = body
            let (status, data) = try AzureGate.send(req)
            if status == 200 {
                guard let text = FoundryConfig.transcript(fromResponse: data) else {
                    throw NSError(domain: "Sayso", code: 24, userInfo: [NSLocalizedDescriptionKey: "Unexpected response from Azure Speech."])
                }
                return text
            }
            lastError = FoundryConfig.errorReason(status: status, body: data)
            guard status == 429 || status >= 500, attempt < 2 else { break }
        }
        throw NSError(domain: "Sayso", code: 25, userInfo: [NSLocalizedDescriptionKey: lastError])
    }
}

/// "Look up models": finds the resource with Azure Resource Graph (all subscriptions the CLI login can see), checks its kind,
/// region and custom subdomain against Microsoft's documented MAI-Transcribe availability, then probes each candidate model
/// with one second of silence to confirm that this login can really use it.
enum FoundryDiscovery {
    struct Resource { let name: String, kind: String, location: String, subdomain: String }
    struct ModelStatus: Identifiable { let name: String, note: String, available: Bool, detail: String; var id: String { name } }
    struct Report { let resource: Resource?; let models: [ModelStatus]; let problem: String? }

    /// Runs the whole lookup off the main thread and reports on the main queue.
    static func lookUp(_ input: String, completion: @escaping (Report) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let report = run(input)
            DispatchQueue.main.async { completion(report) }
        }
    }

    static func run(_ input: String) -> Report {
        guard let name = FoundryConfig.resourceName(from: input) else {
            return Report(resource: nil, models: [], problem: "Enter a resource name or its URL, like https://my-resource.cognitiveservices.azure.com.")
        }
        let resource: Resource
        do {
            guard let found = try find(name) else {
                return Report(resource: nil, models: [], problem: "No Azure AI resource named \u{201C}\(name)\u{201D} in the subscriptions your Azure CLI login can see.")
            }
            resource = found
        } catch { return Report(resource: nil, models: [], problem: error.localizedDescription) }

        var problems: [String] = []
        if !FoundryConfig.kinds.contains(resource.kind.lowercased()) { problems.append("It is a \(resource.kind) resource; MAI-Transcribe needs an AI Foundry (AIServices) or Speech resource.") }
        if resource.subdomain.isEmpty { problems.append("It has no custom subdomain, which Microsoft Entra sign-in requires.") }
        if !FoundryConfig.regions.contains(resource.location.lowercased()) {
            problems.append("Its region, \(resource.location), is not one where Microsoft offers MAI-Transcribe (\(FoundryConfig.regions.sorted().joined(separator: ", "))).")
        }
        guard problems.isEmpty else { return Report(resource: resource, models: [], problem: problems.joined(separator: " ")) }

        let silence = [Float](repeating: 0, count: 16_000)
        let models = FoundryConfig.models.map { m -> ModelStatus in
            do {
                _ = try FoundryEngine.request(samples: silence, resource: resource.subdomain, model: m.name)
                return ModelStatus(name: m.name, note: m.note, available: true, detail: "Available")
            } catch { return ModelStatus(name: m.name, note: m.note, available: false, detail: error.localizedDescription) }
        }
        return Report(resource: resource, models: models, problem: models.contains { $0.available } ? nil : "No MAI-Transcribe model answered for this resource.")
    }

    /// Azure Resource Graph query by account name or custom subdomain.
    static func find(_ name: String) throws -> Resource? {
        let query = """
        resources | where type =~ 'microsoft.cognitiveservices/accounts' and (name =~ '\(name)' or tostring(properties.customSubDomainName) =~ '\(name)') \
        | project name, kind, location, subdomain = tostring(properties.customSubDomainName) | take 1
        """
        var req = URLRequest(url: URL(string: "https://management.azure.com/providers/Microsoft.ResourceGraph/resources?api-version=2021-03-01")!)   // AzureGate
        req.httpMethod = "POST"
        req.setValue("Bearer \(try AzureCLI.token(scope: AzureCLI.managementScope))", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["query": query])
        let (status, data) = try AzureGate.send(req)
        guard status == 200 else { throw NSError(domain: "Sayso", code: 26, userInfo: [NSLocalizedDescriptionKey: "Resource lookup failed: \(FoundryConfig.errorReason(status: status, body: data))"]) }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = json["data"] as? [[String: Any]], let row = rows.first else { return nil }
        return Resource(name: row["name"] as? String ?? name, kind: row["kind"] as? String ?? "", location: row["location"] as? String ?? "",
                        subdomain: (row["subdomain"] as? String ?? "").lowercased())
    }
}
