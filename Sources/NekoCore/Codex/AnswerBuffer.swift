struct AnswerBuffer {
    private var order = [String]()
    private var messages = [String: String]()
    private var sealed = Set<String>()
    private var pending = ""
    private var replace = false

    var isEmpty: Bool { messages.values.allSatisfy(\.isEmpty) }

    mutating func append(_ delta: String, item: String) {
        guard !delta.isEmpty, !sealed.contains(item) else { return }
        if messages[item] == nil {
            if !order.isEmpty, !replace { pending += "\n\n" }
            order.append(item)
        }
        messages[item, default: ""].append(delta)
        if order.last != item { replace = true }
        if !replace { pending.append(delta) }
    }

    mutating func complete(_ text: String, item: String) {
        defer { sealed.insert(item) }
        guard let prior = messages[item] else {
            append(text, item: item)
            return
        }
        guard !prior.utf8.elementsEqual(text.utf8) else { return }
        if text.utf8.starts(with: prior.utf8), order.last == item, !replace {
            pending += String(decoding: text.utf8.dropFirst(prior.utf8.count), as: UTF8.self)
        } else {
            replace = true
        }
        messages[item] = text
    }

    mutating func take() -> ChatEvent? {
        defer {
            pending = ""
            replace = false
        }
        if replace { return .replace(order.compactMap { messages[$0] }.joined(separator: "\n\n")) }
        return pending.isEmpty ? nil : .delta(pending)
    }
}
