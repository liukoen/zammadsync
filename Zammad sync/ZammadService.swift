import Foundation

struct ZammadTicket: Identifiable, Decodable, Sendable {
    let id: Int
    let number: String
    let title: String
    let stateId: Int

    enum CodingKeys: String, CodingKey {
        case id, number, title
        case stateId = "state_id"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        stateId = try c.decode(Int.self, forKey: .stateId)
        if let n = try? c.decode(Int.self, forKey: .number) {
            number = String(n)
        } else {
            number = try c.decode(String.self, forKey: .number)
        }
    }

    var ticketURL: String { "https://tickets.nsoc.itseqr.net/#ticket/zoom/\(id)" }
    var isOpen: Bool { ![4, 5].contains(stateId) }
}

enum SyncError: LocalizedError {
    case notAuthenticated(Int)
    case apiError(Int)
    case noRemindersAccess
    case decodingError(String, String)

    var errorDescription: String? {
        switch self {
        case .notAuthenticated(let c): "Toegang geweigerd (HTTP \(c)) — log opnieuw in"
        case .apiError(let c): "API fout (HTTP \(c))"
        case .noRemindersAccess: "Geen toegang tot Reminders — check Systeeminstellingen → Privacy"
        case .decodingError(let endpoint, let preview): "JSON fout op \(endpoint): \(preview)"
        }
    }
}

enum ZammadService {
    private static let base = "https://tickets.nsoc.itseqr.net"

    static func closeTicket(id: Int, cookies: [HTTPCookie]) async throws {
        let session = makeSession()
        var request = URLRequest(url: URL(string: "\(base)/api/v1/tickets/\(id)")!)
        request.httpMethod = "PUT"
        request.setValue(cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; "), forHTTPHeaderField: "Cookie")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        // Stuur CSRF token mee als die in de cookies zit (vereist door Rails)
        if let csrf = cookies.first(where: { $0.name.lowercased().contains("csrf") })?.value {
            request.setValue(csrf, forHTTPHeaderField: "X-CSRF-Token")
        }
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["state": "closed"])
        let (_, resp) = try await session.data(for: request)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status) else { throw SyncError.apiError(status) }
    }

    static func validateSession(cookies: [HTTPCookie]) async -> Bool {
        let session = makeSession()
        guard let result = try? await get(session, path: "/api/v1/users/me", cookies: cookies),
              result.1 == 200 else { return false }
        // Controleer of het een echte ingelogde gebruiker is (niet gast)
        struct UserMe: Decodable { let id: Int; let login: String? }
        guard let me = try? JSONDecoder().decode(UserMe.self, from: result.0),
              me.id > 1,          // id 1 = gast/anoniem
              me.login != nil else { return false }
        return true
    }

    static func fetchMyOpenTickets(cookies: [HTTPCookie]) async throws -> [ZammadTicket] {
        let session = makeSession()

        let (meData, meStatus) = try await get(session, path: "/api/v1/users/me", cookies: cookies)
        guard meStatus == 200 else { throw SyncError.notAuthenticated(meStatus) }

        struct UserMe: Decodable { let id: Int }
        let me: UserMe
        do {
            me = try JSONDecoder().decode(UserMe.self, from: meData)
        } catch {
            let preview = String(data: meData, encoding: .utf8).map { String($0.prefix(300)) } ?? "?"
            throw SyncError.decodingError("/api/v1/users/me", preview)
        }

        var comps = URLComponents(string: "\(base)/api/v1/tickets/search")!
        comps.queryItems = [
            URLQueryItem(name: "query", value: "owner_id:\(me.id)"),
            URLQueryItem(name: "per_page", value: "100"),
        ]
        let (data, status) = try await get(session, url: comps.url!, cookies: cookies)
        guard status == 200 else { throw SyncError.apiError(status) }

        let tickets: [ZammadTicket]
        do {
            tickets = try JSONDecoder().decode([ZammadTicket].self, from: data)
        } catch {
            let preview = String(data: data, encoding: .utf8).map { String($0.prefix(300)) } ?? "?"
            throw SyncError.decodingError("/api/v1/tickets/search", preview)
        }

        return tickets.filter { $0.isOpen }
    }

    private static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        // Disable automatic cookie handling so our manual Cookie header isn't overwritten
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        return URLSession(configuration: config)
    }

    private static func get(_ session: URLSession, path: String, cookies: [HTTPCookie]) async throws -> (Data, Int) {
        try await get(session, url: URL(string: "\(base)\(path)")!, cookies: cookies)
    }

    private static func get(_ session: URLSession, url: URL, cookies: [HTTPCookie]) async throws -> (Data, Int) {
        var request = URLRequest(url: url)
        // Build Cookie header manually — bypasses URLSession's domain filtering
        request.setValue(cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; "), forHTTPHeaderField: "Cookie")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, resp) = try await session.data(for: request)
        return (data, (resp as? HTTPURLResponse)?.statusCode ?? 0)
    }
}
