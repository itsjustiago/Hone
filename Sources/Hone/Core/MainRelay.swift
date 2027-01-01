import Foundation
import os

/// How the taps' thread gets work done on the main one without being held up by it.
///
/// Everything goes through one line, in the order it was put there, so "open the switcher"
/// can never be overtaken by "the modifier came up".
final class MainRelay: @unchecked Sendable {
    typealias Work = @MainActor () -> Void

    /// On the main run loop in its common modes, where the taps themselves used to be: work
    /// still gets done with a menu open, a control being dragged or an alert up, which the
    /// main dispatch queue doesn't promise when one of its own blocks is running those.
    static let shared = MainRelay { block in
        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue, block)
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    private let schedule: (@escaping () -> Void) -> Void
    private let line = OSAllocatedUnfairLock(uncheckedState: [Work]())

    /// `schedule` has to run the block on the main thread; tests already there run it at once.
    init(schedule: @escaping (@escaping () -> Void) -> Void) {
        self.schedule = schedule
    }

    /// Does the work on the main thread, as soon as it is free.
    func run(_ work: @escaping Work) {
        enqueue(work)
        flush()
    }

    /// Takes a place in the line and nothing else, so it can be called with a lock held: that
    /// is what keeps the order right when two threads change the same state. `flush()` after
    /// letting go of the lock.
    func enqueue(_ work: @escaping Work) {
        line.withLockUnchecked { $0.append(work) }
    }

    func flush() {
        guard line.withLockUnchecked({ !$0.isEmpty }) else { return }
        schedule { [self] in
            // One at a time: work that turns the run loop lets the next in line go on.
            while let next = line.withLockUnchecked({ $0.isEmpty ? nil : $0.removeFirst() }) {
                MainActor.assumeIsolated { next() }
            }
        }
    }

    // MARK: Asking

    enum Reply<Answer> {
        case answered(Answer)
        /// The main thread was busy. The question is withdrawn: it will not be looked at.
        case notStarted
        /// It is being answered, and taking too long to wait for. `late` gets the answer.
        case unfinished
    }

    /// Asks the main thread something and waits, but not for long: an event is being held.
    /// Either the main thread takes the question within `startLimit` or it never does, so a
    /// key let through for lack of an answer can't be acted on later as well. An answer that
    /// misses `finishLimit` goes to `late`, on the main thread: what was done is not undone,
    /// so what follows from it still has to happen. It goes to one of the two, never to both.
    func ask<Answer>(startLimit: TimeInterval, finishLimit: TimeInterval,
                     _ question: @escaping @MainActor () -> Answer,
                     late: @escaping @MainActor (Answer) -> Void = { _ in }) -> Reply<Answer> {
        let exchange = Exchange<Answer>()
        run {
            guard exchange.start() else { return }
            let answer = question()
            if !exchange.finish(with: answer) { late(answer) }
        }
        if exchange.started.wait(timeout: .now() + startLimit) == .timedOut, exchange.withdraw() {
            return .notStarted
        }
        _ = exchange.finished.wait(timeout: .now() + finishLimit)
        return exchange.collect()
    }

    /// Where a question is, between the two threads. Each step is taken under the lock, so
    /// giving up on it and answering it can't both happen.
    private final class Exchange<Answer>: @unchecked Sendable {
        private enum Stage { case asked, started, answered(Answer), abandoned }

        let started = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        private let stage = OSAllocatedUnfairLock<Stage>(uncheckedState: .asked)

        /// The main thread takes it, unless it was withdrawn.
        func start() -> Bool {
            let isWanted = stage.withLockUnchecked { stage in
                guard case .asked = stage else { return false }
                stage = .started
                return true
            }
            if isWanted { started.signal() }
            return isWanted
        }

        /// Nobody took it in time. `false` if the main thread just did.
        func withdraw() -> Bool {
            stage.withLockUnchecked { stage in
                guard case .asked = stage else { return false }
                stage = .abandoned
                return true
            }
        }

        /// `false` if nobody is waiting for the answer any more.
        func finish(with answer: Answer) -> Bool {
            let isAwaited = stage.withLockUnchecked { stage in
                guard case .started = stage else { return false }
                stage = .answered(answer)
                return true
            }
            if isAwaited { finished.signal() }
            return isAwaited
        }

        /// The answer, or the end of the wait for it.
        func collect() -> Reply<Answer> {
            stage.withLockUnchecked { stage in
                if case .answered(let answer) = stage { return .answered(answer) }
                stage = .abandoned
                return .unfinished
            }
        }
    }
}
