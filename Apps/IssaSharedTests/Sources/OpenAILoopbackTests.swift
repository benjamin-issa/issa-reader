#if !os(tvOS)
import Foundation
import IssaAsk
import Testing

@testable import IssaReader_iOS

/// What the sign-in's loopback listener takes for OpenAI's answer.
///
/// The listener itself needs a socket and a browser. Its judgement of a
/// request does not, and is the whole of what decides whether a sign-in ends:
/// the listener answers a 404 and goes on waiting for anything this refuses.
@Suite("The ChatGPT sign-in's loopback listener")
struct OpenAILoopbackTests {
    private static let path = OpenAIOAuth.callbackPath
    private static let state = "st4te-of_this-sign-in"

    private static func callback(_ target: String?, state: String = state) -> URL? {
        OpenAILoopback.callback(target: target, port: 50_123, path: path, state: state)
    }

    @Test("only a request carrying this sign-in's own state is the answer")
    func onlyThisSignInsStateIsTheAnswer() throws {
        let answer = try #require(Self.callback("/auth/callback?code=abc&state=\(Self.state)&client_id=oaiapp_1"))
        #expect(answer.absoluteString == "http://127.0.0.1:50123/auth/callback?code=abc&state=\(Self.state)&client_id=oaiapp_1")
        // What it hands on is what `parseCallback` then reads.
        let parsed = try OpenAIOAuth.parseCallback(url: answer, expectedState: Self.state)
        #expect(parsed == OpenAIOAuth.CallbackResult(code: "abc", clientID: "oaiapp_1"))

        // OpenAI's refusal is an answer too, and carries the state.
        #expect(Self.callback("/auth/callback?error=access_denied&state=\(Self.state)") != nil)
    }

    @Test(
        "anything else is not: the wait goes on",
        arguments: [
            // The path with nothing, which the first request used to end the sign-in with.
            "/auth/callback",
            "/auth/callback?code=abc",
            // Somebody else's state, or a guess at one.
            "/auth/callback?code=abc&state=another-sign-in",
            "/auth/callback?code=abc&state=",
            "/auth/callback?state=another-sign-in&state=st4te-of_this-sign-in",
            // The right state on the wrong path.
            "/?state=st4te-of_this-sign-in",
            "/favicon.ico?state=st4te-of_this-sign-in",
            "/auth/callback/extra?state=st4te-of_this-sign-in",
        ],
    )
    func otherRequestsAreRefused(target: String) {
        #expect(Self.callback(target) == nil)
    }

    @Test("a request that could not be read, or one before the sign-in has a state, is not the answer")
    func unreadableOrTooEarly() {
        #expect(Self.callback(nil) == nil)
        // Before the request exists the listener expects nothing, and a
        // request with an empty state must not match that.
        #expect(Self.callback("/auth/callback?code=abc&state=", state: "") == nil)
        #expect(Self.callback("/auth/callback?code=abc", state: "") == nil)
    }
}
#endif
