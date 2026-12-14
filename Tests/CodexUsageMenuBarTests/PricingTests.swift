import Foundation
import Testing
@testable import CodexUsageMenuBar

@Test("Стоимость учитывает uncached, cache read, cache write и output отдельно")
func calculatesAPEquivalentCost() throws {
    let price = ModelPrice(
        modelPattern: "test-model",
        inputPerMillion: 2,
        cachedInputPerMillion: 0.2,
        cacheWritePerMillion: 2.5,
        outputPerMillion: 10
    )
    let record = UsageRecord(
        timestamp: Date(),
        model: "test-model",
        inputTokens: 1_000_000,
        cachedInputTokens: 200_000,
        cacheWriteTokens: 100_000,
        outputTokens: 100_000,
        source: "test"
    )

    let cost = try #require(Pricing.cost(for: record, prices: [price]))
    #expect(abs(cost - 2.69) < 0.000_001)
}

@Test("Шаблон со звездочкой сопоставляет префикс модели")
func matchesPricePrefix() {
    let price = ModelPrice(
        modelPattern: "gpt-5.6-*",
        inputPerMillion: 1,
        cachedInputPerMillion: 0.1,
        outputPerMillion: 6
    )

    #expect(price.matches(model: "gpt-5.6-terra"))
    #expect(!price.matches(model: "gpt-5.5"))
}

@Test("Точная цена приоритетнее wildcard независимо от порядка строк")
func exactPriceWinsOverWildcard() throws {
    let fallback = ModelPrice(
        modelPattern: "*",
        inputPerMillion: 1,
        cachedInputPerMillion: 0,
        outputPerMillion: 1
    )
    let prefix = ModelPrice(
        modelPattern: "gpt-5.6-*",
        inputPerMillion: 2,
        cachedInputPerMillion: 0,
        outputPerMillion: 2
    )
    let exact = ModelPrice(
        modelPattern: "GPT-5.6-TERRA",
        inputPerMillion: 3,
        cachedInputPerMillion: 0,
        outputPerMillion: 3
    )

    let resolved = try #require(
        Pricing.price(
            for: "gpt-5.6-terra",
            in: [fallback, prefix, exact]
        )
    )
    #expect(resolved.id == exact.id)
}

@Test("Самый длинный prefix wildcard приоритетнее короткого")
func longestPricePrefixWins() throws {
    let short = ModelPrice(
        modelPattern: "gpt-*",
        inputPerMillion: 1,
        cachedInputPerMillion: 0,
        outputPerMillion: 1
    )
    let long = ModelPrice(
        modelPattern: "gpt-5.6-*",
        inputPerMillion: 2,
        cachedInputPerMillion: 0,
        outputPerMillion: 2
    )

    let resolved = try #require(
        Pricing.price(for: "gpt-5.6-terra", in: [short, long])
    )
    #expect(resolved.id == long.id)
}

@Test("Дубликаты одинаковой специфичности разрешаются первой строкой")
func firstDuplicatePriceWins() throws {
    let first = ModelPrice(
        modelPattern: " gpt-5.6-terra ",
        inputPerMillion: 1,
        cachedInputPerMillion: 0,
        outputPerMillion: 1
    )
    let duplicate = ModelPrice(
        modelPattern: "GPT-5.6-TERRA",
        inputPerMillion: 99,
        cachedInputPerMillion: 0,
        outputPerMillion: 99
    )

    let resolved = try #require(
        Pricing.price(for: "gpt-5.6-terra", in: [first, duplicate])
    )
    #expect(resolved.id == first.id)
}

@Test("Exact pricing сохраняет Unicode canonical equivalence")
func exactPriceUsesCanonicalUnicodeEquivalence() throws {
    let composed = ModelPrice(
        modelPattern: "modèle-café",
        inputPerMillion: 7,
        cachedInputPerMillion: 0,
        outputPerMillion: 7
    )
    let decomposedCandidate = "mode\u{300}le-cafe\u{301}"

    let resolved = try #require(
        Pricing.price(for: decomposedCandidate, in: [composed])
    )
    #expect(resolved.id == composed.id)
}

@Test("Prefix pricing сохраняет Unicode canonical equivalence")
func prefixPriceUsesCanonicalUnicodeEquivalence() throws {
    let decomposedPattern = ModelPrice(
        modelPattern: "cafe\u{301}-*",
        inputPerMillion: 8,
        cachedInputPerMillion: 0,
        outputPerMillion: 8
    )

    let resolved = try #require(
        Pricing.price(for: "CAFÉ-TERRA", in: [decomposedPattern])
    )
    #expect(resolved.id == decomposedPattern.id)
}

@Test("Pricing не обрезает пробелы в имени модели")
func priceCandidateWhitespaceRemainsSignificant() {
    let exact = ModelPrice(
        modelPattern: "gpt-test",
        inputPerMillion: 1,
        cachedInputPerMillion: 0,
        outputPerMillion: 1
    )

    #expect(Pricing.price(for: " gpt-test ", in: [exact]) == nil)
}

@Test("ModelPrice ограничивает pattern сразу при присваивании")
func modelPricePatternIsBoundedOnMutation() {
    var price = ModelPrice(
        modelPattern: "initial",
        inputPerMillion: 1,
        cachedInputPerMillion: 0,
        outputPerMillion: 1
    )

    price.modelPattern = String(repeating: "é", count: 1_000)

    #expect(price.modelPattern.utf8.count <= UsageLimits.maximumModelBytes)
    #expect(!price.modelPattern.isEmpty)
}

// Deliberately different Astra prices distinguish downloaded values from defaults.
let pricingTableFixture = """
### Standard pricing data

| Model | Short context input | Short context output | Short context cached input | Short context 30m write | Short context 12h write |
| --- | --- | --- | --- | --- | --- |
| gpt-6.3-astra | $9.00 | $45.00 | $0.45 | $11.30 | $22.50 |
| gpt-6.2-sol | $2.00 | $10.00 | $0.10 | $2.50 | $5.00 |
| gpt-6.1-terra | $1.00 | $5.00 | $0.05 | $1.25 | $2.50 |
| gpt-6-luna | $0.10 | $0.50 | $0.01 | $0.125 | $0.25 |
| gpt-6.2-astra | $8.00 | $40.00 | $0.40 | $10.00 | $20.00 |
| gpt-6-astra | $10.00 | $50.00 | $1.00 | $12.50 | $25.00 |
| gpt-6.1-sol | $2.00 | $10.00 | $0.10 | $2.50 | $5.00 |
| gpt-6-sol | $2.00 | $10.00 | $0.20 | $2.50 | $5.00 |
| gpt-5.6-sol | $5.00 | $30.00 | $0.50 | $6.25 | $12.50 |
| gpt-5.6-terra | $2.00 | $12.00 | $0.20 | $2.50 | $5.00 |
| gpt-5.6-luna | $0.20 | $1.20 | $0.02 | $0.25 | $0.50 |
| other-model | - | - | - | - | - |

### Fast pricing data
| gpt-6.3-astra | $16.00 | $80.00 | $0.80 | $20.00 | $40.00 |
"""

@Test("Встроенные цены GPT-6 различают поколения, кэш и снимки моделей")
func gpt6ModelPrices() throws {
    let catalog = Pricing.compiledCatalog(from: Pricing.defaultPrices)
    let rates: [(String, Double, Double, Double, Double)] = [
        ("gpt-6.3-astra", 8, 0.40, 10, 40),
        ("gpt-6.2-astra", 8, 0.40, 10, 40),
        ("gpt-6.2-sol", 2, 0.10, 2.50, 10),
        ("gpt-6.1-sol", 2, 0.10, 2.50, 10),
        ("gpt-6.1-terra", 1, 0.05, 1.25, 5),
        ("gpt-6-astra", 10, 1, 12.50, 50),
        ("gpt-6-sol", 2, 0.20, 2.50, 10),
        ("gpt-6-luna", 0.10, 0.01, 0.125, 0.50),
    ]
    for (model, input, cached, write, output) in rates {
        let price = try #require(catalog.price(for: model))
        #expect(price.inputPerMillion == input)
        #expect(price.cachedInputPerMillion == cached)
        #expect(price.cacheWritePerMillion == write)
        #expect(price.outputPerMillion == output)
        #expect(catalog.price(for: model.uppercased() + "-2026-12-01") == price)
    }
    #expect(catalog.price(for: "gpt-6") == nil)
    #expect(catalog.price(for: "gpt-6.3-other") == nil)
    #expect(catalog.price(for: "codex-auto-review") == nil)
}

@Test("Для GPT-6 долгий контекст начинается строго после 272 000 входных токенов")
func gpt6LongContextBoundaryAndFastTier() throws {
    var record = UsageRecord(
        timestamp: Date(),
        model: "GPT-6.2-SOL",
        inputTokens: 272_000,
        cachedInputTokens: 100_000,
        cacheWriteTokens: 20_000,
        outputTokens: 10_000,
        source: "test"
    )
    let standard = try #require(Pricing.cost(for: record, prices: Pricing.defaultPrices))
    #expect(abs(standard - 0.464) < 0.000_001)

    record.inputTokens += 1
    record.serviceTier = "fast"
    let fast = try #require(Pricing.cost(for: record, prices: Pricing.defaultPrices))
    #expect(abs(fast - 1.756008) < 0.000_001)
}

@Test("У всех демо-моделей GPT-6 есть цена и свой стабильный цвет")
func gpt6DemoCoverage() throws {
    let demo = try DemoUsageSource().load()
    let models = Set(demo.map(\.model))
    #expect(models.count == 8)
    #expect(Set(models.map { ModelPalette.color(for: $0) }).count == models.count)
    let catalog = Pricing.compiledCatalog(from: Pricing.defaultPrices)
    for model in models {
        #expect(catalog.price(for: model) != nil)
        #expect(ModelPalette.color(for: model) == ModelPalette.color(for: model.uppercased() + "-2026-12-01"))
    }
}
