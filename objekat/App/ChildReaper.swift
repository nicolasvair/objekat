//
//  ChildReaper.swift
//  objekat
//
//  Makes sure the processes OBJEKAT launches (extensions, custom scripts) do not outlive it, however it ends: a quit, a
//  SIGTERM, an `exit()` from the headless runner, a crash or a `kill -9`.
//
//  macOS has no "kill me when my parent dies". So the first adopted child also starts a tiny `/bin/sh` guardian whose
//  stdin is a pipe only the app writes to ("+pid" on launch, "-pid" on exit). When the app dies, by any means, the
//  kernel closes that pipe; the guardian reads end-of-file, sends SIGTERM to the process GROUP of every pid still
//  listed (Foundation's `Process` gives each child its own group, so grandchildren go too), waits 2 s, then SIGKILL.
//
//  Known limit: a pid reused in the few milliseconds between a child's exit and the app's crash could be hit.
//  Incident 2026-12-11: a scenario probe orphaned by its test app spun 15 h at 100 % CPU on a closed socket.
//

import Foundation

final class ChildReaper: @unchecked Sendable {
    static let shared = ChildReaper()

    private let lock = NSLock()
    private var guardian: Process?
    private var input: FileHandle?
    private var adopted: Set<pid_t> = []
    /// Children that ended before `adopt` was reached (the termination handler runs on its own queue): never listed.
    private var endedEarly: Set<pid_t> = []
    private var signalSources: [DispatchSourceSignal] = []

    /// The guardian's script. Pure sh (no fork per line): `pids` is a space-framed list, " 12 34 ".
    private static let script = """
    pids=" "
    while IFS= read -r l; do
      x=${l#?}
      case "$l" in
        +*) pids="$pids$x " ;;
        -*) case "$pids" in *" $x "*) pids="${pids%% $x *} ${pids#* $x }" ;; esac ;;
      esac
    done
    [ "$pids" = " " ] && exit 0
    for p in $pids; do kill -TERM -- -$p 2>/dev/null || kill -TERM $p 2>/dev/null; done
    sleep 2
    for p in $pids; do kill -KILL -- -$p 2>/dev/null || kill -KILL $p 2>/dev/null; done
    exit 0
    """

    /// The guardian's pid (tests).
    var guardianPID: pid_t? {
        lock.lock(); defer { lock.unlock() }
        return guardian?.isRunning == true ? guardian?.processIdentifier : nil
    }

    /// A child just launched: it dies with the app.
    func adopt(_ pid: pid_t) {
        lock.lock(); defer { lock.unlock() }
        installSignalHandlersLocked()
        startGuardianLocked()
        if endedEarly.remove(pid) != nil { return }
        adopted.insert(pid)
        writeLocked("+\(pid)\n")
    }

    /// A child ended on its own: forget it (its pid may be reused).
    func release(_ pid: pid_t) {
        lock.lock(); defer { lock.unlock() }
        guard adopted.remove(pid) != nil else { endedEarly.insert(pid); return }
        writeLocked("-\(pid)\n")
    }

    /// SIGTERM to every adopted child's group, now (the app is quitting).
    func terminateAll() {
        lock.lock(); defer { lock.unlock() }
        for pid in adopted where kill(-pid, SIGTERM) != 0 { kill(pid, SIGTERM) }
    }

    // MARK: Private (lock held)

    private func startGuardianLocked() {
        if let g = guardian, g.isRunning { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", Self.script]
        let pipe = Pipe()
        p.standardInput = pipe
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch {
            NSLog("[REAPER] guardian not launched: %@", error.localizedDescription)
            return
        }
        try? pipe.fileHandleForReading.close()             // only the guardian reads it
        guardian = p
        input = pipe.fileHandleForWriting
        for pid in adopted { writeLocked("+\(pid)\n") }     // a guardian relaunched after dying learns the list again
    }

    private func writeLocked(_ line: String) {
        guard let input else { return }
        do { try input.write(contentsOf: Data(line.utf8)) } catch {
            NSLog("[REAPER] write failed: %@", error.localizedDescription)
        }
    }

    /// SIGTERM / SIGINT to the app: the children are stopped first (one blocked elsewhere would not notice its socket
    /// closing), then the signal does what it always did.
    private func installSignalHandlersLocked() {
        guard signalSources.isEmpty else { return }
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            src.setEventHandler {
                MainActor.assumeIsolated { CustomScripts.shared.stopAll() }
                ChildReaper.shared.terminateAll()
                signal(sig, SIG_DFL)
                raise(sig)
            }
            src.resume()
            signalSources.append(src)
        }
    }
}
