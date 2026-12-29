/// Return in a field that holds more than one line, on a keyboard on glass.
///
/// SwiftUI gives such a field's Return key the word "send", and starts a new
/// line when it is pressed. So the field's own change is what says the key was
/// pressed: a new line, and nothing else.
enum AskFieldReturn {
    /// The question as it stood when Return was pressed; nil for any other
    /// change, a paste of several lines among them.
    static func question(_ before: String, _ after: String) -> String? {
        let old = Array(before), new = Array(after)
        let same = zip(old, new).prefix { $0 == $1 }.count
        if new.count == old.count + 1, new[same] == "\n", new[(same + 1)...] == old[same...] { return before }

        // Or a new line and the last word put right, which the keyboard does
        // on the same press.
        let word = (old.lastIndex(where: \.isWhitespace) ?? -1) + 1
        guard new.last == "\n", word < old.count, same >= word else { return nil }
        let corrected = new[word...].dropLast()
        guard !corrected.isEmpty, !corrected.contains(where: \.isWhitespace) else { return nil }
        return String(new.dropLast())
    }
}
