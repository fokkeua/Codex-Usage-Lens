import Foundation

enum Pricing {
    static let officialPricingURL = URL(string: "https://developers.openai.com/api/docs/pricing")!

    // Standard USD per million tokens, including 30-minute cache writes.
    // Keep the model patterns here authoritative for both offline and live prices.
    static let gpt6Prices: [ModelPrice] = [
        rate("gpt-6.3-astra*", input: 8, cached: 0.40, write: 10, output: 40),
        rate("gpt-6.2-sol*", input: 2, cached: 0.10, write: 2.50, output: 10),
        rate("gpt-6.2-astra*", input: 8, cached: 0.40, write: 10, output: 40),
        rate("gpt-6.1-sol*", input: 2, cached: 0.10, write: 2.50, output: 10),
        rate("gpt-6.1-terra*", input: 1, cached: 0.05, write: 1.25, output: 5),
        rate("gpt-6-astra*", input: 10, cached: 1, write: 12.50, output: 50),
        rate("gpt-6-sol*", input: 2, cached: 0.20, write: 2.50, output: 10),
        rate("gpt-6-luna*", input: 0.10, cached: 0.01, write: 0.125, output: 0.50),
    ]

    static let defaultPrices: [ModelPrice] = gpt6Prices + [
        rate("gpt-5.6-sol*", input: 5, cached: 0.50, write: 6.25, output: 30),
        rate("gpt-5.6", input: 5, cached: 0.50, write: 6.25, output: 30),
        rate("gpt-5.6-terra*", input: 2, cached: 0.20, write: 2.50, output: 12),
        rate("gpt-5.6-luna*", input: 0.20, cached: 0.02, write: 0.25, output: 1.20),
    ]

    static func modelID(for price: ModelPrice) -> String {
        let pattern = price.modelPattern
        if pattern == "gpt-5.6" { return "gpt-5.6-sol" }
        return pattern.hasSuffix("*") ? String(pattern.dropLast()) : pattern
    }

    private static func rate(
        _ pattern: String, input: Double, cached: Double, write: Double, output: Double
    ) -> ModelPrice {
        ModelPrice(
            modelPattern: pattern,
            inputPerMillion: input,
            cachedInputPerMillion: cached,
            cacheWritePerMillion: write,
            outputPerMillion: output,
            sourceURL: officialPricingURL.absoluteString,
            lastUpdated: Date(timeIntervalSince1970: 1_797_206_400), // 2026-12-14 UTC
            priorityMultiplier: 2
        )
    }

    static func price(for model: String, in prices: [ModelPrice]) -> ModelPrice? {
        CompiledPricingCatalog(prices: prices).price(for: model)
    }

    static func compiledCatalog(
        from prices: [ModelPrice]
    ) -> CompiledPricingCatalog {
        CompiledPricingCatalog(prices: prices)
    }

    static func cost(for record: UsageRecord, prices: [ModelPrice]) -> Double? {
        guard let price = price(for: record.model, in: prices) else {
            return nil
        }
        return cost(for: record, price: price)
    }

    static func cost(for record: UsageRecord, price: ModelPrice) -> Double {
        let million = 1_000_000.0
        // Above 272K input tokens, long-context rates apply to the entire request.
        let model = record.model.lowercased()
        let longContext = record.inputTokens > 272_000
            && (model.hasPrefix("gpt-5.6") || model.hasPrefix("gpt-6-") || model.hasPrefix("gpt-6."))
        let inputMultiplier = longContext ? 2.0 : 1.0
        let outputMultiplier = longContext ? 1.5 : 1.0
        let tier = record.serviceTier?.lowercased() ?? "default"
        let serviceMultiplier = ["fast", "priority"].contains(tier)
            ? max(1, price.priorityMultiplier ?? 2)
            : 1

        let uncached = Double(record.uncachedInputTokens) * price.inputPerMillion / million
        let cached = Double(record.cachedInputTokens) * price.cachedInputPerMillion / million
        let cacheWrite = Double(record.cacheWriteTokens) * price.cacheWritePerMillion / million
        // reasoningOutputTokens is a subset of outputTokens and is not added again.
        let output = Double(record.outputTokens) * price.outputPerMillion / million
        return serviceMultiplier * (inputMultiplier * (uncached + cached + cacheWrite)
            + outputMultiplier * output)
    }
}

/// An immutable resolver compiled once per catalog generation.
///
/// Exact rows use a dictionary and prefix rows use a UTF-8 trie. Insertion
/// deliberately keeps the first row at every terminal so duplicate ties retain
/// the same semantics as the table-order resolver.
struct CompiledPricingCatalog: Sendable {
    private struct PrefixNode: Sendable {
        var children: [UInt8: Int] = [:]
        var price: ModelPrice?
    }

    private var exact: [String: ModelPrice] = [:]
    private var prefixNodes: [PrefixNode] = [PrefixNode()]
    private var wildcard: ModelPrice?

    init(prices: [ModelPrice]) {
        exact.reserveCapacity(prices.count)
        prefixNodes.reserveCapacity(prices.count + 1)

        for price in prices {
            let pattern = price.modelPattern
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
                .precomposedStringWithCanonicalMapping
            guard !pattern.isEmpty else { continue }

            if pattern == "*" {
                if wildcard == nil {
                    wildcard = price
                }
                continue
            }

            guard pattern.hasSuffix("*") else {
                if exact[pattern] == nil {
                    exact[pattern] = price
                }
                continue
            }

            let prefix = String(pattern.dropLast())
            guard !prefix.isEmpty else {
                if wildcard == nil {
                    wildcard = price
                }
                continue
            }
            var nodeIndex = 0
            for byte in prefix.utf8 {
                if let existing = prefixNodes[nodeIndex].children[byte] {
                    nodeIndex = existing
                } else {
                    let newIndex = prefixNodes.count
                    prefixNodes.append(PrefixNode())
                    prefixNodes[nodeIndex].children[byte] = newIndex
                    nodeIndex = newIndex
                }
            }
            if prefixNodes[nodeIndex].price == nil {
                prefixNodes[nodeIndex].price = price
            }
        }
    }

    func price(for model: String) -> ModelPrice? {
        let candidate = model
            .lowercased()
            .precomposedStringWithCanonicalMapping
        if let exactPrice = exact[candidate] {
            return exactPrice
        }

        var nodeIndex = 0
        var longestPrefix: ModelPrice?
        for byte in candidate.utf8 {
            guard let next = prefixNodes[nodeIndex].children[byte] else {
                break
            }
            nodeIndex = next
            if let price = prefixNodes[nodeIndex].price {
                longestPrefix = price
            }
        }
        return longestPrefix ?? wildcard
    }
}

enum OfficialPricingCatalog {
    static let maximumResponseSize = 2 * 1024 * 1024
    static let maximumPricePerMillion = 10_000.0
    static let officialHost = "developers.openai.com"

    static let tableURL = Pricing.officialPricingURL.appendingPathExtension("md")

    static func fetch(
        completion: @escaping @MainActor @Sendable (
            Result<[ModelPrice], Error>
        ) -> Void
    ) {
        BoundedPricingPageLoader.load(url: tableURL, maximumBytes: maximumResponseSize) { result in
            let prices = Result {
                let data = try result.get()
                guard let markdown = String(data: data, encoding: .utf8) else {
                    throw PricingCatalogError.unreadable
                }
                return try parsePricing(markdown)
            }
            DispatchQueue.main.async { completion(prices) }
        }
    }

    static func parsePricing(_ markdown: String) throws -> [ModelPrice] {
        // The same models recur in Fast, Batch and other tables. Only the first
        // Standard table has the short-context rates used by the editor.
        let lines = markdown.split(whereSeparator: \.isNewline)
        guard let heading = lines.firstIndex(of: "### Standard pricing data") else {
            throw PricingCatalogError.unexpectedPage
        }
        let table = lines.dropFirst(heading + 1).prefix { $0.hasPrefix("|") && $0.hasSuffix("|") }
        func cells(_ line: Substring) -> [String] {
            line.dropFirst().dropLast()
                .split(separator: "|", maxSplits: 32, omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
        }
        let expected = [
            "Model", "Short context input", "Short context output",
            "Short context cached input", "Short context 30m write",
        ]
        guard let header = table.first else { throw PricingCatalogError.unexpectedPage }
        let columns = cells(header)
        guard columns.starts(with: expected), columns.count <= 32 else {
            throw PricingCatalogError.unexpectedPage
        }

        func amount(_ cell: String) throws -> Double {
            guard
                cell.wholeMatch(of: #/\$[0-9]{1,6}(?:\.[0-9]{1,6})?/#) != nil,
                let value = Double(cell.dropFirst()),
                isValidPrice(value)
            else { throw PricingCatalogError.invalidPrice }
            return value
        }

        let fetchedAt = Date()
        let supported = Set(Pricing.defaultPrices.map(Pricing.modelID))
        var rows: [String: [String]] = [:]
        for line in table.dropFirst(2) {
            let row = cells(line)
            guard let model = row.first, supported.contains(model) else { continue }
            guard row.count == columns.count, rows[model] == nil else {
                throw PricingCatalogError.unexpectedPage
            }
            rows[model] = row
        }
        return try Pricing.defaultPrices.map { price in
            guard let row = rows[Pricing.modelID(for: price)] else {
                throw PricingCatalogError.unexpectedPage
            }
            return try ModelPrice(
                modelPattern: price.modelPattern,
                inputPerMillion: amount(row[1]),
                cachedInputPerMillion: amount(row[3]),
                cacheWritePerMillion: amount(row[4]),
                outputPerMillion: amount(row[2]),
                sourceURL: Pricing.officialPricingURL.absoluteString,
                lastUpdated: fetchedAt,
                priorityMultiplier: price.priorityMultiplier
            )
        }
    }

    static func isValidPrice(_ value: Double) -> Bool {
        value.isFinite
            && value >= 0
            && value <= maximumPricePerMillion
    }

    static func isOfficialOrigin(_ url: URL?) -> Bool {
        guard
            let url,
            let components = URLComponents(
                url: url,
                resolvingAgainstBaseURL: false
            ),
            components.scheme?.lowercased() == "https",
            components.host?.lowercased() == officialHost,
            components.port == nil || components.port == 443,
            components.user == nil,
            components.password == nil
        else {
            return false
        }
        return true
    }

    static func redirectRequestIfAllowed(
        _ request: URLRequest
    ) -> URLRequest? {
        isOfficialOrigin(request.url) ? request : nil
    }

    static func validate(
        response: HTTPURLResponse,
        expectedURL: URL
    ) throws {
        guard (200...299).contains(response.statusCode) else {
            throw PricingCatalogError.invalidStatus(response.statusCode)
        }
        guard
            isOfficialOrigin(expectedURL),
            isOfficialOrigin(response.url)
        else {
            throw PricingCatalogError.unexpectedOrigin
        }
        guard response.mimeType?.lowercased() == "text/markdown" else {
            throw PricingCatalogError.unexpectedContentType
        }
        let expectedLength = response.expectedContentLength
        guard
            expectedLength < 0
                || expectedLength <= Int64(maximumResponseSize)
        else {
            throw PricingCatalogError.responseTooLarge
        }
    }
}

struct BoundedPricingBuffer {
    let maximumBytes: Int
    private(set) var data = Data()

    mutating func append(_ chunk: Data) throws {
        guard
            maximumBytes >= 0,
            data.count <= maximumBytes,
            chunk.count <= maximumBytes - data.count
        else {
            throw PricingCatalogError.responseTooLarge
        }
        data.append(chunk)
    }
}

final class BoundedPricingPageLoader:
    NSObject,
    URLSessionDataDelegate,
    @unchecked Sendable
{
    private let url: URL
    private let completion: (Result<Data, Error>) -> Void
    private var buffer: BoundedPricingBuffer
    private var responseValidated = false
    private var didComplete = false
    private var session: URLSession?

    private init(
        url: URL,
        maximumBytes: Int,
        completion: @escaping (Result<Data, Error>) -> Void
    ) {
        self.url = url
        self.completion = completion
        buffer = BoundedPricingBuffer(maximumBytes: maximumBytes)
    }

    static func load(
        url: URL,
        maximumBytes: Int,
        completion: @escaping (Result<Data, Error>) -> Void
    ) {
        let loader = BoundedPricingPageLoader(
            url: url,
            maximumBytes: maximumBytes,
            completion: completion
        )
        loader.start()
    }

    private func start() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 30
        let session = URLSession(
            configuration: configuration,
            delegate: self,
            delegateQueue: nil
        )
        self.session = session
        session.dataTask(with: url).resume()
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard
            let allowedRequest =
                OfficialPricingCatalog.redirectRequestIfAllowed(request)
        else {
            completionHandler(nil)
            task.cancel()
            finish(.failure(PricingCatalogError.unexpectedOrigin))
            return
        }
        completionHandler(allowedRequest)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        do {
            guard let response = response as? HTTPURLResponse else {
                throw PricingCatalogError.unreadable
            }
            try OfficialPricingCatalog.validate(
                response: response,
                expectedURL: url
            )
            responseValidated = true
            completionHandler(.allow)
        } catch {
            completionHandler(.cancel)
            finish(.failure(error))
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive data: Data
    ) {
        guard !didComplete else { return }
        do {
            try buffer.append(data)
        } catch {
            dataTask.cancel()
            finish(.failure(error))
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard !didComplete else { return }
        if let error {
            finish(.failure(error))
        } else if responseValidated {
            finish(.success(buffer.data))
        } else {
            finish(.failure(PricingCatalogError.unreadable))
        }
    }

    private func finish(_ result: Result<Data, Error>) {
        guard !didComplete else { return }
        didComplete = true
        completion(result)
        session?.finishTasksAndInvalidate()
        session = nil
    }
}

enum PricingCatalogError: LocalizedError, Equatable {
    case unreadable
    case unexpectedPage
    case invalidStatus(Int)
    case unexpectedOrigin
    case unexpectedContentType
    case responseTooLarge
    case invalidPrice

    var errorDescription: String? {
        switch self {
        case .unreadable:
            "Не удалось загрузить официальную таблицу цен."
        case .unexpectedPage:
            "Формат официальной таблицы цен изменился. Сохранены предыдущие цены."
        case .invalidStatus(let status):
            "Официальная страница цен вернула HTTP \(status). Сохранена предыдущая таблица."
        case .unexpectedOrigin:
            "Страница цен перенаправлена за пределы официального HTTPS-хоста."
        case .unexpectedContentType:
            "Таблица цен пришла в неожиданном формате. Сохранены предыдущие цены."
        case .responseTooLarge:
            "Официальная страница цен превышает лимит 2 МБ."
        case .invalidPrice:
            "Официальная страница содержит недопустимое значение цены."
        }
    }
}
