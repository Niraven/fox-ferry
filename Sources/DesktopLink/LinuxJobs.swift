import Foundation

struct LinuxJobPreset: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let name: String
}

enum LinuxJobState: String, Decodable, Sendable {
    case queued
    case running
    case cancelling
    case succeeded
    case failed
    case cancelled

    var isActive: Bool { self == .queued || self == .running || self == .cancelling }
    var canCancel: Bool { self == .queued || self == .running }

    var label: String {
        switch self {
        case .queued: "Queued"
        case .running: "Running"
        case .cancelling: "Cancelling"
        case .succeeded: "Succeeded"
        case .failed: "Failed"
        case .cancelled: "Cancelled"
        }
    }
}

struct LinuxJob: Decodable, Identifiable, Equatable, Sendable {
    let id: String
    let project: String
    let preset: String
    let title: String
    let state: LinuxJobState
    let updatedAt: TimeInterval
    let exitCode: Int?
    let elapsedMs: Int?
    let artifactName: String?
    let artifactError: String?
    let error: String?

    private enum CodingKeys: String, CodingKey {
        case id, project, preset, title, state, updatedAt, exitCode, elapsedMs, artifactName, artifactError, error
        case artifactNote
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        project = try container.decode(String.self, forKey: .project)
        preset = try container.decode(String.self, forKey: .preset)
        title = try container.decode(String.self, forKey: .title)
        state = try container.decode(LinuxJobState.self, forKey: .state)
        updatedAt = try container.decode(TimeInterval.self, forKey: .updatedAt)
        exitCode = try container.decodeIfPresent(Int.self, forKey: .exitCode)
        elapsedMs = try container.decodeIfPresent(Int.self, forKey: .elapsedMs)
        artifactName = try container.decodeIfPresent(String.self, forKey: .artifactName)
        artifactError = try container.decodeIfPresent(String.self, forKey: .artifactError)
            ?? container.decodeIfPresent(String.self, forKey: .artifactNote)
        error = try container.decodeIfPresent(String.self, forKey: .error)
    }
}
