import Foundation
import RFBProtocol
import RFBTransport

/// Gets the public key that a server shows, without a login.
public enum ServerKey {
    /// For everything after the connection is up; `TCPConnection` limits that itself.
    static let answerSeconds = 15.0

    /// Thrown by the key check, so that `PinnedConnection` lets nothing more out.
    private struct Offered: Error { let der: Data }

    public static func fetch(from profile: Profile) async throws -> Data {
        do {
            return try await fetch(over: TCPConnection(host: profile.host, port: profile.port))
        } catch {
            throw ToolError("No key came from \(profile.server): \(error.localizedDescription)")
        }
    }

    static func fetch(over base: any RFBConnection, seconds: Double = answerSeconds) async throws -> Data {
        let connection = PinnedConnection(base: base) { throw Offered(der: $0) }
        let result: Result<Data, any Error>
        do {
            try await connection.connect()
            result = .success(try await askForKey(connection, seconds: seconds))
        } catch {
            result = .failure(error)
        }
        await connection.close()
        return try result.get()
    }

    private static func askForKey(_ connection: PinnedConnection, seconds: Double) async throws -> Data {
        let clock = ContinuousClock()
        let end = clock.now + .seconds(seconds)
        // Closing ends a read that waits, also when bytes trickle in.
        let limit = Task {
            try await clock.sleep(until: end)
            await connection.close()
        }
        defer { limit.cancel() }
        do {
            let version = try ProtocolVersion(data: await connection.read(exactly: ProtocolVersion.wireSize))
            guard version.isAtLeast(.v3_7) else { throw VNCProtocolError.unsupportedVersion }
            let answer = version.isApple ? version : version.isAtLeast(.v3_8) ? .v3_8 : .v3_7
            try await connection.send(answer.wireBytes())

            let count = Int(try await connection.read(exactly: 1).first ?? 0)
            guard count > 0 else { throw ToolError("The server refused the connection.") }
            guard try await connection.read(exactly: count).contains(SecurityType.macAuthentication.rawValue) else {
                throw ToolError("The server does not offer security type 33, the only one that is used here.")
            }
            try await connection.send(PinnedConnection.keyRequest)
        } catch let offered as Offered {
            return offered.der
        } catch {
            if clock.now >= end { throw ToolError("The server did not show its key in \(Int(seconds)) s.") }
            throw error
        }
        throw VNCProtocolError.unexpectedMessage
    }
}
