import Foundation
import DiskArbitration

// MARK: - The unmount approval (DiskArbitration)
//
// OBJEKAT's files are read through descriptors the ENGINE holds (engine patch 0054: nothing outside the boot
// disk is memory-mapped any more, so a vanished volume can no longer kill the process). A descriptor still
// keeps the volume BUSY, though: a normal eject — Finder, `diskutil eject`, `hdiutil detach` — is refused
// ("Resource busy") until somebody lets go. DiskArbitration asks every client that registered an APPROVAL
// callback before it unmounts a volume; this is OBJEKAT's: it gets the chance to let the volume's files go
// FIRST, so the eject goes through, or to refuse (dissent) when letting go would cut a job short.
//
// THE TRAP THIS FILE IS BUILT AROUND: the callback is SYNCHRONOUS — DiskArbitration waits for its return
// value, and the answer is the unmount's go-ahead. Letting the files go is work for the MAIN thread (the
// model and the engine live there), which cannot be done from a callback that is itself running on it and
// blocking. So the session lives on its OWN serial queue — never the main one — and the callback hands the
// work to the main thread and WAITS on a semaphore, with a ceiling (`waitSeconds`) after which the eject is
// approved anyway: a busy main thread must never be able to hold a volume hostage.
//
// One registration for the whole app (there is one `EditViewModel`, serving every tab; only the document in
// front has engine clips). The preparation is injected (`start(prepare:)`) so this file knows nothing of the
// model. Not tied to a run loop: GCD delivers on the private queue, windowed or `--headless`.

nonisolated final class VolumeUnmountGuard: @unchecked Sendable {

    static let shared = VolumeUnmountGuard()

    /// What the preparation answers. `approve` also covers "nothing of mine is on that volume".
    enum Outcome: Sendable {
        case approve
        /// Refuse the unmount, with a short sentence (DiskArbitration hands it to the requester).
        case dissent(String)
    }

    /// The main-actor preparation: lets the volume's files go, then calls `done` ONCE — from the main thread, when
    /// the engine has really let go (or gave up waiting). Never calls it → the callback times out and approves.
    typealias Prepare = @MainActor (_ volumePath: String, _ done: @escaping @Sendable (Outcome) -> Void) -> Void

    /// How long the callback waits for the main thread before approving anyway.
    static let waitSeconds: Double = 2.0

    private let queue = DispatchQueue(label: "objekat.volume-unmount-guard")
    private let lock = NSLock()
    private var session: DASession?
    private var prepare: Prepare?

    /// Registers the approval callback (once; a second call only replaces the preparation).
    func start(prepare: @escaping Prepare) {
        lock.lock()
        self.prepare = prepare
        let alreadyRunning = session != nil
        lock.unlock()
        guard !alreadyRunning, let created = DASessionCreate(kCFAllocatorDefault) else { return }
        DASessionSetDispatchQueue(created, queue)
        // The C callback cannot capture: it reaches the guard through the singleton.
        DARegisterDiskUnmountApprovalCallback(created, nil, { disk, _ in
            VolumeUnmountGuard.shared.approval(for: disk)
        }, nil)
        lock.lock()
        session = created
        lock.unlock()
    }

    /// Takes the preparation back. The registration itself stays (cheap, and the callback then approves
    /// everything) — one `DASession` per process, for good.
    func stop() {
        lock.lock()
        prepare = nil
        lock.unlock()
    }

    // MARK: - The callback (private queue)

    private func approval(for disk: DADisk) -> Unmanaged<DADissenter>? {
        // The volume's mount point. A disk with none (the whole-disk object above a volume, an unmounted
        // partition) has nothing of ours on it: approve.
        guard let description = DADiskCopyDescription(disk) as? [String: Any],
              let url = description[kDADiskDescriptionVolumePathKey as String] as? URL else { return nil }
        let path = url.path
        lock.lock()
        let prepare = self.prepare
        lock.unlock()
        guard let prepare else { return nil }

        let waiter = Waiter()
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                prepare(path) { waiter.finish($0) }
            }
        }
        guard waiter.wait(seconds: Self.waitSeconds) else {
            Diag.log(.proj, "volume \(path) : éjection — le fil principal n'a pas répondu en "
                     + "\(Self.waitSeconds) s, approuvée sans attendre")
            return nil
        }
        switch waiter.outcome {
        case .approve:
            return nil
        case .dissent(let reason):
            // Create rule: the caller (DiskArbitration) releases it.
            return Unmanaged.passRetained(DADissenterCreate(kCFAllocatorDefault,
                                                           DAReturn(kDAReturnBusy), reason as CFString))
        }
    }

    /// One answer, handed from the main thread to the callback's thread.
    private nonisolated final class Waiter: @unchecked Sendable {
        private let semaphore = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var stored: Outcome = .approve
        private var finished = false

        var outcome: Outcome { lock.lock(); defer { lock.unlock() }; return stored }

        func finish(_ outcome: Outcome) {
            lock.lock()
            guard !finished else { lock.unlock(); return }
            finished = true
            stored = outcome
            lock.unlock()
            semaphore.signal()
        }

        /// False on timeout.
        func wait(seconds: Double) -> Bool {
            semaphore.wait(timeout: .now() + seconds) == .success
        }
    }
}
