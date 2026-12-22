import Foundation

enum AnalyzerError: String, LocalizedError {
    case feed = "Couldn’t read the CVE feed. Try updating again."
    case login = "Couldn’t verify the ChatGPT sign-in. Please sign in again."
    case browser = "Couldn’t start browser sign-in. Check your default browser and try again."
    case timeout = "Sign-in timed out. Please try again."
    case permission = "ChatGPT plan usage wasn’t approved. Check plan eligibility and access in ChatGPT settings."
    case expired = "Your ChatGPT session expired. Please sign in again."
    case limit = "ChatGPT usage is limited. Check your plan usage or try later."
    case service = "The service couldn’t complete this request. Please try again."
    case incomplete = "ChatGPT didn’t complete the review. No partial findings were used."
    case reference = "The review cited a CVE outside this snapshot. Please retry or use the local matches."
    var errorDescription: String? { rawValue }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum AnalyzerNetwork {
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 120
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }()

    static func check(_ response: URLResponse) throws {
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: return
        case 401: throw AnalyzerError.expired
        case 403: throw AnalyzerError.permission
        case 429: throw AnalyzerError.limit
        default: throw AnalyzerError.service
        }
    }

    static func fetch(_ request: URLRequest, limit: Int = 2_000_000) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        try check(response)
        guard data.count <= limit else { throw AnalyzerError.service }
        return data
    }
}

struct Catalogs {
    var kev: AdvisoryFeed?
    var nvd: AdvisoryFeed?
    var checked = Date()
    var available: Bool { kev != nil || nvd != nil }

    static func refresh() async -> Self {
        async let kev = load("https://www.cisa.gov/sites/default/files/feeds/known_exploited_vulnerabilities.json",
                             parse: AdvisoryFeed.kev)
        async let nvd = load("https://nvd.nist.gov/feeds/json/cve/2.0/nvdcve-2.0-recent.json.gz") {
            try AdvisoryFeed.nvd(AdvisoryFeed.gunzip($0))
        }
        return await Self(kev: kev, nvd: nvd)
    }

    private static func load(_ endpoint: String, parse: (Data) throws -> AdvisoryFeed) async -> AdvisoryFeed? {
        let request = URLRequest(url: URL(string: endpoint)!, cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: 30)
        do {
            let data = try await AnalyzerNetwork.fetch(request, limit: 20_000_000)
            try Task.checkCancellation()
            return try parse(data)
        } catch { return nil }
    }
}
