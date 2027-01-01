import Darwin
import Foundation

/// Evaluates whether a Matomo server URL satisfies Qumara's transport security policy.
public enum HostSecurityPolicy: Sendable {
    public enum ValidationResult: Equatable, Sendable {
        case allowed
        case requiresOptInWarning(hostDescription: String)
        case blocked(reason: String)
    }

    private enum HostKind {
        case localOrPrivate(description: String)
        /// `*.ts.net` MagicDNS names and raw Tailscale IPs in 100.64.0.0/10 and fd7a:115c:a1e0::/48.
        case tailscale(description: String)
        case publicHost
    }

    /// Shown when plain HTTP is requested for a public host.
    public static var httpOnlyOnLocalNetworkOrTailscaleReason: String {
        String(localized: "Plain HTTP is only allowed on your local network or Tailscale. Use HTTPS.", bundle: .module)
    }

    /// Validates `url`: HTTPS always; plain HTTP only after the per-profile opt-in, and only to local or
    /// private hosts (localhost, `.local`, single-label names, RFC 1918, link-local, IPv6 loopback/link-local/ULA)
    /// and Tailscale addresses (`100.64.0.0/10`, `fd7a:115c:a1e0::/48`, `*.ts.net`). Public hosts must use HTTPS.
    public static func validate(url: URL, allowInsecureHTTP: Bool) -> ValidationResult {
        guard let scheme = url.scheme?.lowercased(), !scheme.isEmpty else {
            return .blocked(reason: String(localized: "URL is missing a scheme. Use https://.", bundle: .module))
        }

        guard let rawHost = url.host(percentEncoded: false), !rawHost.isEmpty else {
            return .blocked(reason: String(localized: "URL is missing a valid host.", bundle: .module))
        }

        if scheme == "https" {
            return .allowed
        }

        guard scheme == "http" else {
            return .blocked(reason: String(localized: "Unsupported URL scheme '\(scheme)'. Use https://.", bundle: .module))
        }

        let host = normalizeHost(rawHost)
        switch classifyHost(host) {
        case .localOrPrivate(let description), .tailscale(let description):
            return allowInsecureHTTP ? .allowed : .requiresOptInWarning(hostDescription: description)
        case .publicHost:
            return .blocked(reason: httpOnlyOnLocalNetworkOrTailscaleReason)
        }
    }

    private static func normalizeHost(_ rawHost: String) -> String {
        var host = rawHost.lowercased()
        if host.hasPrefix("[") && host.hasSuffix("]") && host.count >= 2 {
            host = String(host.dropFirst().dropLast())
        }
        if let zoneIndex = host.firstIndex(of: "%") {
            host = String(host[..<zoneIndex])
        }
        if host.hasSuffix(".") && host.count > 1 {
            host.removeLast()
        }
        return host
    }

    private static func classifyHost(_ host: String) -> HostKind {
        if let ipv4 = parseIPv4(host) {
            return classifyIPv4(ipv4, host: host)
        }

        if let ipv6 = parseIPv6(host) {
            return classifyIPv6(ipv6, host: host)
        }

        if host == "localhost" {
            return .localOrPrivate(description: "localhost")
        }
        if host.hasSuffix(".local"), host.count > ".local".count {
            return .localOrPrivate(description: String(localized: "mDNS local host (\(host))", bundle: .module))
        }
        if host.hasSuffix(".ts.net"), host.count > ".ts.net".count {
            return .tailscale(description: String(localized: "Tailscale MagicDNS (\(host))", bundle: .module))
        }
        if !host.contains(".") {
            return .localOrPrivate(description: String(localized: "local hostname (\(host))", bundle: .module))
        }

        return .publicHost
    }

    private static func parseIPv4(_ host: String) -> UInt32? {
        var addr = in_addr()
        guard host.withCString({ inet_pton(AF_INET, $0, &addr) }) == 1 else {
            return nil
        }
        return UInt32(bigEndian: addr.s_addr)
    }

    private static func classifyIPv4(_ ip: UInt32, host: String) -> HostKind {
        // 100.64.0.0/10: the CGNAT range Tailscale assigns its node addresses from.
        if (ip & 0xFFC0_0000) == 0x6440_0000 {
            return .tailscale(description: String(localized: "Tailscale IP (\(host))", bundle: .module))
        }
        // 127.0.0.0/8 loopback
        if (ip & 0xFF00_0000) == 0x7F00_0000 {
            return .localOrPrivate(description: String(localized: "loopback IP (\(host))", bundle: .module))
        }
        // 169.254.0.0/16 link-local
        if (ip & 0xFFFF_0000) == 0xA9FE_0000 {
            return .localOrPrivate(description: String(localized: "link-local IP (\(host))", bundle: .module))
        }
        // RFC 1918 private ranges: 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16
        if (ip & 0xFF00_0000) == 0x0A00_0000
            || (ip & 0xFFF0_0000) == 0xAC10_0000
            || (ip & 0xFFFF_0000) == 0xC0A8_0000
        {
            return .localOrPrivate(description: String(localized: "private LAN IP (\(host))", bundle: .module))
        }
        return .publicHost
    }

    private static func parseIPv6(_ host: String) -> in6_addr? {
        var addr = in6_addr()
        guard host.withCString({ inet_pton(AF_INET6, $0, &addr) }) == 1 else {
            return nil
        }
        return addr
    }

    private static func classifyIPv6(_ addr: in6_addr, host: String) -> HostKind {
        let bytes = withUnsafeBytes(of: addr) { Array($0) }
        guard bytes.count == 16 else {
            return .publicHost
        }

        let isLoopback = bytes[0..<15].allSatisfy { $0 == 0 } && bytes[15] == 1
        if isLoopback {
            return .localOrPrivate(description: String(localized: "IPv6 loopback (\(host))", bundle: .module))
        }

        // fe80::/10 link-local
        if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80 {
            return .localOrPrivate(description: String(localized: "IPv6 link-local (\(host))", bundle: .module))
        }

        // fd7a:115c:a1e0::/48: Tailscale's IPv6 node range (inside fc00::/7).
        if bytes[0] == 0xFD && bytes[1] == 0x7A && bytes[2] == 0x11 && bytes[3] == 0x5C
            && bytes[4] == 0xA1 && bytes[5] == 0xE0
        {
            return .tailscale(description: String(localized: "Tailscale IPv6 (\(host))", bundle: .module))
        }

        // fc00::/7 unique local addresses (covers fc00::/8 and fd00::/8)
        if (bytes[0] & 0xFE) == 0xFC {
            return .localOrPrivate(description: String(localized: "IPv6 private local (\(host))", bundle: .module))
        }

        return .publicHost
    }
}
