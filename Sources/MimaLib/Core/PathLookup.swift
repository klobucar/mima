import Foundation

/// Walks a `PATH`-style string looking for an executable file named
/// `name`. Mirrors the lookup semantics of `execvp(3)` so users see the
/// same resolution behaviour they'd get from the shell.
///
/// Returns `nil` if `name` cannot be found or is not executable by the
/// current effective UID.
func resolveExecutable(_ name: String, pathEnv: String) -> String? {
    let fm = FileManager.default
    func checked(_ path: String) -> String? {
        var directory: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &directory), !directory.boolValue,
              fm.isExecutableFile(atPath: path) else { return nil }
        return path.hasPrefix("/") ? path : "\(fm.currentDirectoryPath)/\(path)"
    }
    if name.contains("/") { return checked(name) }
    for dir in pathEnv.split(separator: ":", omittingEmptySubsequences: true) {
        let candidate = "\(dir)/\(name)"
        if let executable = checked(candidate) { return executable }
    }
    return nil
}
