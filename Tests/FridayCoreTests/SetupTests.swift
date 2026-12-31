import Foundation
import Testing

@testable import FridayCore

@Suite struct SetupTests {
    func script(_ body: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("claude")
        try ("#!/bin/sh\ncd '\(folder.path)'\n" + body).write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return file
    }
    let environment = ["PATH": "/usr/bin:/bin", "ANTHROPIC_API_KEY": "secret"]

    @Test func readsTheStatus() async throws {
        #expect(await ClaudeSetup.isSignedIn(executable: try script(#"echo '{"loggedIn": true}'"#), environment: environment))
        #expect(await !ClaudeSetup.isSignedIn(executable: try script(#"echo '{"loggedIn": false}'"#), environment: environment))
        #expect(await !ClaudeSetup.isSignedIn(executable: try script("exit 1"), environment: environment))
    }

    @Test func anAPIKeyDoesNotCountAsSignedIn() async throws {
        let claude = try script(#"[ -n "$ANTHROPIC_API_KEY" ] && echo '{"loggedIn": true}' || echo '{"loggedIn": false}'"#)
        #expect(await !ClaudeSetup.isSignedIn(executable: claude, environment: environment))
    }

    @Test func signsIn() async throws {
        let claude = try script(#"""
            if [ "$2" = login ]; then touch done; else [ -f done ] && echo '{"loggedIn": true}' || echo '{"loggedIn": false}'; fi
            """#)
        #expect(await !ClaudeSetup.isSignedIn(executable: claude, environment: environment))
        #expect(await ClaudeSetup.signIn(executable: claude, environment: environment))
    }

    @Test func givesUpWaiting() async throws {
        let result = await ClaudeSetup.run(try script("exec sleep 20"), [], environment: environment, limit: 0.3)
        #expect(!result.succeeded)
    }
}
