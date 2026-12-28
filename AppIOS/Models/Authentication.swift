import Foundation

enum UserRole: String, Codable, Equatable, Sendable {
    case admin
    case member

    var displayName: String { rawValue.capitalized }
}

struct PublicUser: Codable, Equatable, Sendable {
    var id: UUID
    var email: String
    var name: String
    var role: UserRole
    var disabled: Bool
    var createdAt: Date
    var lastLoginAt: Date?
    var sharedAccounts: Bool?
    var workstation: Bool?
    var ownWorkspace: Bool?
}

struct Me: Codable, Equatable, Sendable {
    var user: PublicUser?
    var via: String
    var name: String
    var role: UserRole
}
