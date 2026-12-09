import Foundation

if CommandLine.argc >= 2,
   let arg1 = CommandLine.unsafeArgv[1],
   String(cString: arg1) == "--previews" {
    CommandLine.unsafeArgv.withMemoryRebound(
        to: UnsafePointer<CChar>?.self,
        capacity: Int(CommandLine.argc)
    ) { argv in
        WindowResizerRunPreviewHelper(CommandLine.argc, argv)
    }
    exit(0)
}

WindowResizerApp.main()
