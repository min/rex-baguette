import Darwin
import Foundation

guard let config = CLIConfig.parse(args: CommandLine.arguments) else {
    exit(2)
}

let app = StreamApp(config: config)
exit(app.run())
