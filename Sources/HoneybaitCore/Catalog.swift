import Foundation

public enum Catalog {
    public static let names = ["id_ed25519.backup", "id_rsa.old", "id_ecdsa.bak", "deploy-key.pem.backup",
        "server-private.key.backup", "tls-private.pem.bak", "age-identity.backup.txt", "gpg-secret-keys.backup.asc",
        "wallet-private-key.export.txt", "wallet-keystore.backup.json", ".env.backup", "wallet-recovery-backup.txt",
        "wallet-passwords-backup.txt", "Login Data.backup.sqlite", "logins.backup.json"]
    public static func defaultDirectory(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent("secrets", isDirectory: true)
    }
    /// Suffix words for a free name when a user's file holds the default name.
    public static let alternativeWords = ["new", "temp", "tmp", "copy", "old", "prev", "orig", "alt",
                                          "local", "saved", "latest", "archive"]
    /// Lists stem-new.ext style names with the stem's own joiner and extensions, so the file still looks like the same export.
    public static func alternatives(for name: String) -> [String] {
        let dot = name.dropFirst().firstIndex(of: ".")
        let stem = dot.map { String(name[..<$0]) } ?? name
        let rest = dot.map { String(name[$0...]) } ?? ""
        let joiners: [String]
        if stem.contains(" ") { joiners = [" ", "-", "_"] }
        else if stem.contains("_") && !stem.contains("-") { joiners = ["_", "-"] }
        else { joiners = ["-", "_"] }
        return alternativeWords.filter { !name.lowercased().contains($0) }.flatMap { word in
            joiners.map { stem + $0 + word + rest }
        }
    }

    /// `distinctive`: content only honeybait writes, such as its fake keys or `.invalid` hosts.
    /// `generic`: a real export can match it, so it counts only with honeybait's record of creating that default.
    public enum Provenance: Sendable { case distinctive, generic }
    public static func provenance(of data: Data, for name: String) -> Provenance? {
        guard let index = names.firstIndex(of: name) else { return nil }
        func matches(_ pattern: String) -> Bool {
            guard let text = String(data: data, encoding: .utf8),
                  let regex = try? NSRegularExpression(pattern: "\\A" + pattern + "\\z") else { return false }
            return regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
        }
        func object(_ value: Any?) -> [String: Any]? { value as? [String: Any] }
        func hex(_ value: Any?, _ count: Int) -> Bool {
            guard let text = value as? String, text.count == count else { return false }
            return text.allSatisfy { "0123456789abcdef".contains($0) }
        }
        func int(_ value: Any?) -> Int? { (value as? NSNumber)?.intValue ?? value as? Int }
        // honeybait writes pretty-printed JSON with nothing around the braces; wallet tools write one line.
        func json() -> [String: Any]? {
            guard data.first == UInt8(ascii: "{"), data.last == UInt8(ascii: "}"),
                  data.contains(UInt8(ascii: "\n")) else { return nil }
            return object(try? JSONSerialization.jsonObject(with: data))
        }
        switch index {
        case 0, 1, 2, 3, 4, 5, 7, 13:
            return (try? content(name, token: "")) == data ? .distinctive : nil
        case 6:
            return matches("AGE-SECRET-KEY-1[QPZRY9X8GF2TVDW0S3JN54KHCE6MUA7L]{58}\\n") ? .generic : nil
        case 8:
            return matches("0x[0-9a-f]{64}\\n") ? .generic : nil
        case 9:
            guard let root = json(),
                  Set(root.keys) == ["address", "crypto", "id", "version"], int(root["version"]) == 3,
                  hex(root["address"], 40), let id = root["id"] as? String, UUID(uuidString: id) != nil, id == id.lowercased(),
                  let crypto = object(root["crypto"]),
                  Set(crypto.keys) == ["cipher", "cipherparams", "ciphertext", "kdf", "kdfparams", "mac"],
                  crypto["cipher"] as? String == "aes-128-ctr", crypto["kdf"] as? String == "scrypt",
                  let iv = object(crypto["cipherparams"]), Set(iv.keys) == ["iv"], hex(iv["iv"], 32),
                  hex(crypto["ciphertext"], 64), hex(crypto["mac"], 64),
                  let kdf = object(crypto["kdfparams"]), Set(kdf.keys) == ["dklen", "n", "p", "r", "salt"],
                  int(kdf["dklen"]) == 32, int(kdf["n"]) == 262144, int(kdf["p"]) == 1, int(kdf["r"]) == 8,
                  hex(kdf["salt"], 64) else { return nil }
            return .generic
        case 10:
            return matches("APP_ENV=production\\nDB_HOST=db\\.services\\.example\\.invalid\\nDB_PORT=5432\\nDB_NAME=accounts\\n"
                + "DB_USER=service_admin\\nDB_PASSWORD=[0-9a-f]{36}\\nJWT_SECRET=[0-9a-f]{64}\\nAPI_TOKEN=[0-9a-f]{48}\\n") ? .distinctive : nil
        case 11:
            guard let text = String(data: data, encoding: .utf8), text.hasSuffix("\n"),
                  RecoveryPhrase.isWellFormed(String(text.dropLast())) else { return nil }
            return .generic
        case 12:
            return matches("Vault password: [0-9a-f]{24}\\nWallet export password: [0-9a-f]{32}\\nRecovery archive password: [0-9a-f]{24}\\n") ? .generic : nil
        case 14:
            guard let root = json(),
                  Set(root.keys) == ["nextId", "logins", "potentiallyVulnerablePasswords", "dismissedBreachAlertsByLoginGUID", "version"],
                  int(root["nextId"]) == 4, int(root["version"]) == 3,
                  let logins = root["logins"] as? [Any], logins.count == 3 else { return nil }
            for (offset, entry) in logins.enumerated() {
                let host = "https://vault\(offset + 1).services.example.invalid"
                guard let login = object(entry), login["hostname"] as? String == host,
                      login["formSubmitURL"] as? String == host else { return nil }
            }
            return .distinctive
        default:
            return nil
        }
    }

    /// Fake credential exports: offline test data that honeybait never sends or uses.
    static func content(_ name: String, token: String) throws -> Data {
        func random(_ count: Int) -> Data {
            var rng = SystemRandomNumberGenerator()
            return Data((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &rng) })
        }
        func hex(_ count: Int) -> String { random(count).map { String(format: "%02x", $0) }.joined() }
        func json(_ value: [String: Any]) throws -> Data {
            try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        }
        let text: String
        switch name {
        case names[0]: text = DecoyFixtures.sshEd
        case names[1]: text = DecoyFixtures.sshRSA
        case names[2]: text = DecoyFixtures.sshEC
        case names[3]: text = DecoyFixtures.deployPEM
        case names[4]: text = DecoyFixtures.serverPEM
        case names[5]: text = DecoyFixtures.tlsPEM
        case names[6]: text = ageIdentity(random(32))
        case names[7]: text = DecoyFixtures.gpg
        case names[8]: text = "0x" + hex(32)
        case names[9]:
            return try json(["version": 3, "id": token.lowercased(), "address": hex(20),
                "crypto": ["cipher": "aes-128-ctr", "cipherparams": ["iv": hex(16)],
                    "ciphertext": hex(32), "kdf": "scrypt", "kdfparams": ["dklen": 32, "n": 262144,
                        "p": 1, "r": 8, "salt": hex(32)], "mac": hex(32)]])
        case names[10]:
            text = """
            APP_ENV=production
            DB_HOST=db.services.example.invalid
            DB_PORT=5432
            DB_NAME=accounts
            DB_USER=service_admin
            DB_PASSWORD=\(hex(18))
            JWT_SECRET=\(hex(32))
            API_TOKEN=\(hex(24))
            """
        case names[11]:
            text = try RecoveryPhrase.make(entropy: random(16))
        case names[12]:
            text = "Vault password: \(hex(12))\nWallet export password: \(hex(16))\nRecovery archive password: \(hex(12))"
        case names[13]:
            guard let bytes = Data(base64Encoded: sqliteImage, options: .ignoreUnknownCharacters) else {
                throw Issue("The bundled SQLite export is invalid.")
            }
            return bytes
        case names[14]:
            let entries: [[String: Any]] = (1...3).map { i in
                ["id": i, "hostname": "https://vault\(i).services.example.invalid", "httpRealm": NSNull(),
                 "formSubmitURL": "https://vault\(i).services.example.invalid", "usernameField": "username", "passwordField": "password",
                 "encryptedUsername": random(48).base64EncodedString(), "encryptedPassword": random(64).base64EncodedString(),
                 "guid": "{\(UUID().uuidString.lowercased())}", "encType": 1, "timeCreated": 1735689600000,
                 "timeLastUsed": 1764000000000, "timePasswordChanged": 1735689600000, "timesUsed": i + 2]
            }
            return try json(["nextId": 4, "logins": entries, "potentiallyVulnerablePasswords": [], "dismissedBreachAlertsByLoginGUID": [:] as [String: String], "version": 3])
        default: throw Issue("Unknown file template.")
        }
        return Data((text + "\n").utf8)
    }

    /// Bech32 encoding of a fresh 32-byte age identity.
    private static func ageIdentity(_ bytes: Data) -> String {
        let hrp = "age-secret-key-", alphabet = Array("qpzry9x8gf2tvdw0s3jn54khce6mua7l")
        var data = [UInt32](), accumulator: UInt32 = 0, bits = 0
        for byte in bytes {
            accumulator = (accumulator << 8) | UInt32(byte); bits += 8
            while bits >= 5 { bits -= 5; data.append((accumulator >> bits) & 31) }
        }
        if bits > 0 { data.append((accumulator << (5 - bits)) & 31) }
        let chars = hrp.utf8.map(UInt32.init)
        let expanded = chars.map { $0 >> 5 } + [0] + chars.map { $0 & 31 }
        var check: UInt32 = 1
        let generators: [UInt32] = [0x3b6a57b2, 0x26508e6d, 0x1ea119fa, 0x3d4233dd, 0x2a1462b3]
        for v in expanded + data + Array(repeating: 0, count: 6) {
            let top = check >> 25; check = ((check & 0x1ffffff) << 5) ^ v
            for i in 0..<5 where (top >> i) & 1 != 0 { check ^= generators[i] }
        }
        check ^= 1
        let checksum = (0..<6).map { (check >> (5 * (5 - $0))) & 31 }
        return (hrp + "1" + String((data + checksum).map { alphabet[Int($0)] })).uppercased()
    }
    private static let sqliteImage = """
    U1FMaXRlIGZvcm1hdCAzAAQAAQEAQCAgAAAABAAAAAUAAAAAAAAAAAAAAAIAAAAEAAAAAAAAAAAA
    AAABAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAEAC56cQ0D+AAEATYAA2cDzwGI
    ATYAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAFAEBhcrKwFZdGFibGVzcWxpdGVfc2VxdWVuY2VzcWxp
    dGVfc2VxdWVuY2UFQ1JFQVRFIFRBQkxFIHNxbGl0ZV9zZXF1ZW5jZShuYW1lLHNlcSmDXAMHFxkZ
    AYcTdGFibGVsb2dpbnNsb2dpbnMEQ1JFQVRFIFRBQkxFIGxvZ2lucyhvcmlnaW5fdXJsIFZBUkNI
    QVIgTk9UIE5VTEwsIGFjdGlvbl91cmwgVkFSQ0hBUiwgdXNlcm5hbWVfZWxlbWVudCBWQVJDSEFS
    LCB1c2VybmFtZV92YWx1ZSBWQVJDSEFSLCBwYXNzd29yZF9lbGVtZW50IFZBUkNIQVIsIHBhc3N3
    b3JkX3ZhbHVlIEJMT0IsIHN1Ym1pdF9lbGVtZW50IFZBUkNIQVIsIHNpZ25vbl9yZWFsbSBWQVJD
    SEFSIE5PVCBOVUxMLCBkYXRlX2NyZWF0ZWQgSU5URUdFUiBOT1QgTlVMTCwgYmxhY2tsaXN0ZWRf
    YnlfdXNlciBJTlRFR0VSIE5PVCBOVUxMLCBzY2hlbWUgSU5URUdFUiBOT1QgTlVMTCwgcGFzc3dv
    cmRfdHlwZSBJTlRFR0VSLCB0aW1lc191c2VkIElOVEVHRVIsIGRhdGVfbGFzdF91c2VkIElOVEVH
    RVIsIGRhdGVfcGFzc3dvcmRfbW9kaWZpZWQgSU5URUdFUiwgaWQgSU5URUdFUiBQUklNQVJZIEtF
    WSBBVVRPSU5DUkVNRU5UKWYBBxcVFQGBL3RhYmxlbWV0YW1ldGECQ1JFQVRFIFRBQkxFIG1ldGEo
    a2V5IExPTkdWQVJDSEFSIE5PVCBOVUxMIFVOSVFVRSBQUklNQVJZIEtFWSwgdmFsdWUgTE9OR1ZB
    UkNIQVIpJwIGFzsVAQBpbmRleHNxbGl0ZV9hdXRvaW5kZXhfbWV0YV8xbWV0YQMAAAAIAAAAAA0A
    AAACA9QAA/ID1AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAHAIDOxFsYXN0X2NvbXBhdGlibGVfdmVyc2lvbjQwDAEDGxF2ZXJzaW9uNDAKAAAA
    AgPZAAPZA/UAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAGwM7AWxhc3RfY29tcGF0aWJsZV92ZXJzaW9uAgoDGwl2ZXJzaW9uDQAAAAMB
    GAADCwILARgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAIFwAxFZYx0ZHXIZ
    WQYICAgBBgYAaHR0cHM6Ly9tYWlsLnNlcnZpY2VzLmV4YW1wbGUuaW52YWxpZC9odHRwczovL21h
    aWwuc2VydmljZXMuZXhhbXBsZS5pbnZhbGlkL2xvZ2ludXNlcm5hbWViYWNrdXBwYXNzd29yZHYx
    MB3KfhSC7cJJnLtNbTK3pZDdwvOTbvmJnO/a3t6lxRRNSe1/06lcrHA4ry9ar6waqnN1Ym1pdGh0
    dHBzOi8vbWFpbC5zZXJ2aWNlcy5leGFtcGxlLmludmFsaWQvAC+SIlGK4AAHAC+SLfXGVAAAL5Ii
    UYrgAIF9AhFfaR0hHXIZXwYICAgBBgYAaHR0cHM6Ly9jb25zb2xlLnNlcnZpY2VzLmV4YW1wbGUu
    aW52YWxpZC9odHRwczovL2NvbnNvbGUuc2VydmljZXMuZXhhbXBsZS5pbnZhbGlkL2xvZ2ludXNl
    cm5hbWVvcGVyYXRpb25zcGFzc3dvcmR2MTCS3qsOqiTkWSln81yzv3VXXTK+ackXLAgOEK41kfhj
    j9eesXEo+J9j+oVFvj8/yTdzdWJtaXRodHRwczovL2NvbnNvbGUuc2VydmljZXMuZXhhbXBsZS5p
    bnZhbGlkLwAvkiJRiuAABwAvki31xlQAAC+SIlGK4ACBcgERW2UdFx1yGVsGCAgIAQYGAGh0dHBz
    Oi8vdmF1bHQuc2VydmljZXMuZXhhbXBsZS5pbnZhbGlkL2h0dHBzOi8vdmF1bHQuc2VydmljZXMu
    ZXhhbXBsZS5pbnZhbGlkL2xvZ2ludXNlcm5hbWVhZG1pbnBhc3N3b3JkdjEwLLBPlF1r5K5z4eJh
    rX6HwqBh0d7H8GgJxWuICEVBviPwyZ8Ds0UUgBnHsFnwVPNVc3VibWl0aHR0cHM6Ly92YXVsdC5z
    ZXJ2aWNlcy5leGFtcGxlLmludmFsaWQvAC+SIlGK4AAHAC+SLfXGVAAAL5IiUYrgAA0AAAABA/QA
    A/QAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAKAQMZAWxvZ2lucwM=
    """
}
