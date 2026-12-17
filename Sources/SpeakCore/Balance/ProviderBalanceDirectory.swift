import Foundation

/// A provider account that one or more stored credentials unlock.
///
/// The account, not the credential, is the unit a balance belongs to. Deepgram
/// writes one Keychain item that both the transcription card and the voice
/// output card read, and ElevenLabs, Soniox, Cartesia and the rest share a
/// single key across speech-to-text and text-to-speech. Fetching per card
/// would ask the same provider the same question twice and print the same
/// figure twice, so every lookup resolves to an account first and only the
/// account's `primaryCredentialIdentifier` renders the balance.
public struct ProviderBalanceAccount: Sendable, Equatable, Identifiable {
    /// Why an account does or does not show a balance figure.
    public enum Support: Sendable, Equatable {
        /// The provider documents a balance or allowance endpoint this app reads.
        case balance
        /// No readable balance contract: the card offers a billing link instead.
        /// The reason is shown to the user so the omission is explained rather
        /// than silent.
        case billingLinkOnly(reason: String)
    }

    public let id: String
    public let displayName: String
    /// Every Keychain identifier that unlocks this account.
    public let credentialIdentifiers: [String]
    /// The identifier whose settings card owns the balance display.
    public let primaryCredentialIdentifier: String
    public let support: Support
    public let billingURL: URL?

    /// Builds an account, or `nil` when the definition could not honour the
    /// lookup and deduplication rules above.
    ///
    /// An account with no credentials has nothing to look up, and a primary
    /// identifier that is not one of its own credentials would render a
    /// balance on a card that never resolves to this account. Both are
    /// rejected here rather than indexing an empty array or leaving a broken
    /// mapping behind.
    public init?(
        id: String,
        displayName: String,
        credentialIdentifiers: [String],
        primaryCredentialIdentifier: String? = nil,
        support: Support,
        billingURL: String
    ) {
        guard let firstIdentifier = credentialIdentifiers.first else { return nil }
        let primary = primaryCredentialIdentifier ?? firstIdentifier
        guard credentialIdentifiers.contains(primary) else { return nil }

        self.id = id
        self.displayName = displayName
        self.credentialIdentifiers = credentialIdentifiers
        self.primaryCredentialIdentifier = primary
        self.support = support
        self.billingURL = URL(string: billingURL)
    }
}

/// The canonical account list: which provider accounts exist, which stored
/// credentials belong to each, and whether a balance can honestly be shown.
///
/// The default is a billing link. An account is promoted to `.balance` only
/// where the vendor documents an endpoint that reports what the account holds.
public enum ProviderBalanceDirectory {
    /// Every account definition here is a literal with a non-empty credential
    /// list and a member primary identifier, so nothing is dropped; the
    /// `compactMap` is what keeps a future malformed entry out of the
    /// directory instead of it becoming a broken lookup.
    public static let accounts: [ProviderBalanceAccount] = [ProviderBalanceAccount?]([
        ProviderBalanceAccount(
            id: "deepgram",
            displayName: "Deepgram",
            credentialIdentifiers: [ProviderCredentialCatalogue.apiKeyIdentifier(for: "deepgram")],
            support: .balance,
            billingURL: "https://console.deepgram.com/project"
        ),
        ProviderBalanceAccount(
            id: "revai",
            displayName: "Rev.ai",
            credentialIdentifiers: [ProviderCredentialCatalogue.apiKeyIdentifier(for: "revai")],
            support: .balance,
            billingURL: "https://www.rev.ai/account"
        ),
        ProviderBalanceAccount(
            id: "elevenlabs",
            displayName: "ElevenLabs",
            credentialIdentifiers: [ProviderCredentialCatalogue.apiKeyIdentifier(for: "elevenlabs")],
            support: .balance,
            billingURL: "https://elevenlabs.io/app/subscription"
        ),
        ProviderBalanceAccount(
            id: "openrouter",
            displayName: "OpenRouter",
            credentialIdentifiers: [ProviderCredentialCatalogue.apiKeyIdentifier(for: "openrouter")],
            support: .balance,
            billingURL: "https://openrouter.ai/credits"
        ),
        ProviderBalanceAccount(
            id: "openai",
            displayName: "OpenAI",
            // One OpenAI account, two cards: transcription and voice output
            // write separate Keychain items but bill to the same organisation.
            credentialIdentifiers: [
                ProviderCredentialCatalogue.apiKeyIdentifier(for: "openai"),
                ProviderCredentialCatalogue.apiKeyIdentifier(for: "openai.tts")
            ],
            primaryCredentialIdentifier: ProviderCredentialCatalogue.apiKeyIdentifier(for: "openai"),
            support: .billingLinkOnly(
                reason: "OpenAI's admin API reports costs already incurred, not a wallet balance, "
                    + "and it needs an admin key this app does not hold."
            ),
            billingURL: "https://platform.openai.com/settings/organization/billing/overview"
        ),
        ProviderBalanceAccount(
            id: "alibaba",
            displayName: "Alibaba Model Studio",
            credentialIdentifiers: [AlibabaSpeechConfiguration.credentialIdentifier],
            support: .billingLinkOnly(
                reason: "Speak cannot read an Alibaba balance with this Model Studio key. "
                    + "Check billing in your account's console."
            ),
            billingURL: "https://bailian.console.aliyun.com"
        ),
        ProviderBalanceAccount(
            id: "azure",
            displayName: "Azure",
            credentialIdentifiers: [AzureSpeechConfiguration.credentialIdentifier],
            support: .billingLinkOnly(
                reason: "Azure balances need a separate billing sign-in and an offer eligibility check, "
                    + "which a Speech resource key cannot perform."
            ),
            billingURL: "https://portal.azure.com/#view/Microsoft_Azure_GTM/ModernBillingMenuBlade"
        ),
        ProviderBalanceAccount(
            id: "cartesia",
            displayName: "Cartesia",
            credentialIdentifiers: [ProviderCredentialCatalogue.apiKeyIdentifier(for: "cartesia")],
            support: .billingLinkOnly(
                reason: "Cartesia's credits endpoint reports admin usage rather than a spendable wallet, "
                    + "so it is not shown here as a balance."
            ),
            billingURL: "https://play.cartesia.ai/subscription"
        ),
        ProviderBalanceAccount(
            id: "soniox",
            displayName: "Soniox",
            credentialIdentifiers: [ProviderCredentialCatalogue.apiKeyIdentifier(for: "soniox")],
            support: .billingLinkOnly(
                reason: "Soniox reports consumed usage rather than a wallet balance."
            ),
            billingURL: "https://console.soniox.com/billing"
        ),
        ProviderBalanceAccount(
            id: "xai",
            displayName: "xAI",
            credentialIdentifiers: [ProviderCredentialCatalogue.apiKeyIdentifier(for: "xai")],
            support: .billingLinkOnly(
                reason: "xAI's management billing API needs a separate management key, "
                    + "which an inference key does not provide."
            ),
            billingURL: "https://console.x.ai"
        ),
        ProviderBalanceAccount(
            id: "assemblyai",
            displayName: "AssemblyAI",
            credentialIdentifiers: [ProviderCredentialCatalogue.apiKeyIdentifier(for: "assemblyai")],
            support: .billingLinkOnly(reason: Self.noDocumentedContract),
            billingURL: "https://www.assemblyai.com/app/account"
        ),
        ProviderBalanceAccount(
            id: "anthropic",
            displayName: "Anthropic",
            credentialIdentifiers: [ProviderCredentialCatalogue.apiKeyIdentifier(for: "anthropic")],
            support: .billingLinkOnly(reason: Self.noDocumentedContract),
            billingURL: "https://platform.claude.com/settings/billing"
        ),
        ProviderBalanceAccount(
            id: "gladia",
            displayName: "Gladia",
            credentialIdentifiers: [ProviderCredentialCatalogue.apiKeyIdentifier(for: "gladia")],
            support: .billingLinkOnly(reason: Self.noDocumentedContract),
            billingURL: "https://app.gladia.io"
        ),
        ProviderBalanceAccount(
            id: "groq",
            displayName: "Groq",
            credentialIdentifiers: [ProviderCredentialCatalogue.apiKeyIdentifier(for: "groq")],
            support: .billingLinkOnly(reason: Self.noDocumentedContract),
            billingURL: "https://console.groq.com/settings/billing"
        ),
        ProviderBalanceAccount(
            id: "google",
            displayName: GeminiTranscribeModels.providerDisplayName,
            credentialIdentifiers: [ProviderCredentialCatalogue.apiKeyIdentifier(for: "google")],
            support: .billingLinkOnly(reason: Self.noDocumentedContract),
            billingURL: "https://aistudio.google.com/app/plan_information"
        ),
        ProviderBalanceAccount(
            id: "mistral",
            displayName: "Mistral",
            credentialIdentifiers: [ProviderCredentialCatalogue.apiKeyIdentifier(for: "mistral")],
            support: .billingLinkOnly(reason: Self.noDocumentedContract),
            billingURL: "https://console.mistral.ai/billing"
        ),
        ProviderBalanceAccount(
            id: "speechmatics",
            displayName: "Speechmatics",
            credentialIdentifiers: [ProviderCredentialCatalogue.apiKeyIdentifier(for: "speechmatics")],
            support: .billingLinkOnly(reason: Self.noDocumentedContract),
            billingURL: "https://portal.speechmatics.com"
        ),
        ProviderBalanceAccount(
            id: "meta",
            displayName: "Meta",
            credentialIdentifiers: [ProviderCredentialCatalogue.apiKeyIdentifier(for: "meta")],
            support: .billingLinkOnly(reason: Self.noDocumentedContract),
            billingURL: "https://llama.developer.meta.com"
        ),
        ProviderBalanceAccount(
            id: "modulate",
            displayName: "Modulate",
            credentialIdentifiers: [ProviderCredentialCatalogue.apiKeyIdentifier(for: "modulate")],
            support: .billingLinkOnly(reason: Self.noDocumentedContract),
            billingURL: "https://modulate.ai"
        )
    ]).compactMap { $0 } + FileSpeechProvider.allCases.compactMap { provider in
        ProviderBalanceAccount(
            id: provider.rawValue, displayName: provider.metadata.displayName,
            credentialIdentifiers: [provider.metadata.apiKeyIdentifier],
            support: .billingLinkOnly(reason: Self.noDocumentedContract),
            billingURL: provider.metadata.website
        )
    }

    private static let noDocumentedContract =
        "This provider publishes no balance endpoint we can read, so Speak links to its billing page instead."

    private static let accountsByCredential: [String: ProviderBalanceAccount] = {
        var mapping: [String: ProviderBalanceAccount] = [:]
        for account in accounts {
            for identifier in account.credentialIdentifiers {
                mapping[identifier] = account
            }
        }
        return mapping
    }()

    public static func account(forCredentialIdentifier identifier: String) -> ProviderBalanceAccount? {
        accountsByCredential[identifier]
    }

    public static func account(id: String) -> ProviderBalanceAccount? {
        accounts.first { $0.id == id }
    }

    /// Whether this credential's card is the one that shows the account's
    /// balance. The deduplication rule lives here so both platforms obey it.
    public static func isPrimaryCredential(_ identifier: String) -> Bool {
        account(forCredentialIdentifier: identifier)?.primaryCredentialIdentifier == identifier
    }

    public static func searchKeywords(forCredentialIdentifier identifier: String) -> [String] {
        guard let account = account(forCredentialIdentifier: identifier),
              account.primaryCredentialIdentifier == identifier else { return [] }
        switch account.support {
        case .balance: return ["balance", "credit", "credits", "billing"]
        case .billingLinkOnly: return ["billing"]
        }
    }
}
