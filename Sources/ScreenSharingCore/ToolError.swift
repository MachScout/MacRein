import Foundation

/// An error whose text is meant for the caller of a tool or command.
public struct ToolError: LocalizedError, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}
