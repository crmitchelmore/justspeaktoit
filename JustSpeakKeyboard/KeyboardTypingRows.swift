import SwiftUI

struct KeyboardTypingRows: View {
    let insert: (String) -> Void
    @State private var uppercase = false
    @State private var symbols = false

    var body: some View {
        let rows = symbols ? ["1234567890", "-/:;()$&@", ".,?!'"] : ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
        VStack(spacing: 3) {
            ForEach(rows.indices, id: \.self) { index in
                HStack(spacing: 2) {
                    if index == 2 {
                        key(symbols ? "ABC" : "123", id: "layout", label: symbols ? "Letters" : "Numbers and punctuation") {
                            symbols.toggle()
                        }
                        if !symbols {
                            key("⇧", id: "shift", label: "Shift") { uppercase.toggle() }
                                .accessibilityValue(uppercase ? "On" : "Off")
                        }
                    }
                    ForEach(Array(rows[index]), id: \.self) { character in
                        let letter = uppercase ? String(character).uppercased() : String(character)
                        key(letter, id: String(character), label: letter) {
                            insert(letter)
                            uppercase = false
                        }
                    }
                }
            }
        }
    }

    private func key(_ title: String, id: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(uiColor: .secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier("keyboardKey-\(id)")
    }
}
