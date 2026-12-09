import Foundation

if CommandLine.arguments.count >= 2, CommandLine.arguments[1] == "--previews" {
    runPreviewHelper(arguments: CommandLine.arguments)
    exit(0)
}

WindowResizerApp.main()
