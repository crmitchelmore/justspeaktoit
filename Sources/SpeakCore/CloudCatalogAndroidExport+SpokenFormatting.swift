extension CloudCatalogAndroidExport {
    struct SpokenStyle: Encodable {
        let id, displayName, summary: String
    }

    /// Android implements the traversal; its ordered commands, styles and insertion rules come from SpeakCore.
    struct SpokenFormatting: Encodable {
        let enabled = SpokenTextFormatterOptions.portableDefaults.enabled
        let defaultStyle = SpokenTextFormatterOptions.portableDefaults.stylePreset
        let styles = DictationStylePreset.allCases.map {
            SpokenStyle(id: $0.id, displayName: $0.displayName, summary: $0.summary)
        }
        let emailPattern = SpokenTextFormatter.emailPattern
        let dotPattern = SpokenTextFormatter.dotPattern
        let handlePattern = SpokenTextFormatter.handlePattern
        let bulletPattern = SpokenTextFormatter.bulletPattern
        let numberGuards = SpokenTextFormatter.numberGuards
        let numberedItems = SpokenTextFormatter.numberedItems.map { [$0.0, $0.1] }
        let punctuation = SpokenTextFormatter.punctuation.map { [$0.0, $0.1] }
        let spacing = SpokenTextFormatter.spacing.map { [$0.0, $0.1] }
        let notesPattern = SpokenTextFormatter.notesPattern
        let casualLimit = SpokenTextFormatter.casualLimit
        let attachingPunctuation = String(KeyboardTextInsertionFormatter.attachingLeadingPunctuation.sorted())
        let sentenceEndings = String(KeyboardTextInsertionFormatter.sentenceEndingCharacters.sorted())
        let openingWrappers = String(KeyboardTextInsertionFormatter.sentenceOpeningWrappers.sorted())
        let closingWrappers = String(KeyboardTextInsertionFormatter.sentenceClosingWrappers.sorted())
        let pronouns = KeyboardTextInsertionFormatter.englishFirstPersonPronouns.sorted()
    }
}
