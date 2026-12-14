import Foundation

/// A remote MCP server the companion may use: Claude calls its tools itself.
struct Connection: Codable, Identifiable, Equatable {
    var name: String
    var url: String
    /// Sent as the Bearer token, for servers that ask for one.
    var token: String?
    var isOn = true

    var id: String { name }
}

/// The connected services, in a file only the user can read: it holds their tokens.
enum Connections {
    static let fileURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/tellyou/connections.json")

    static var all: [Connection] {
        (try? JSONDecoder().decode([Connection].self, from: Data(contentsOf: fileURL))) ?? []
    }

    static func save(_ connections: [Connection]) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(connections) else { return }
        FileManager.default.createFile(atPath: fileURL.path, contents: data, attributes: [.posixPermissions: 0o600])
        log("connections saved: \(connections.map { "\($0.name) \($0.isOn ? "on" : "off")" }.joined(separator: ", "))")
    }

    /// A name the API takes as a server's identifier: Latin letters, digits and hyphens.
    static func identifier(for name: String) -> String {
        let latin = name.applyingTransform(.toLatin, reverse: false)?.applyingTransform(.stripDiacritics, reverse: false) ?? name
        let slug = latin.lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" }
        return String(slug).split(separator: "-").joined(separator: "-")
    }

    enum Health { case checking, ok, rejected, silent }

    /// Asks the server to introduce itself, the way an MCP client starts: the token is
    /// checked by the server, not by the form.
    static func check(_ connection: Connection) async -> Health {
        guard let url = URL(string: connection.url) else { return .silent }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        if let token = connection.token, !token.isEmpty { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "id": 1, "method": "initialize",
            "params": [
                "protocolVersion": "2025-06-18", "capabilities": [String: Any](),
                "clientInfo": ["name": "tellyou", "version": "1"],
            ],
        ])
        guard let (_, response) = try? await URLSession.shared.data(for: request),
              let status = (response as? HTTPURLResponse)?.statusCode else { return .silent }
        if (200..<300).contains(status) { return .ok }
        return status == 401 || status == 403 ? .rejected : .silent
    }
}
