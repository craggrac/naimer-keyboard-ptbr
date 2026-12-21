// tinytests MODEL.bin: the behaviour checks of TinyChecks.swift and the beam's of TinyBeamChecks.swift; exit 1 on any
// failure.
import Foundation

let path = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "naimer.bin"
let fails = tinyChecks(modelURL: URL(fileURLWithPath: path)) + tinyBeamChecks(modelURL: URL(fileURLWithPath: path))
for f in fails { print("FAIL", f) }
print(fails.isEmpty ? "tinytests: all passed" : "tinytests: \(fails.count) failed")
exit(fails.isEmpty ? 0 : 1)
