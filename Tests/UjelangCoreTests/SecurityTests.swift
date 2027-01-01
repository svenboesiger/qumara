import Foundation
import Testing
@testable import UjelangCore

@Suite("Security Foundations")
struct SecurityTests {
    @Test func redactorStripsQueryHeaderRawAndPercentEncodedTokens() {
        let secret = "abc+123/xyz=99&ok"
        let encoded = "abc%2B123%2Fxyz%3D99%26ok"
        let input = "GET https://m.example/index.php?token_auth=oldtok Authorization: Bearer bear123 raw=\(secret) enc=\(encoded)"
        let out = TokenRedactor.redact(input, knownTokens: [secret])
        #expect(!out.contains("oldtok"))
        #expect(!out.contains("bear123"))
        #expect(!out.contains(secret))
        #expect(!out.contains(encoded))
        #expect(out.contains("token_auth=[REDACTED]"))
        #expect(out.contains("Authorization: Bearer [REDACTED]"))
    }

    @Test func hostPolicyAllowsHTTPSByDefault() {
        let url = URL(string: "https://tracking.example.com")!
        #expect(HostSecurityPolicy.validate(url: url, allowInsecureHTTP: false) == .allowed)
    }

    @Test func hostPolicyAllowsHTTPOnlyOnLocalNetworkOrTailscale() {
        // Local network and Tailscale: need the opt-in, allowed with it.
        let localOrTailscale = [
            "http://100.64.0.1",
            "http://100.127.255.254",
            "http://100.100.10.5:8080",
            "http://matomo.tailnet.ts.net",
            "http://192.168.1.10",
            "http://localhost",
            "http://nas.local",
            "http://[fd00::1]",
        ]
        for rawURL in localOrTailscale {
            let url = URL(string: rawURL)!
            guard case .requiresOptInWarning = HostSecurityPolicy.validate(url: url, allowInsecureHTTP: false) else {
                Issue.record("Expected opt-in warning for \(rawURL) when insecure HTTP is off")
                continue
            }
            #expect(HostSecurityPolicy.validate(url: url, allowInsecureHTTP: true) == .allowed, "\(rawURL)")
        }

        // Tailscale IPv6 (fd7a:115c:a1e0::/48) is described as Tailscale; just outside it is plain ULA.
        #expect(
            HostSecurityPolicy.validate(url: URL(string: "http://[fd7a:115c:a1e0:ab12::1]")!, allowInsecureHTTP: false)
                == .requiresOptInWarning(hostDescription: "Tailscale IPv6 (fd7a:115c:a1e0:ab12::1)")
        )
        #expect(
            HostSecurityPolicy.validate(url: URL(string: "http://[fd7a:115c:a1e1::1]")!, allowInsecureHTTP: false)
                == .requiresOptInWarning(hostDescription: "IPv6 private local (fd7a:115c:a1e1::1)")
        )
        #expect(HostSecurityPolicy.validate(url: URL(string: "http://[fd7a:115c:a1e0::5]")!, allowInsecureHTTP: true) == .allowed)

        // Public hosts over HTTP are blocked, opt-in or not.
        let blocked = [
            "http://100.128.0.1",
            "http://100.63.255.255",
            "http://tracking.example.com",
        ]
        for rawURL in blocked {
            let url = URL(string: rawURL)!
            for optIn in [false, true] {
                #expect(
                    HostSecurityPolicy.validate(url: url, allowInsecureHTTP: optIn)
                        == .blocked(reason: HostSecurityPolicy.httpOnlyOnLocalNetworkOrTailscaleReason),
                    "\(rawURL) optIn=\(optIn)"
                )
            }
        }

        // All of them pass over HTTPS.
        for rawURL in localOrTailscale + blocked {
            let https = URL(string: rawURL.replacingOccurrences(of: "http://", with: "https://"))!
            #expect(HostSecurityPolicy.validate(url: https, allowInsecureHTTP: false) == .allowed, "\(https)")
        }
    }

    @Test func inMemoryTokenStoreRoundTripsAndDeletes() throws {
        let store = InMemoryTokenStore()
        let id = UUID()
        try store.save(token: "tok-1", for: id)
        #expect(try store.loadToken(for: id) == "tok-1")
        try store.save(token: "tok-2", for: id)
        #expect(try store.loadToken(for: id) == "tok-2")
        try store.deleteToken(for: id)
        #expect(try store.loadToken(for: id) == nil)
    }

    @Test func identifiersMatchGlobalConstraints() {
        #expect(UjelangIdentifiers.appBundleID == "com.mejatto.ujelang")
        #expect(UjelangIdentifiers.widgetBundleID == "com.mejatto.ujelang.widget")
        #expect(UjelangIdentifiers.testsBundleID == "com.mejatto.ujelang.tests")
        #expect(UjelangIdentifiers.appGroupID == "group.com.mejatto.ujelang")
        #expect(UjelangIdentifiers.keychainService == "com.mejatto.ujelang.tokens")
        #expect(UjelangIdentifiers.urlScheme == "qumara")
        #expect(UjelangIdentifiers.keychainAccessGroup(teamPrefix: "K22H79HM8T.") == "K22H79HM8T.com.mejatto.ujelang.shared")
        #expect(UjelangIdentifiers.keychainAccessGroup(teamPrefix: "K22H79HM8T") == "K22H79HM8T.com.mejatto.ujelang.shared")
        #expect(UjelangIdentifiers.teamPrefix(infoValue: "ABCDE12345.") == "ABCDE12345")
        #expect(UjelangIdentifiers.teamPrefix(infoValue: nil) == UjelangIdentifiers.defaultTeamPrefix)
        #expect(UjelangIdentifiers.teamPrefix(infoValue: "") == UjelangIdentifiers.defaultTeamPrefix)
        #expect(UjelangIdentifiers.teamPrefix(infoValue: "$(AppIdentifierPrefix)") == UjelangIdentifiers.defaultTeamPrefix)
    }

    @Test func hostPolicyCoversLocalhostPrivateRangesAndIPv6() {
        let localOrPrivate = [
            "http://localhost:8080",
            "http://matomo",
            "http://127.0.0.1:8080",
            "http://169.254.10.20",
            "http://10.0.0.5",
            "http://172.16.0.1",
            "http://172.31.255.254",
            "http://[::1]:8080",
            "http://[fe80::1]",
            "http://[fc00::1]",
            "http://[fd12:3456::1]",
        ]
        for rawURL in localOrPrivate {
            let url = URL(string: rawURL)!
            guard case .requiresOptInWarning = HostSecurityPolicy.validate(url: url, allowInsecureHTTP: false) else {
                Issue.record("Expected opt-in warning for \(rawURL) when insecure HTTP is off")
                continue
            }
            #expect(HostSecurityPolicy.validate(url: url, allowInsecureHTTP: true) == .allowed, "\(rawURL)")
        }

        let blocked = [
            "http://172.32.0.1",
            "http://100.128.0.1",
            "http://ts.net",
            "http://[2001:db8::1]",
            "ftp://matomo.local",
        ]
        for rawURL in blocked {
            let url = URL(string: rawURL)!
            guard case .blocked = HostSecurityPolicy.validate(url: url, allowInsecureHTTP: true) else {
                Issue.record("Expected \(rawURL) to be blocked")
                continue
            }
        }
    }

    @Test func redactorHandlesCaseInsensitiveBearerAndRawTokenWithAmpersand() {
        let secret = "abc+123/xyz=99&ok"
        let input = "authorization:   bearer   secret-bearer-token token_auth=\(secret)"
        let out = TokenRedactor.redact(input, knownTokens: [secret])
        #expect(!out.contains("secret-bearer-token"))
        #expect(!out.contains(secret))
        #expect(out == "Authorization: Bearer [REDACTED] token_auth=[REDACTED]")
    }

    @Test func redactorStripsFormURLEncodedAndRFC3986TildeAndAsteriskTokens() throws {
        let tokenWithBoth = "secret~a*b +1"
        let formEncoded = "secret%7Ea*b%20%2B1"
        let rfcEncoded = "secret~a%2Ab%20%2B1"
        let tildeOnly = "my~tilde"
        let asteriskOnly = "my*star"

        let text = [
            "raw=\(tokenWithBoth)",
            "form=\(formEncoded)",
            "rfc=\(rfcEncoded)",
            "tilde=\(tildeOnly.replacingOccurrences(of: "~", with: "%7E"))",
            "star=\(asteriskOnly.replacingOccurrences(of: "*", with: "%2A"))",
        ].joined(separator: " ")

        let redacted = TokenRedactor.redact(
            text,
            knownTokens: [tokenWithBoth, tildeOnly, asteriskOnly]
        )
        #expect(!redacted.contains(tokenWithBoth))
        #expect(!redacted.contains(formEncoded))
        #expect(!redacted.contains(rfcEncoded))
        #expect(!redacted.contains("my%7Etilde"))
        #expect(!redacted.contains("my%2Astar"))
        #expect(redacted == "raw=[REDACTED] form=[REDACTED] rfc=[REDACTED] tilde=[REDACTED] star=[REDACTED]")

        let request = try MatomoRequestBuilder.buildRequest(
            baseURL: URL(string: "https://stats.example.com")!,
            token: tokenWithBoth,
            authStyle: .postBody,
            allowInsecureHTTP: false,
            method: "API.getMatomoVersion"
        )
        let body = String(data: try #require(request.httpBody), encoding: .utf8)!
        #expect(body.contains(formEncoded))
        let redactedBody = TokenRedactor.redact(body, knownTokens: [tokenWithBoth])
        #expect(!redactedBody.contains("secret"))
        #expect(!redactedBody.contains("%7E"))
        #expect(redactedBody == "token_auth=[REDACTED]")
    }
}
