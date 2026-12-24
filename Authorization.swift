import Foundation

private let authorizationOutputLimit = 8 * 1024
private let authorizationExitMarker = "__OWLID_EXIT_STATUS__="

private struct AuthorizedCommandResult {
  let authorizationStatus: Int32
  let exitStatus: Int32
  let output: String

  var succeeded: Bool { authorizationStatus == 0 && exitStatus == 0 }
}

@_silgen_name("owlid_run_authorized")
private func owlidRunAuthorized(
  _ toolPath: UnsafePointer<CChar>,
  _ prompt: UnsafePointer<CChar>,
  _ arguments: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>,
  _ exitStatus: UnsafeMutablePointer<Int32>,
  _ output: UnsafeMutablePointer<CChar>,
  _ outputSize: Int
) -> Int32

private func runAuthorizedCommand(
  _ toolPath: String,
  arguments: [String],
  prompt: String
) -> AuthorizedCommandResult {
  let cArguments = arguments.map { strdup($0) }
  let argv = UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>.allocate(capacity: cArguments.count + 1)
  for (index, argument) in cArguments.enumerated() {
    argv[index] = argument
  }
  argv[cArguments.count] = nil

  let output = UnsafeMutablePointer<CChar>.allocate(capacity: authorizationOutputLimit)
  output.initialize(repeating: 0, count: authorizationOutputLimit)
  var exitStatus: Int32 = -1
  let authorizationStatus = toolPath.withCString { toolPointer in
    prompt.withCString { promptPointer in
      owlidRunAuthorized(
        toolPointer,
        promptPointer,
        argv,
        &exitStatus,
        output,
        authorizationOutputLimit
      )
    }
  }

  let outputText = String(cString: output)
  output.deinitialize(count: authorizationOutputLimit)
  output.deallocate()
  for argument in cArguments {
    if let argument { free(argument) }
  }
  argv.deallocate()

  return AuthorizedCommandResult(
    authorizationStatus: authorizationStatus,
    exitStatus: exitStatus,
    output: outputText
  )
}

func shellQuote(_ value: String) -> String {
  "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

private func authorizationFailureMessage(
  _ result: AuthorizedCommandResult,
  fallback: String
) -> String {
  if !result.output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
    return result.output.trimmingCharacters(in: .whitespacesAndNewlines)
  }
  switch result.authorizationStatus {
  case -60006:
    return L("Authorization was cancelled.")
  case -60005:
    return L("Authorization was denied.")
  case -60007:
    return L("System authorization needs user interaction.")
  case 0:
    return fallback
  default:
    return L("System authorization failed") + " (" + String(result.authorizationStatus) + ")"
  }
}

private func authorizationOutputWithoutMarker(_ output: String) -> String {
  output
    .split(separator: "\n", omittingEmptySubsequences: false)
    .filter { !$0.contains(authorizationExitMarker) }
    .joined(separator: "\n")
    .trimmingCharacters(in: .whitespacesAndNewlines)
}

func authorizedShellCommand(
  _ command: String,
  operation: String,
  fallback: String
) -> (success: Bool, message: String) {
  let prompt = L("Owlid needs administrator permission to ") + operation + ". " +
    L("Use Touch ID when macOS offers it, or enter the administrator password.")
  let rawResult = runAuthorizedCommand(
    "/bin/sh",
    arguments: [
      "-c",
      "{ \(command); code=$?; printf '\\n\(authorizationExitMarker)%d\\n' \"$code\"; exit \"$code\"; }"
    ],
    prompt: prompt
  )
  let result = AuthorizedCommandResult(
    authorizationStatus: rawResult.authorizationStatus,
    exitStatus: rawResult.exitStatus,
    output: authorizationOutputWithoutMarker(rawResult.output)
  )
  guard result.succeeded else {
    return (false, authorizationFailureMessage(result, fallback: fallback))
  }
  return (true, "")
}

func authorizedPMSet(
  _ arguments: [String],
  operation: String,
  fallback: String
) -> (success: Bool, message: String) {
  let command = ([shellQuote("/usr/bin/pmset")] + arguments.map(shellQuote)).joined(separator: " ")
  return authorizedShellCommand(command, operation: operation, fallback: fallback)
}
