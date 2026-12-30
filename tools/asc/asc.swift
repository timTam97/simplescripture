import Foundation
import CryptoKit
import Security
import LocalAuthentication

// Calls the App Store Connect API without showing its caller the key.
//
//   swiftc -O tools/asc/asc.swift -o ~/.local/bin/asc-api
//   codesign -f -s - -o runtime -i org.timsam.asc-api ~/.local/bin/asc-api
//   asc-api import ~/Downloads/AuthKey_XXXXXXXXXX.p8 <issuer ID>
//   op document get "App Store Connect API key" | asc-api import - <issuer ID> <key ID>
//   asc-api get '/v1/apps?limit=1'
//   asc-api patch /v1/... body.json
//   asc-api batch requests.json      [{"method": "PATCH", "path": "/v1/...", "body": {...}}, ...]
//
// The key is in the login keychain, in an item this binary made, so macOS gives it to this
// binary alone and asks before any other program reads it. A changed build is another
// program, and cannot replace the item either: remove it with
// `security delete-generic-password -s app-store-connect-api` and import a key again. Don't
// answer "Always Allow" when macOS asks about this item. The hardened runtime (-o runtime)
// keeps other code from being loaded into this one.
// Neither the key nor a token made from it is ever printed. GET runs unattended; every
// other method waits for Touch ID or the login password. A batch waits once, for a summary of
// what it sends, and cannot delete. Its answers are printed one to a line, and it stops at the
// first that fails.
let service = "app-store-connect-api"
let host = "api.appstoreconnect.apple.com"

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data(("asc-api: " + message + "\n").utf8)); exit(1)
}
struct Stored: Codable { let keyID, issuerID, pem: String }

func check(_ status: OSStatus, _ what: String) {
    guard status == errSecSuccess else {
        fail("\(what): \(SecCopyErrorMessageString(status, nil) as String? ?? "\(status)")")
    }
}
func load() -> Stored {
    var out: CFTypeRef?
    check(SecItemCopyMatching([kSecClass: kSecClassGenericPassword, kSecAttrService: service,
                               kSecReturnData: true] as CFDictionary, &out), "reading the key")
    guard let data = out as? Data, let s = try? JSONDecoder().decode(Stored.self, from: data)
    else { fail("the stored key is damaged") }
    return s
}
func b64(_ d: Data) -> String {
    d.base64EncodedString().replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
}
func token(_ s: Stored) throws -> String {
    let now = Int(Date().timeIntervalSince1970)
    let head = try JSONSerialization.data(withJSONObject: ["alg": "ES256", "kid": s.keyID, "typ": "JWT"])
    let body = try JSONSerialization.data(withJSONObject: [
        "iss": s.issuerID, "iat": now, "exp": now + 120, "aud": "appstoreconnect-v1"])
    let input = b64(head) + "." + b64(body)
    let sig = try P256.Signing.PrivateKey(pemRepresentation: s.pem).signature(for: Data(input.utf8))
    return input + "." + b64(sig.rawRepresentation)
}
final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_: URLSession, task _: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse,
                    newRequest _: URLRequest) async -> URLRequest? { nil }
}

func request(_ method: String, _ path: String, _ body: Data?) -> URLRequest {
    guard path.hasPrefix("/v"), let url = URL(string: "https://" + host + path), url.host == host, url.user == nil
    else { fail("not an API path: \(path)") }
    var r = URLRequest(url: url); r.httpMethod = method
    if let body { r.httpBody = body; r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
    return r
}
func send(_ request: URLRequest, _ key: Stored) async throws -> (Int, Data) {
    var r = request
    r.setValue("Bearer " + (try token(key)), forHTTPHeaderField: "Authorization")
    let (data, response) = try await URLSession(configuration: .ephemeral).data(for: r, delegate: NoRedirect())
    return ((response as! HTTPURLResponse).statusCode, data)
}
func approve(_ what: String) async throws {
    do {
        guard try await LAContext().evaluatePolicy(.deviceOwnerAuthentication,
            localizedReason: "send to App Store Connect: \(what)") else { fail("not approved") }
    } catch { fail("not approved: \(error.localizedDescription)") }
}
/// A batch's request in the words of its approval: the resource, and each true or false it sets.
func summary(_ method: String, _ path: String, _ body: [String: Any]) -> String {
    let resource = path.split(separator: "/").dropFirst().first.map(String.init) ?? path
    let set = ((body["data"] as? [String: Any])?["attributes"] as? [String: Any] ?? [:])
        .compactMap { k, v in (v as? NSNumber).flatMap { CFGetTypeID($0) == CFBooleanGetTypeID() ? "\(k) \($0.boolValue)" : nil } }
    return "\(method) \(resource)" + (set.isEmpty ? "" : " (\(set.sorted().joined(separator: ", ")))")
}

let args = Array(CommandLine.arguments.dropFirst())
switch args.first?.lowercased() {
case "import":
    let piped = args.count == 4 && args[1] == "-"
    guard piped || args.count == 3, UUID(uuidString: args[2]) != nil else {
        fail("usage: asc-api import AuthKey_<key ID>.p8 <issuer ID>\n       asc-api import - <issuer ID> <key ID>   (the key on standard input)")
    }
    let name = URL(fileURLWithPath: args[1]).deletingPathExtension().lastPathComponent
    let keyID = piped ? args[3] : String(name.dropFirst("AuthKey_".count))
    guard piped || name.hasPrefix("AuthKey_"), keyID.count == 10 else {
        fail("no key ID: it is 10 characters, and in the name Apple gave the file")
    }
    let input = piped ? FileHandle.standardInput.readDataToEndOfFile() : FileManager.default.contents(atPath: args[1])
    guard let pem = input.flatMap({ String(data: $0, encoding: .utf8) }),
          (try? P256.Signing.PrivateKey(pemRepresentation: pem)) != nil else { fail("not a .p8 private key") }
    let data = try JSONEncoder().encode(Stored(keyID: keyID, issuerID: args[2], pem: pem))
    let removed = SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: service] as CFDictionary)
    guard removed == errSecSuccess || removed == errSecItemNotFound else {
        fail("another build saved the key there now. Remove it, then import again:\n  security delete-generic-password -s \(service)")
    }
    check(SecItemAdd([kSecClass: kSecClassGenericPassword, kSecAttrService: service,
                      kSecAttrAccount: keyID, kSecValueData: data] as CFDictionary, nil), "saving the key")
    print("Saved key \(keyID)." + (piped ? "" : " Delete the .p8 file now."))
case "forget":
    check(SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: service] as CFDictionary), "removing the key")
    print("Removed.")
case "batch":
    // Read once, before the question, so what is sent is what was approved.
    guard args.count == 2, let file = FileManager.default.contents(atPath: args[1]),
          let list = try? JSONSerialization.jsonObject(with: file) as? [[String: Any]], !list.isEmpty
    else { fail("usage: asc-api batch requests.json") }
    var requests: [URLRequest] = [], counts: [String: Int] = [:], order: [String] = []
    for item in list {
        guard let method = (item["method"] as? String)?.uppercased(), ["POST", "PATCH"].contains(method),
              let path = item["path"] as? String, let body = item["body"] as? [String: Any]
        else { fail("a batch takes POST and PATCH requests, each with a path and a body") }
        requests.append(request(method, path, try JSONSerialization.data(withJSONObject: body)))
        let line = summary(method, path, body)
        if counts[line] == nil { order.append(line) }
        counts[line, default: 0] += 1
    }
    try await approve(order.map { "\(counts[$0]!) × \($0)" }.joined(separator: "; "))
    let key = load()
    for (n, r) in requests.enumerated() {
        let (code, data) = try await send(r, key)
        let body = (try? JSONSerialization.jsonObject(with: data)) ?? NSNull()
        FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: ["status": code, "body": body]) + Data("\n".utf8))
        if !(200..<300).contains(code) { fail("HTTP \(code) at request \(n + 1) of \(requests.count)") }
    }
case let method? where ["get", "post", "patch", "delete"].contains(method):
    guard args.count >= 2 else { fail("usage: asc-api get|post|patch|delete /v1/... [body.json]") }
    var body: Data?
    if args.count > 2 {
        body = FileManager.default.contents(atPath: args[2])
        if body == nil { fail("cannot read \(args[2])") }
    }
    let r = request(method.uppercased(), args[1], body)
    if method != "get" { try await approve("\(method.uppercased()) \(args[1])") }
    let (code, data) = try await send(r, load())
    FileHandle.standardOutput.write(data)
    if !(200..<300).contains(code) { fail("HTTP \(code)") }
default: fail("usage: asc-api import|forget|get|post|patch|delete|batch ...")
}
