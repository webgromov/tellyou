import SwiftUI

/// One line of the conversation as the notch shows it.
struct ChatLine: Identifiable {
    enum Role { case user, buddy, job }
    let id = UUID()
    let role: Role
    var text: String
    var job: Job?
}

/// The conversation with the companion, spoken or typed, and the jobs handed off in it.
@MainActor
final class Chat: ObservableObject {
    static let shared = Chat()
    @Published var lines: [ChatLine] = []
    /// The reply being written now: which answer it is and where its line stands.
    private var writing: (reply: Int, id: UUID)?

    func asked(_ question: String) {
        lines.append(ChatLine(role: .user, text: question))
    }

    /// The answer as far as it is written; called again as it grows.
    func reply(_ text: String, of reply: Int) {
        guard !text.isEmpty else { return }
        if let writing, writing.reply == reply, let index = lines.firstIndex(where: { $0.id == writing.id }) {
            lines[index].text = text
        } else {
            let line = ChatLine(role: .buddy, text: text)
            lines.append(line)
            writing = (reply, line.id)
        }
    }

    func handedOff(_ job: Job) {
        lines.append(ChatLine(role: .job, text: job.name, job: job))
    }

    func clear() {
        lines.removeAll { $0.role != .job || $0.job?.state != .working }
        writing = nil
    }
}
