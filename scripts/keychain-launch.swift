import Foundation

struct Launch: Encodable {
    let arguments: [String]
    let environment: [String: String]
}

let profile = CodexProfile(home: URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true))
let executable = URL(fileURLWithPath: CommandLine.arguments[2])
try profile.prepare()
let launch = Launch(arguments: CodexProfile.arguments, environment: profile.environment(for: executable))
FileHandle.standardOutput.write(try JSONEncoder().encode(launch))
