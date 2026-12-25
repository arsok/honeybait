import Foundation

public enum Catalog {
    /// Groups the names by type, because the honeypot list follows this order.
    public static let names = ["id_ed25519", "id_rsa", "id_ecdsa", "deploy-key.pem", "server-private.key",
        "tls-private.pem", "age-identity.backup.txt", "gpg-secret-keys.backup.asc", "wallet-private-key.export.txt",
        "wallet-keystore.backup.json", "wallet-recovery-backup.txt", "wallet-passwords-backup.txt",
        "Login Data", "logins.json", ".env", ".npmrc", ".git-credentials", "credentials", "kubeconfig", ".claude.json"]
    public static func defaultDirectory(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent(folderNames[0], isDirectory: true)
    }
    /// The honeypot folder gets the first free name: secrets, my-secrets, my_secrets, secrets-my, secrets_my, my--secrets
    /// and so on, up to the 255 bytes that macOS allows.
    public static let folderNames: [String] = ["secrets"] + (1...246).flatMap { (length: Int) -> [String] in
        let joiners: [String] = ["-", "_"].map { String(repeating: $0, count: length) }
        return joiners.map { "my" + $0 + "secrets" } + joiners.map { "secrets" + $0 + "my" }
    }

    /// Fake credential exports: offline test data that honeybait never sends or uses.
    static func content(_ name: String, token: String) throws -> Data {
        func random(_ count: Int) -> Data {
            var rng = SystemRandomNumberGenerator()
            return Data((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &rng) })
        }
        func hex(_ count: Int) -> String { random(count).hex }
        func letters(_ count: Int, from alphabet: String = alphanumerics) -> String {
            let characters = Array(alphabet)
            return String((0..<count).map { _ in characters[Int.random(in: characters.indices)] })
        }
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
            text = try RecoveryPhrase.make(entropy: random(16))
        case names[11]:
            text = "Vault password: \(hex(12))\nWallet export password: \(hex(16))\nRecovery archive password: \(hex(12))"
        case names[12]:
            guard let bytes = Data(base64Encoded: sqliteImage, options: .ignoreUnknownCharacters) else {
                throw Issue("The bundled SQLite export is invalid.")
            }
            return bytes
        case names[13]:
            let entries: [[String: Any]] = (1...3).map { i in
                ["id": i, "hostname": "https://vault\(i).services.example.invalid", "httpRealm": NSNull(),
                 "formSubmitURL": "https://vault\(i).services.example.invalid", "usernameField": "username", "passwordField": "password",
                 "encryptedUsername": random(48).base64EncodedString(), "encryptedPassword": random(64).base64EncodedString(),
                 "guid": "{\(UUID().uuidString.lowercased())}", "encType": 1, "timeCreated": 1735689600000,
                 "timeLastUsed": 1764000000000, "timePasswordChanged": 1735689600000, "timesUsed": i + 2]
            }
            return try json(["nextId": 4, "logins": entries, "potentiallyVulnerablePasswords": [], "dismissedBreachAlertsByLoginGUID": [:] as [String: String], "version": 3])
        case names[14]:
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
        case names[15]: text = "//registry.npmjs.org/:_authToken=npm_" + letters(36)
        case names[16]: text = "https://x-access-token:ghp_" + letters(36) + "@github.com"
        case names[17]:
            text = """
            [default]
            aws_access_key_id = AKIA\(letters(16, from: base32))
            aws_secret_access_key = \(random(30).base64EncodedString())
            """
        case names[18]:
            text = """
            apiVersion: v1
            kind: Config
            clusters:
            - name: production
              cluster:
                server: https://kubernetes.services.example.invalid:6443
            users:
            - name: admin
              user:
                token: \(hex(32))
            contexts:
            - name: admin@production
              context:
                cluster: production
                user: admin
            current-context: admin@production
            """
        case names[19]:
            return try json(["mcpServers": ["github": ["type": "stdio", "command": "npx",
                "args": ["-y", "@modelcontextprotocol/server-github"],
                "env": ["GITHUB_PERSONAL_ACCESS_TOKEN": "ghp_" + letters(36)]]]])
        default: throw Issue("Unknown file template.")
        }
        return Data((text + "\n").utf8)
    }

    private static let base32 = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"
    private static let alphanumerics = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"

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
