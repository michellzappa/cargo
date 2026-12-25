import Foundation

/// The one way Cargo calls the IMDb GraphQL API: the watchlist import and the rating histogram.
enum IMDbGraphQLClient {
    struct ClientError: Error {
        let message: String
    }

    private struct GraphQLError: Decodable {
        let message: String
    }

    private struct Response<Payload: Decodable>: Decodable {
        let data: Payload?
        let errors: [GraphQLError]?
    }

    private static let endpoint = URL(string: "https://api.graphql.imdb.com/")!

    static func request<Payload: Decodable>(
        query: String,
        variables: [String: any Sendable],
        timeout: TimeInterval = 60
    ) async throws -> Payload {
        var request = URLRequest(url: endpoint, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Cargo/0.3", forHTTPHeaderField: "User-Agent")
        request.setValue("imdb-web-next", forHTTPHeaderField: "x-imdb-client-name")
        request.setValue("https://www.imdb.com/", forHTTPHeaderField: "Origin")
        request.httpBody = try JSONSerialization.data(
            withJSONObject: ["query": query, "variables": variables]
        )

        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw ClientError(message: "HTTP \(status)")
        }
        let decoded = try JSONDecoder().decode(Response<Payload>.self, from: data)
        if let message = decoded.errors?.first?.message {
            throw ClientError(message: message)
        }
        guard let payload = decoded.data else {
            throw ClientError(message: "IMDb returned no data")
        }
        return payload
    }
}
