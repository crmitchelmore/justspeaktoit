import SwiftUI

enum KeyboardTypingPage {
    case letters, numbers, punctuation

    var rows: [String] {
        switch self {
        case .letters: ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
        case .numbers: ["1234567890", "-/:;()$&@", ".,?!'"]
        case .punctuation: ["[]{}#%^*+=", "_\\|~<>€£¥", ".,?!'"]
        }
    }
}

struct KeyboardTypingRows: View {
    @Binding var page: KeyboardTypingPage
    let insert: (String) -> Void
    let delete: () -> Void
    @State private var uppercase = false

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let gap = width >= 600 ? min(96, width * 0.1) : 0
            VStack(spacing: 4) {
                ForEach(0..<3) { row in
                    let letters = Array(page.rows[row])
                    HStack(spacing: 2) {
                        if row == 2 {
                            let shift = page == .letters
                            let modifierTitle = shift ? (uppercase ? "⬆︎" : "⇧") : (page == .numbers ? "#+=" : "123")
                            KeyboardTypingKey(title: modifierTitle,
                                              label: shift ? "Shift" : (page == .numbers ? "More symbols" : "Numbers"),
                                              identifier: shift ? "keyboardKey-shift" : "keyboardKey-symbols",
                                              modifier: true, selected: shift && uppercase) {
                                if shift { uppercase.toggle() } else { page = page == .numbers ? .punctuation : .numbers }
                            }
                        }
                        ForEach(Array(letters.enumerated()), id: \.offset) { index, character in
                            if gap > 0, index == letters.count / 2 {
                                Color.clear.frame(width: gap).accessibilityHidden(true)
                            }
                            let letter = String(character)
                            let title = page == .letters && uppercase ? letter.uppercased() : letter
                            KeyboardTypingKey(title: title, label: title, identifier: "keyboardKey-\(letter)") {
                                insert(title)
                                uppercase = false
                            }
                        }
                        if row == 2 {
                            KeyboardTypingKey(title: "⌫", label: "Delete backward", identifier: "keyboardDeleteButton",
                                              modifier: true, repeats: true, action: delete)
                        }
                    }
                    .padding(.horizontal, row == 1 ? min(22, width / 20) : 0)
                }
            }
        }
        .onChange(of: page) { _, _ in uppercase = false }
    }
}

struct KeyboardTypingBottomRow: View {
    @Binding var page: KeyboardTypingPage
    let insert: (String) -> Void

    var body: some View {
        HStack(spacing: 4) {
            KeyboardTypingKey(title: page == .letters ? "123" : "ABC",
                              label: page == .letters ? "Numbers and punctuation" : "Letters",
                              identifier: "keyboardKey-layout", modifier: true) {
                page = page == .letters ? .numbers : .letters
            }
            .frame(width: 46, height: 46)
            KeyboardTypingKey(title: "space", label: "Space", identifier: "keyboardSpace") { insert(" ") }
                .frame(maxWidth: .infinity).frame(height: 46)
            KeyboardTypingKey(title: "↵", label: "Return", identifier: "keyboardReturnButton",
                              modifier: true) { insert("\n") }
                .frame(width: 46, height: 46)
        }
    }
}
