import Foundation

enum AdaAPIError: LocalizedError, Equatable {
    case invalidCredentials
    case permissionDenied(String)
    case notFound(String)
    case conflict(String)
    case badRequest(String)
    case server(status: Int, message: String)
    case transport(String)
    case invalidResponse
    case decodingFailed

    var errorDescription: String? {
        switch self {
        case .invalidCredentials:
            String(localized: "This app token is invalid or has been revoked. Enter a new personal app token.")
        case let .permissionDenied(message), let .notFound(message), let .conflict(message), let .badRequest(message):
            message
        case let .server(_, message):
            message
        case let .transport(message):
            message
        case .invalidResponse:
            String(localized: "Ada returned an unexpected response. Check the server address and try again.")
        case .decodingFailed:
            String(localized: "Ada returned data this app version could not read.")
        }
    }
}
