import AppKit
import XCTest
@testable import Search

@MainActor
final class WikipediaPreviewTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testOnlyPlainSearchesProduceAQuestion() throws {
        let question = try XCTUnwrap(WikipediaPreview.question(for: "  compass rose  "))
        let parts = try XCTUnwrap(URLComponents(url: question, resolvingAgainstBaseURL: false))
        XCTAssertEqual(parts.scheme, "https")
        XCTAssertEqual(parts.host, "en.wikipedia.org")
        XCTAssertEqual(parts.path, "/w/rest.php/v1/search/page")
        XCTAssertEqual(parts.queryItems?.first(where: { $0.name == "q" })?.value, "compass rose")

        for input in ["", "ab", "https://example.org", "see /private/name", "contact me@example.org", "123456"] {
            XCTAssertNil(WikipediaPreview.question(for: input), input)
        }
    }

    func testPreviewUsesArticleTitleAndDescription() throws {
        let answer = #"{"pages":[{"key":"Compass_rose","title":"Compass rose","description":"Figure showing compass directions"}]}"#
        let offer = try XCTUnwrap(WikipediaPreview.parse(Data(answer.utf8), matching: "compass rose")).offer
        XCTAssertEqual(offer.key, "Compass rose")
        XCTAssertEqual(offer.title, "Figure showing compass directions")
        XCTAssertEqual(offer.url.absoluteString, "https://en.wikipedia.org/wiki/Compass_rose")
        XCTAssertEqual(offer.kind, .wikipedia)
        XCTAssertFalse(offer.kind.isPlace, "the article must not become an automatic top hit")
        XCTAssertNil(WikipediaPreview.parse(Data(#"{"pages":[]}"#.utf8), matching: "compass rose"))
    }

    func testSearchResponseExposesDirectPosterURL() throws {
        let data = Data(#"""
        {"pages":[{"key":"UFC_334","title":"UFC 334","description":"Mixed martial arts event",
          "thumbnail":{"url":"//upload.wikimedia.org/wikipedia/en/thumb/a/ab/Poster.jpg/80px-Poster.jpg?tracking=1"}}]}
        """#.utf8)
        let result = try XCTUnwrap(WikipediaPreview.parse(data, matching: "ufc 334"))
        XCTAssertNil(result.thumbnail)
        XCTAssertEqual(result.posterURL?.absoluteString, "https://upload.wikimedia.org/wikipedia/en/thumb/a/ab/Poster.jpg/80px-Poster.jpg")
    }

    func testSuggestionArtworkRequiresAnUnambiguousTitle() {
        let candidates = Data(#"""
        {"pages":[
          {"key":"UFC_334","title":"UFC 334","description":"Mixed martial arts event"},
          {"key":"UFC_335","title":"UFC 335","description":"Mixed martial arts event",
           "thumbnail":{"url":"//upload.wikimedia.org/wikipedia/commons/thumb/a/ab/Event.jpg/80px-Event.jpg"}}
        ]}
        """#.utf8)
        XCTAssertEqual(WikipediaPreview.parse(candidates, matching: "ufc 335", exactOnly: true)?.thumbnail?.filename,
                       "Event.jpg")
        XCTAssertNil(WikipediaPreview.parse(candidates, matching: "ufc 33", exactOnly: true))
        XCTAssertNil(WikipediaPreview.artworkQuestion(for: "ufc 335 tickets"))
        XCTAssertNil(WikipediaPreview.artworkQuestion(for: "ufc"))
        XCTAssertNotNil(WikipediaPreview.artworkQuestion(for: "revengeseekerz"))
        XCTAssertTrue(WikipediaPreview.completesTitle("revengeseekerz", from: "revengeseeke"))
    }

    func testPartialNameRequiresMatchingTitlePrefix() {
        let candidates = Data(#"""
        {"pages":[
          {"key":"Conor_Woodman","title":"Conor Woodman","description":"Irish author"},
          {"key":"Conor_McGregor","title":"Conor McGregor","description":"Irish mixed martial artist"}
        ]}
        """#.utf8)
        XCTAssertEqual(WikipediaPreview.parse(candidates, matching: "conor m")?.offer.key, "Conor McGregor")
        XCTAssertNil(WikipediaPreview.parse(candidates, matching: "conor x"))
        let fighter = Data(#"{"pages":[{"key":"Loneer_Kavanagh","title":"Lone'er Kavanagh","description":"English mixed martial artist"}]}"#.utf8)
        XCTAssertEqual(WikipediaPreview.parse(fighter, matching: "loneer")?.offer.key, "Lone'er Kavanagh")
        XCTAssertTrue(WikipediaPreview.completesTitle("Lone’er Kavanagh", from: "loneer"))
        XCTAssertTrue(WikipediaPreview.completesTitle("Ian Curtis", from: "ian curt"))
        XCTAssertFalse(WikipediaPreview.completesTitle("Ian Curtis death", from: "ian curt"))

        let partial = Data(#"""
        {"pages":[
          {"key":"Lady_Jane_Grey","title":"Lady Jane Grey","description":"English noblewoman",
           "excerpt":"Lady Jane was removed from the throne.","thumbnail":{"url":"//thumb.wikimedia.org/wikipedia/commons/thumb/7/7a/Jane.jpg/60px-Jane.jpg"}},
          {"key":"Jane_Remover","title":"Jane Remover","description":"American recording artist"}]}
        """#.utf8)
        XCTAssertEqual(WikipediaPreview.parse(partial, matching: "jane remove")?.offer.key, "Jane Remover")
    }

    func testOnlyClearTopicsReceivePreviews() throws {
        let data = Data(#"""
        {"pages":[
          {"key":"LeBron_James","title":"LeBron James","description":"American basketball player (born 1984)",
           "thumbnail":{"url":"//thumb.wikimedia.org/wikipedia/commons/thumb/7/7a/LeBron.jpg/60px-LeBron.jpg?utm_source=wiki"}},
          {"key":"Lebrón","title":"Lebrón","description":"Surname list"}
        ]}
        """#.utf8)
        XCTAssertNil(WikipediaPreview.parse(data, matching: "LeBron trade rumors"))
        let match = try XCTUnwrap(WikipediaPreview.parse(data, matching: "lebron"))
        XCTAssertEqual(match.offer.key, "LeBron James")
        let prefixMatch = try XCTUnwrap(WikipediaPreview.parse(data, matching: "lebron jame"))
        XCTAssertEqual(prefixMatch.offer.key, "LeBron James")
        XCTAssertEqual(match.thumbnail?.filename, "LeBron.jpg")

        let mma = Data(#"""
        {"pages":[
          {"key":"Khabib_Nurmagomedov","title":"Khabib Nurmagomedov","description":"Russian mixed martial artist (born 1988)",
           "excerpt":"Khabib Abdulmanapovich Nurmagomedov is a Russian former MMA fighter.",
           "thumbnail":{"url":"//thumb.wikimedia.org/wikipedia/commons/thumb/1/1a/Khabib.jpg/60px-Khabib.jpg"}},
          {"key":"Khabib","title":"Khabib","description":"Name list","thumbnail":null}
        ]}
        """#.utf8)
        XCTAssertEqual(WikipediaPreview.parse(mma, matching: "khabib")?.offer.key, "Khabib Nurmagomedov")
        XCTAssertEqual(WikipediaPreview.parse(mma, matching: "mma fighters")?.offer.key, "Khabib Nurmagomedov")

        let ww2 = Data(#"""
        {"pages":[
          {"key":"World_War_II","title":"World War II","description":"Global war from 1939 to 1945"}
        ]}
        """#.utf8)
        XCTAssertEqual(WikipediaPreview.parse(ww2, matching: "world war 2")?.offer.key, "World War II")
        XCTAssertNil(match.thumbnail?.url.query)
        XCTAssertNil(WikipediaPreview.Thumbnail("https://example.com/wikipedia/commons/thumb/7/7a/x.jpg/60px-x.jpg"))
        XCTAssertNil(WikipediaPreview.Thumbnail("//thumb.wikimedia.org/wikipedia/en/thumb/7/7a/x.jpg/60px-x.jpg"))
    }

    func testWikidataArtworkUsesOnlyValidImageStatements() throws {
        let json = #"""
        [{"rank":"preferred","mainsnak":{"datavalue":{"value":"First portrait.jpg"}}},
         {"rank":"deprecated","mainsnak":{"datavalue":{"value":"Wrong portrait.jpg"}}},
         {"rank":"normal","mainsnak":{"datavalue":{"value":"Another portrait.jpg"}}},
         {"rank":"normal","mainsnak":{"datavalue":{"value":"First.jpg|File:Unrelated.jpg"}}},
         {"rank":"normal","mainsnak":{"snaktype":"novalue"}}]
        """#
        let claims = try JSONSerialization.jsonObject(with: Data(json.utf8))
        XCTAssertEqual(WikipediaPreview.wikidataImageNames(from: claims), ["First portrait.jpg", "Another portrait.jpg"])
        XCTAssertTrue(WikipediaPreview.sameTitle("Lone’er Kavanagh", "Loneer Kavanagh"))
        XCTAssertFalse(WikipediaPreview.sameTitle("Jane Remover", "Jane Remover tour"))
    }

    func testCommonsAlternateExcludesTheLeadingPhotoAndItsCrop() {
        let data = Data(#"""
        {"query":{"categorymembers":[
          {"title":"File:Jane Remover April 2025 2 (cropped).png"},
          {"title":"File:Jane Remover April 2025 2.png"},
          {"title":"File:Jane Remover April 2025.png"},
          {"title":"File:Jane Remover sig.svg"},
          {"title":"File:Different performer 2025.jpg"}]}}
        """#.utf8)
        XCTAssertEqual(WikipediaPreview.matchingCategoryImageNames(data, title: "Jane Remover",
                        lead: "File:Jane_Remover_April_2025_2_(cropped).png"), ["Jane Remover April 2025.png"])
        XCTAssertTrue(WikipediaPreview.matchingCategoryImageNames(data, title: "Jane Remover",
                      lead: "File:Unrelated portrait.jpg").isEmpty)
    }

    func testArtworkMatchesSharedSourceOrBytes() throws {
        let commons = try XCTUnwrap(URL(string: "https://commons.wikimedia.org/wiki/File:Portrait.jpg"))
        let index = try XCTUnwrap(URL(string: "https://openverse.org/image/example"))
        let first = WikipediaPreview.ImageCredit(bytes: Data([1]), artist: "", license: "", licenseURL: nil, source: commons)
        let sameSource = WikipediaPreview.ImageCredit(bytes: Data([2]), artist: "", license: "", licenseURL: nil,
                                                      source: index, originalSource: commons)
        let sameBytes = WikipediaPreview.ImageCredit(bytes: Data([1]), artist: "", license: "", licenseURL: nil, source: index)
        let distinct = WikipediaPreview.ImageCredit(bytes: Data([3]), artist: "", license: "", licenseURL: nil, source: index)
        XCTAssertTrue(first.matchesArtwork(sameSource))
        XCTAssertTrue(first.matchesArtwork(sameBytes))
        XCTAssertFalse(first.matchesArtwork(distinct))
    }

    func testOpenverseResolvesOnlyCreditedExactSubjects() throws {
        func response(title: String, creator: String = "Ada Photographer", license: String = "by",
                      licenseURL: String = "https://creativecommons.org/licenses/by/4.0/") throws -> Data {
            try JSONSerialization.data(withJSONObject: ["results": [[
                "id": "38c3b34a-e1a6-43f3-9c2f-e475c1583377", "title": title, "creator": creator,
                "license": license, "license_version": "4.0", "license_url": licenseURL, "mature": false,
            ]]])
        }

        let exact = try response(title: "Portrait of Ada Lovelace")
        XCTAssertEqual(OpenversePreview.match(exact, title: "Ada Lovelace")?.license, "CC BY 4.0")
        XCTAssertNil(OpenversePreview.match(try response(title: "Ada Lovelace statue"), title: "Ada Lovelace"))
        XCTAssertNil(OpenversePreview.match(try response(title: "Ada Lovelace", creator: ""), title: "Ada Lovelace"))
        XCTAssertNil(OpenversePreview.match(try response(title: "Ada Lovelace", licenseURL: "https://example.com"),
                                          title: "Ada Lovelace"))
        XCTAssertNil(OpenversePreview.match(try response(title: "Ada Lovelace", license: "by-nd"), title: "Ada Lovelace"))
    }

    func testPreviewOptInIsSeparateAndExcludesPrivateTabsAndShortcuts() {
        _ = NSApplication.shared
        let browser = Browser(record: WindowRecord())
        let prefs = browser.prefs
        let saved = (prefs.wikipediaPreviews, prefs.engineSuggests, prefs.keywords)
        defer {
            (prefs.wikipediaPreviews, prefs.engineSuggests, prefs.keywords) = saved
            browser.closeAll()
        }

        prefs.wikipediaPreviews = false
        prefs.engineSuggests = true
        XCTAssertNil(browser.wikipediaQuestion(for: "compass rose"))

        prefs.wikipediaPreviews = true
        prefs.engineSuggests = false
        prefs.keywords = [Keyword(keyword: "yt", template: "https://www.youtube.com/results?search_query=%s")]
        XCTAssertNotNil(browser.wikipediaQuestion(for: "compass rose"))
        XCTAssertNil(browser.wikipediaQuestion(for: "yt compass rose"))

        browser.newShyTab()
        XCTAssertNil(browser.wikipediaQuestion(for: "compass rose"))
    }

    func testAcronymParentheticalAndTypoMatching() {
        let ww2 = Data(#"{"pages":[{"key":"World_War_II","title":"World War II","description":"Global conflict from 1939 to 1945","thumbnail":{"url":"//thumb.wikimedia.org/wikipedia/commons/thumb/1/10/WW2.jpg/60px-WW2.jpg"}}]}"#.utf8)
        XCTAssertEqual(WikipediaPreview.parse(ww2, matching: "ww2")?.offer.key, "World War II")

        let twd = Data(#"{"pages":[{"key":"The_Walking_Dead_(TV_series)","title":"The Walking Dead (TV series)","description":"American post-apocalyptic drama television series"}]}"#.utf8)
        let exactShow = WikipediaPreview.parse(twd, matching: "the walking dead", exactOnly: true)
        XCTAssertEqual(exactShow?.offer.key, "The Walking Dead (TV series)")
        if let offer = exactShow?.offer {
            XCTAssertEqual(WikipediaPreview.mediaFallbackKind(for: offer), .tvShow("The Walking Dead"))
        }

        let kyoji = Data(#"{"pages":[{"key":"Kyoji_Horiguchi","title":"Kyoji Horiguchi","description":"Japanese mixed martial artist"}]}"#.utf8)
        XCTAssertEqual(WikipediaPreview.parse(kyoji, matching: "kyoji horigchi")?.offer.key, "Kyoji Horiguchi")
        XCTAssertNil(WikipediaPreview.parse(kyoji, matching: "kyoji unrelated"))
    }

    func testExpandedProvidersParsingAndDevExclusions() throws {
        // MusicBrainz release-group parser
        let mbJSON = Data(#"""
        {"release-groups":[{
            "id":"12345678-1234-1234-1234-1234567890ab",
            "title":"Revengeseekerz",
            "primary-type":"Album",
            "first-release-date":"2025-04-04",
            "artist-credit":[{"name":"Jane Remover"}]
        }]}
        """#.utf8)
        let mb = try XCTUnwrap(LiveCards.parseMusicBrainzAlbum(mbJSON, matching: "revengeseekerz"))
        XCTAssertEqual(mb.artist, "Jane Remover")
        XCTAssertEqual(mb.year, "2025")

        // TVmaze next-episode detail formatter
        let showJSON = Data(#"""
        {
            "id": 44933,
            "name": "Severance",
            "url": "https://www.tvmaze.com/shows/44933/severance",
            "status": "Running",
            "genres": ["Drama", "Sci-Fi"],
            "premiered": "2022-02-18",
            "averageRuntime": 48,
            "webChannel": {"name": "Apple TV+"},
            "_embedded": {"nextepisode": {"season": 2, "number": 10, "airdate": "2026-03-21"}}
        }
        """#.utf8)
        let show = try JSONDecoder().decode(LiveCards.TVShow.self, from: showJSON)
        XCTAssertEqual(LiveCards.tvShowDetail(from: show), "Apple TV+ · Running · 2022 · 48 min · Next S02E10 (2026-03-21)")

        // Open Library parser + Book fallback kind
        let olJSON = Data(#"""
        {"docs":[{"key":"/works/OL893415W","title":"Dune","author_name":["Frank Herbert"],"first_publish_year":1965,"cover_i":11457593,"number_of_pages_median":412}]}
        """#.utf8)
        let book = try XCTUnwrap(LiveCards.parseOpenLibraryBook(olJSON, matching: "dune"))
        XCTAssertEqual(book.detail, "Frank Herbert · 1965 · 412 pages")
        let bookOffer = Suggestion(key: "Dune (novel)", title: "1965 science fiction novel by Frank Herbert", url: URL(string: "https://en.wikipedia.org/wiki/Dune_(novel)")!, kind: .wikipedia)
        XCTAssertEqual(WikipediaPreview.mediaFallbackKind(for: bookOffer), .book("Dune"))

        // US state suffix normalization + Timezone/Book intents + dev exclusion
        let norm = LiveCards.normalizePlaceQuery("albuquerque nm")
        XCTAssertEqual(norm.query, "albuquerque")
        XCTAssertEqual(norm.stateHint, "NM")
        XCTAssertEqual(LiveCards.questionKey(for: "time in tokyo"), "tz:tokyo")
        XCTAssertEqual(LiveCards.questionKey(for: "book dune"), "book:dune")
        XCTAssertNil(LiveCards.questionKey(for: "9780441172719"))
        XCTAssertNil(LiveCards.questionKey(for: "202 555 0100"))
        XCTAssertNil(LiveCards.questionKey(for: "isbn 9780441172718"))
        XCTAssertEqual(LiveCards.questionKey(for: "ISBN 978-0-441-17271-9"), "book:isbn:9780441172719")
        XCTAssertEqual(LiveCards.questionKey(for: "isbn 0-8044-2957-X"), "book:isbn:080442957x")
        XCTAssertFalse(EngineSuggest.sendable("isbn 9780441172719"))
        XCTAssertNil(LiveCards.questionKey(for: "swift documentation time"))
        XCTAssertNil(LiveCards.questionKey(for: "react api docs"))
    }

    func testCanonicalKeyAndSeasonPosterDeduplication() throws {
        let wikiArticle = try XCTUnwrap(URL(string: "https://en.wikipedia.org/wiki/Jane_Remover"))
        let thumbSummary = try XCTUnwrap(URL(string: "https://upload.wikimedia.org/wikipedia/commons/thumb/a/ab/Jane_Remover_April_2025_2_%28cropped%29.png/80px-Jane_Remover_April_2025_2_%28cropped%29.png"))
        let commonsPage = try XCTUnwrap(URL(string: "https://commons.wikimedia.org/wiki/File:Jane_Remover_April_2025_2.png"))
        let first = WikipediaPreview.ImageCredit(bytes: Data([1, 2, 3]), artist: "", license: "Wikipedia", licenseURL: nil, source: wikiArticle, originalSource: thumbSummary)
        let cropVariant = WikipediaPreview.ImageCredit(bytes: Data([4, 5, 6]), artist: "Photographer", license: "CC BY 4.0", licenseURL: nil, source: commonsPage)
        XCTAssertTrue(first.matchesArtwork(cropVariant))

        let showPoster = URL(string: "https://static.tvmaze.com/uploads/images/medium_portrait/629/1574642.jpg")
        let sameAsShowPayload = Data(#"[{"number":2,"url":"https://www.tvmaze.com/seasons/1/the-bear","image":{"medium":"https://static.tvmaze.com/uploads/images/medium_portrait/629/1574642.jpg"}}]"#.utf8)
        XCTAssertNil(LiveCards.verifiedSeasonCredit(from: sameAsShowPayload, number: 2, showPosterURL: showPoster))

        let distinctSeasonPayload = Data(#"[{"number":2,"url":"https://www.tvmaze.com/seasons/1/the-bear","image":{"medium":"https://static.tvmaze.com/uploads/images/medium_portrait/460/1151772.jpg"}}]"#.utf8)
        XCTAssertEqual(
            LiveCards.verifiedSeasonCredit(from: distinctSeasonPayload, number: 2, showPosterURL: showPoster)?.imageURL.absoluteString,
            "https://static.tvmaze.com/uploads/images/medium_portrait/460/1151772.jpg"
        )
        XCTAssertTrue(LiveCards.isSeasonQuery("the bear season 2"))
        XCTAssertFalse(LiveCards.isSeasonQuery("the walking dead"))
    }
}
