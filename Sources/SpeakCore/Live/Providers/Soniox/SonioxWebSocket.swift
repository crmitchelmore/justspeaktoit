import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Both permanent and temporary credentials authenticate on the WebSocket upgrade.
public enum SonioxWebSocket {
    public static func request(to endpoint: URL, apiKey: String) -> URLRequest {
        var request = URLRequest(url: endpoint)
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        return request
    }

    static func failureMessage(code: Int) -> String {
        switch code {
        case 400: "Soniox rejected the streaming request."
        case 401, 403: "Soniox rejected the API key."
        case 429: "Soniox reached a streaming limit. Try again later."
        default: "Soniox could not complete the stream."
        }
    }
}
