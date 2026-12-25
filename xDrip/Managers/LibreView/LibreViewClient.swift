import Foundation

enum LibreViewError: Error, Equatable {
    case unsupportedCountry
    case signInRejected(reason: String)
    case sessionExpired
    case uploadRejected(reason: String)
    case serverUnavailable(httpStatus: Int)
    case invalidResponse
}

struct LibreViewCredentials: Codable, Equatable {
    let email: String
    let password: String
    let deviceIdentifier: String
}

struct LibreViewSession: Equatable {
    let serverURL: URL
    let userToken: String
}

final class LibreViewClient: NSObject, URLSessionTaskDelegate {
    private struct Configuration: Decodable { let newYuUrl: URL }

    private struct Reply: Decodable {
        struct Result: Decodable { let UserToken: String? }
        let status: Int
        let reason: String?
        let result: Result?

        enum CodingKeys: String, CodingKey { case status, reason, result }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            status = try container.decode(Int.self, forKey: .status)
            reason = try? container.decode(String.self, forKey: .reason)
            result = try? container.decode(Result.self, forKey: .result)
        }
    }

    private static let successStatus = 0
    private static let trustedServerDomain = ".libreview.io"
    private static let requestTimeout: TimeInterval = 30

    private let sessionConfiguration: URLSessionConfiguration
    private lazy var session = URLSession(configuration: sessionConfiguration, delegate: self, delegateQueue: nil)

    init(sessionConfiguration: URLSessionConfiguration = .ephemeral) {
        sessionConfiguration.timeoutIntervalForRequest = Self.requestTimeout
        self.sessionConfiguration = sessionConfiguration
    }

    func signIn(_ credentials: LibreViewCredentials, countryCode: String) async throws -> LibreViewSession {
        let serverURL = try await serverURL(countryCode: countryCode)
        var reply = try await requestSignIn(credentials, serverURL: serverURL, takesOverDevice: false)
        if reply.reason?.contains("wrongDeviceForUser") == true {
            reply = try await requestSignIn(credentials, serverURL: serverURL, takesOverDevice: true)
        }
        guard reply.status == Self.successStatus else { throw LibreViewError.signInRejected(reason: Self.describe(reply)) }
        guard let userToken = reply.result?.UserToken, !userToken.isEmpty else { throw LibreViewError.invalidResponse }
        return LibreViewSession(serverURL: serverURL, userToken: userToken)
    }

    func upload(_ batch: LibreViewBatch, session: LibreViewSession, device: LibreViewPayload.Device) async throws {
        let body = LibreViewPayload.measurements(batch, userToken: session.userToken, device: device)
        let reply = try await post(body, to: session.serverURL.appendingPathComponent("api/measurements"))
        guard reply.status != Self.successStatus else { return }
        if let reason = reply.reason?.lowercased(), reason.contains("wrongdevice") || reason.contains("invalid session") {
            throw LibreViewError.sessionExpired
        }
        throw LibreViewError.uploadRejected(reason: Self.describe(reply))
    }

    private func serverURL(countryCode: String) async throws -> URL {
        let country = countryCode.uppercased()
        guard country.count == 2, country.allSatisfy({ $0.isASCII && $0.isLetter }),
              let url = URL(string: "https://fsll.freestyleserver.com/Payloads/Mobile/FSLibreLink/Android/Config/FSLibreLink_Android_2.10_\(country)_config.json")
        else { throw LibreViewError.unsupportedCountry }

        let (data, response) = try await session.data(from: url)
        let httpStatus = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard httpStatus < 500 else { throw LibreViewError.serverUnavailable(httpStatus: httpStatus) }
        guard httpStatus == 200, let configuration = try? JSONDecoder().decode(Configuration.self, from: data) else {
            throw LibreViewError.unsupportedCountry
        }
        guard configuration.newYuUrl.scheme == "https", configuration.newYuUrl.host?.hasSuffix(Self.trustedServerDomain) == true else {
            throw LibreViewError.invalidResponse
        }
        return configuration.newYuUrl
    }

    private func requestSignIn(_ credentials: LibreViewCredentials, serverURL: URL, takesOverDevice: Bool) async throws -> Reply {
        let body = LibreViewPayload.signIn(
            email: credentials.email,
            password: credentials.password,
            deviceIdentifier: credentials.deviceIdentifier,
            takesOverDevice: takesOverDevice
        )
        return try await post(body, to: serverURL.appendingPathComponent("api/nisperson/getauthentication"))
    }

    private func post(_ body: [String: Any], to url: URL) async throws -> Reply {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: request)
        let httpStatus = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard httpStatus == 200 else { throw LibreViewError.serverUnavailable(httpStatus: httpStatus) }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else { throw LibreViewError.invalidResponse }
        return reply
    }

    private static func describe(_ reply: Reply) -> String {
        [String(reply.status), reply.reason].compactMap { $0 }.joined(separator: " ")
    }

    // The request body holds the password and health data, so it must not follow a redirect to another server.
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
