import Foundation

/// The server supplies workflow filenames on iOS. macOS and demo mode keep the original defaults.
public struct DispatchableWorkflow: RawRepresentable, Hashable, CaseIterable, Sendable, Codable, Identifiable {
    public let rawValue: String
    public init?(rawValue: String) {
        guard rawValue.range(of: #"^[A-Za-z0-9_.-]+\.ya?ml$"#, options: .regularExpression) != nil else { return nil }
        self.rawValue = rawValue
    }
    private init(knownFileName: String) {
        rawValue = knownFileName
    }
    public static let update = Self(knownFileName: "update.yml")
    public static let terraform = Self(knownFileName: "terraform.yml")
    public static let clean = Self(knownFileName: "clean.yml")
    public static let allCases = [update, terraform, clean]

    public var id: String { rawValue }
    public var fileName: String { rawValue }

    public var displayName: String {
        switch self {
        case .update: "Update"
        case .terraform: "Terraform"
        case .clean: "Clean"
        default: (fileName as NSString).deletingPathExtension
        }
    }

    public var summary: String {
        switch self {
        case .update: "Ansible across all hosts"
        case .terraform: "Plan and apply all three roots"
        case .clean: "Prune Docker and system files"
        default: fileName
        }
    }
}
