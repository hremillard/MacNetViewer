import XCTest
import TrafficCore
import CryptoKit
@testable import MacNetViewer

final class AnalyzerTests: XCTestCase {
    private func snapshot() throws -> TrafficSnapshot {
        var sampler = Sampler()
        let csv = """
        ,interface,state,bytes_in,bytes_out,
        PrivateApp.77221,,,0,0,
        tcp4 10.0.0.9:12345<->8.8.8.8:443,en0,Established,111,11,
        Other.77222,,,0,0,
        tcp4 10.0.0.9:12346<->1.1.1.1:23,en0,Established,222,22,
        udp4 10.0.0.9:12347<->127.0.0.1:53,lo0,,100,100,
        """
        let flows = try XCTUnwrap(sampler.ingest(csv, time: 1) { pid, name in
            ProcessIdentity(pid: pid, name: name, path: "/private/UserName/" + name)
        })
        return TrafficSnapshot(date: Date(), interface: "en0", applications: TrafficReport(flows: flows).apps,
                               flaggedOnly: false)
    }

    func testSnapshotUsesAliasesOmitsIdentifiersAndKeepsOnlyFlaggedSockets() throws {
        let snapshot = try snapshot()
        let all = snapshot.review(catalogs: Catalogs(), onlyFlags: false)
        XCTAssertEqual(all.apps.count, 2)
        XCTAssertEqual(all.apps.first?.localName, "Other")
        XCTAssertEqual(all.apps.first?.samples.count, 2)
        let flagged = snapshot.review(catalogs: Catalogs(), onlyFlags: true)
        XCTAssertEqual(flagged.apps.count, 1)
        XCTAssertEqual(flagged.apps.first?.sockets, 1)
        XCTAssertEqual(flagged.apps.first?.samples.first?.remotePort, 23)
        XCTAssertFalse(flagged.apps[0].samples[0].flags.isEmpty)
        XCTAssertFalse(flagged.preview.contains("12347"))
        for secret in ["77221", "77222", "PrivateApp", "UserName", "Other", "/private", "en0",
                       "8.8.8.8", "1.1.1.1", "127.0.0.1", "10.0.0.9"] {
            XCTAssertFalse(all.preview.contains(secret))
        }
        let request = try ChatGPTReview.request(payload: flagged.preview, model: "model", access: "fake-token")
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(body["store"] as? Bool, false)
        XCTAssertEqual(body["stream"] as? Bool, true)
        XCTAssertEqual((body["input"] as? [[String: String]])?.first?["content"], flagged.preview)
        XCTAssertFalse(String(decoding: request.httpBody!, as: UTF8.self).contains("fake-token"))
        XCTAssertNil(body["tools"])
    }

    func testProductMatchingAndUncertainVersion() throws {
        let json = """
        {"timestamp":"2026-01-03T00:00:00","vulnerabilities":[{"cve":{
        "id":"CVE-2026-12345","published":"2026-01-02","descriptions":[{"lang":"en","value":"Example"}],
        "configurations":[{"nodes":[{"cpeMatch":[
        {"vulnerable":true,"criteria":"cpe:2.3:a:vendor:sample_app:*:*:*:*:*:*:*:*",
         "versionStartIncluding":"2.1","versionEndExcluding":"2.10"},
        {"vulnerable":false,"criteria":"cpe:2.3:a:vendor:other:*:*:*:*:*:*:*:*"},
        {"vulnerable":true,"criteria":"cpe:2.3:a:vendor:other:*:*:*:*:*:windows:*:*"}
        ]}]},{"operator":"AND","nodes":[
        {"cpeMatch":[{"vulnerable":true,"criteria":"cpe:2.3:a:vendor:other:*:*:*:*:*:*:*:*"}]},
        {"cpeMatch":[{"vulnerable":false,"criteria":"cpe:2.3:o:google:android:-:*:*:*:*:*:*:*"}]}
        ]}]}}]}
        """
        let feed = try AdvisoryFeed.nvd(Data(json.utf8))
        XCTAssertEqual(feed.matches("Vendor Sample App", version: "2.9").first?.id, "CVE-2026-12345")
        XCTAssertTrue(feed.matches("Other", version: nil).isEmpty)
        XCTAssertTrue(feed.matches("Sample", version: "2.9").isEmpty)
        XCTAssertTrue(feed.matches("Sample App", version: "2.10").isEmpty)
        XCTAssertTrue(feed.matches("Sample App", version: "2.0").isEmpty)
        let match = try XCTUnwrap(feed.matches("Sample App", version: nil).first)
        XCTAssertNil(match.versions?.includes("2.1beta"))
        XCTAssertEqual(match.versions?.includes("2.1"), true)
        XCTAssertThrowsError(try AdvisoryFeed.gunzip(Data("not gzip".utf8)))
    }

    func testFlaggedDashboardScopeCannotBeWidened() throws {
        let source = try snapshot()
        let restricted = TrafficSnapshot(date: source.date, interface: source.interface,
                                         applications: source.applications, flaggedOnly: true)
        let review = restricted.review(catalogs: Catalogs(), onlyFlags: false)
        XCTAssertTrue(review.flaggedOnly)
        XCTAssertEqual(review.apps.count, 1)
        XCTAssertEqual(review.apps.first?.samples.count, 1)
        XCTAssertEqual(review.apps.first?.samples.first?.peer, "public")
    }

    func testBoundedReviewPrioritizesFlags() throws {
        var sampler = Sampler()
        var csv = ",interface,state,bytes_in,bytes_out,\n"
        for index in 1...40 {
            csv += "App\(index).\(index),,,0,0,\n"
            for port in 1000...1006 {
                csv += "tcp4 10.0.0.9:\(port)<->1.1.1.1:443,en0,Established,222,22,\n"
            }
        }
        csv += "tcp4 10.0.0.9:12345<->1.1.1.1:23,en0,Established,222,22,\n"
        let flows = try XCTUnwrap(sampler.ingest(csv, time: 1) { ProcessIdentity(pid: $0, name: $1) })
        let source = TrafficSnapshot(date: Date(), interface: "en0", applications: TrafficReport(flows: flows).apps,
                                     flaggedOnly: false)
        let review = source.review(catalogs: Catalogs(), onlyFlags: false)
        XCTAssertEqual(review.totalApps, 40)
        XCTAssertEqual(review.apps.count, 30)
        XCTAssertEqual(review.apps.first?.localName, "App40")
        XCTAssertEqual(review.apps.first?.samples.first?.remotePort, 23)
        XCTAssertTrue(review.apps.allSatisfy { $0.samples.count == 5 })
    }

    func testKEVMatchesOnlyByNameAndRejectsInvalidIDs() throws {
        let json = """
        {"dateReleased":"2026-01-03","vulnerabilities":[
        {"cveID":"CVE-2026-1111","vendorProject":"Example","product":"Other","dateAdded":"2026-01-02","vulnerabilityName":"A"},
        {"cveID":"CVE-2026-1112","vendorProject":"Example","product":"Other","dateAdded":"2026-01-03","vulnerabilityName":"B"},
        {"cveID":"../bad","vendorProject":"Example","product":"Other","dateAdded":"2026-01-04","vulnerabilityName":"C"}]}
        """
        let feed = try AdvisoryFeed.kev(Data(json.utf8))
        let review = try snapshot().review(catalogs: Catalogs(kev: feed), onlyFlags: false)
        XCTAssertEqual(review.apps[0].advisories.map(\.id), ["CVE-2026-1112", "CVE-2026-1111"])
        XCTAssertTrue(review.apps[1].advisories.isEmpty)
        XCTAssertThrowsError(try AdvisoryFeed.kev(Data("{}".utf8)))
    }

    func testCallbackAndPKCE() throws {
        let attempt = AuthorizationAttempt(client: nil, hostID: "test")
        let redirect = "http://127.0.0.1:5000/auth/callback"
        let params = URLComponents(url: attempt.authorize(redirect: redirect), resolvingAgainstBaseURL: false)!.queryItems!
        XCTAssertEqual(params.first { $0.name == "code_challenge" }?.value,
                       Data(SHA256.hash(data: Data(attempt.verifier.utf8))).base64URL)
        XCTAssertEqual(params.first { $0.name == "redirect_uri" }?.value, redirect)
        let target = "/auth/callback?code=example&state=" + attempt.state
        XCTAssertThrowsError(try attempt.grant(target: target, redirect: redirect))
        XCTAssertThrowsError(try attempt.grant(target: target + "&client_id=dynamic_agent_client", redirect: redirect))
        XCTAssertThrowsError(try attempt.grant(target: target + "&client_id=one&state=other", redirect: redirect))
        XCTAssertThrowsError(try attempt.grant(target: target + "&client_id=one&error=access_denied", redirect: redirect))
        XCTAssertEqual(try attempt.grant(target: target + "&client_id=one", redirect: redirect).client, "one")
        let returning = AuthorizationAttempt(client: "one", hostID: "test")
        XCTAssertThrowsError(try returning.grant(target: target, redirect: redirect))
        let other = "/auth/callback?code=example&state=" + returning.state
        XCTAssertThrowsError(try returning.grant(target: other + "&client_id=two", redirect: redirect))
        XCTAssertEqual(try returning.grant(target: other, redirect: redirect).client, "one")
    }

    func testRejectsUnverifiedIdentity() throws {
        let claims = Data(#"{"iss":"https://auth.openai.com","sub":"subject","aud":"one","exp":4102444800,"nonce":"n"}"#.utf8)
        XCTAssertEqual(try OpenAIIdentity.validate(claims, client: "one", nonce: "n").sub, "subject")
        XCTAssertThrowsError(try OpenAIIdentity.validate(claims, client: "two", nonce: "n"))
        XCTAssertThrowsError(try OpenAIIdentity.validate(claims, client: "one", nonce: "wrong"))
        let unsigned = Data(#"{"alg":"none","kid":"k"}"#.utf8).base64URL + "." + claims.base64URL + "."
        XCTAssertThrowsError(try OpenAIIdentity.verify(unsigned, jwks: Data(#"{"keys":[]}"#.utf8), client: "one", nonce: "n"))
    }

    func testStreamingRequiresCompletionAndKnownReferences() throws {
        var parser = ChatGPTReview()
        let delta = #"data: {"type":"response.output_text.delta","delta":"Review CVE-2026-1234"}"#
        let done = #"data: {"type":"response.completed"}"#
        XCTAssertNil(try parser.read(delta, allowed: []))
        XCTAssertThrowsError(try parser.read(done, allowed: []))
        XCTAssertEqual(try parser.read(done, allowed: ["CVE-2026-1234"]), "Review CVE-2026-1234")
        XCTAssertThrowsError(try parser.read(#"data: {"type":"response.failed"}"#, allowed: []))
        XCTAssertThrowsError(try parser.read(#"data: {"type":"response.incomplete"}"#, allowed: []))
        XCTAssertThrowsError(try parser.read("data: [DONE]", allowed: []))
    }
}
