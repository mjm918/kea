import Foundation
import KeaSync

// Settings come from the environment; server/README.md lists them.
let config = Config(environment: ProcessInfo.processInfo.environment)
try await Server(config).run()
