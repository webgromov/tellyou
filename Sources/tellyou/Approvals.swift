import SwiftUI

/// A command waiting for the user's yes or no in the notch panel.
@MainActor final class Approvals: ObservableObject {
    static let shared = Approvals()

    struct Request: Identifiable {
        let id = UUID()
        let command: String
        let why: String
        var title = "Выполнить команду?"
        var yes = "Выполнить"
    }

    @Published private(set) var pending: Request?
    /// Called when a request comes up, to open the panel, and when it is answered.
    var onChange: (Bool) -> Void = { _ in }
    private var answer: CheckedContinuation<Bool, Never>?

    /// Shows the command in the panel and waits. A request dropped meanwhile counts as a no.
    func ask(_ command: String, why: String, title: String = "Выполнить команду?", yes: String = "Выполнить") async -> Bool {
        resolve(false)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                answer = continuation
                withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { pending = Request(command: command, why: why, title: title, yes: yes) }
                onChange(true)
            }
        } onCancel: {
            Task { @MainActor in self.resolve(false) }
        }
    }

    func resolve(_ agreed: Bool) {
        guard let answer else { return }
        self.answer = nil
        withAnimation(.spring(response: 0.34, dampingFraction: 1)) { pending = nil }
        onChange(false)
        answer.resume(returning: agreed)
    }
}
