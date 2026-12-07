import AppKit
import LiberttyCore

/// `libertty +resume-run FILE`: start the program a restored pane was meant
/// to come back to (OSC 7577). A pane's shell runs it with the path of a
/// one-time file holding the arguments; they go to the program as they
/// are — no shell reads them — and the program takes this process's place.
enum ProgramResumeCLI {
    /// True when this was `+resume-run` and it ran (it never comes back).
    static func runIfRequested() -> Bool {
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard arguments.first == "+resume-run" else { return false }
        guard arguments.count == 2, let (argv, directory) = ProgramResume.Command.take(arguments[1]) else {
            FileHandle.standardError.write(Data("libertty +resume-run: nothing to run\n".utf8))
            exit(1)
        }
        if let directory, chdir(directory) != 0 {
            FileHandle.standardError.write(Data("libertty +resume-run: can't enter \(directory)\n".utf8))
            exit(1)
        }
        var list = argv.map { strdup($0) } + [nil]
        execvp(argv[0], &list)
        // As a shell reports it: not found (127), found but not run (126).
        exit(errno == ENOENT ? 127 : 126)
    }
}
