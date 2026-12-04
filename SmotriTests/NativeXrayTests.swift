import Foundation
import Testing
@testable import Smotri

@MainActor
struct NativeXrayTests {
    private func uri(_ name: String, host: String = "node.example.test") -> String {
        var parts = URLComponents()
        parts.scheme = "vless"
        parts.host = host
        parts.port = 443
        parts.user = "00000000-0000-4000-8000-000000000001"
        parts.queryItems = [URLQueryItem(name: "type", value: "tcp"), .init(name: "security", value: "reality"),
                            .init(name: "fp", value: "chrome"), .init(name: "sni", value: "example.test"),
                            .init(name: "pbk", value: "synthetic")]
        parts.fragment = name
        return parts.string!
    }

    @Test func importsBase64FiltersAndDeduplicates() throws {
        let raw = [uri("Germany"), uri("Germany"), uri("Белые списки", host: "excluded.example.test"),
                   uri("Авто выбор", host: "auto.example.test"), uri("Poland", host: "other.example.test")].joined(separator: "\n")
        let data = Data(Data(raw.utf8).base64EncodedString().utf8)
        let nodes = try NativeXrayConfig.parse(data)
        #expect(nodes.count == 2)
        let config = try #require(JSONSerialization.jsonObject(with: NativeXrayConfig.make(nodes)) as? [String: Any])
        let inbounds = try #require(config["inbounds"] as? [[String: Any]])
        #expect(inbounds.count == 1)
        #expect(inbounds.first?["listen"] as? String == "127.0.0.1")
        #expect(inbounds.first?["port"] as? Int == 17809)
        let routing = try #require(config["routing"] as? [String: Any])
        let rules = try #require(routing["rules"] as? [[String: Any]])
        #expect(rules.first?["domain"] as? [String] == NativeXrayConfig.domains)
        #expect(rules.last?["outboundTag"] as? String == "blocked")
    }

    @Test func importsOnlyNamedJSONOutboundWithoutCopyingOtherSettings() throws {
        let node = try #require(NativeXrayConfig.parse(Data(uri("Germany").utf8)).first)
        let profile: [String: Any] = ["name": "Germany", "outbounds": [node],
                                      "inbounds": [["listen": "0.0.0.0"]], "routing": ["unsafe": true]]
        let excluded: [String: Any] = ["name": "Белый список", "outbounds": [node]]
        let data = try JSONSerialization.data(withJSONObject: [profile, excluded])
        let nodes = try NativeXrayConfig.parse(data)
        #expect(nodes.count == 1)
        #expect(nodes.first?["inbounds"] == nil)
        #expect(nodes.first?["routing"] == nil)
    }

    @Test func refusesInvalidSubscriptionURLAndEmptyProfiles() throws {
        for value in ["http://example.test/a", "https://user@example.test/a", "happ://secret"] {
            #expect(throws: NativeXrayError.self) { try NativeXrayConfig.subscriptionURL(value) }
        }
        #expect(throws: NativeXrayError.self) { try NativeXrayConfig.parse(Data(uri("Белый список").utf8)) }
        #expect(throws: NativeXrayError.self) { try NativeXrayConfig.parse(Data("<html>error</html>".utf8)) }
    }
}
