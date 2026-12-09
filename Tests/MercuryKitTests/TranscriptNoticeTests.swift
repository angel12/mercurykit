import Foundation
import Testing

@testable import MercuryKit

private func json(_ text: String) -> JSONValue {
    try! JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
}

/// Backend-authored transcript notices: `display_metadata.display_text`
/// (`gateway/session_completion_notes.py:130-137`) and plugin cards
/// (`gateway/plugin_cards.py`, live `plugin.card`).
@Suite("backend notices")
struct TranscriptNoticeTests {
    private static let cardRow = #"{"role":"user","content":"[weather posted a card 9f2c0a1b2c3d4e5f]","row_id":812,"timestamp":1765200000.0,"display_kind":"plugin_card","display_metadata":{"display_text":"Rain after 3pm, 7°C","plugin_card":{"plugin_id":"weather","card_id":"forecast-1208","directive":{"name":"weather-forecast","attrs":{"city":"Oslo"}}},"completion_note":["x"],"completion_admission":"y"}}"#

    @Test func displayMetadataAndNoticeText() throws {
        let message = try #require(TranscriptMessage(json: json(Self.cardRow)))
        #expect(message.displayMetadata?["plugin_card"]?["plugin_id"] == "weather")
        #expect(message.noticeText == "Rain after 3pm, 7°C")
    }

    @Test func anEncodedMetadataStringIsDecoded() throws {
        let message = try #require(TranscriptMessage(json: json(
            #"{"role":"user","content":"[model switch]","display_kind":"model_switch","display_metadata":"{\"display_text\":\"Switched to m2\"}"}"#)))
        #expect(message.noticeText == "Switched to m2")
    }

    @Test func noNoticeTextWithoutDisplayText() throws {
        let blank = try #require(TranscriptMessage(json: json(
            #"{"role":"user","content":"x","display_metadata":{"display_text":"  "}}"#)))
        #expect(blank.noticeText == nil)
        let plain = try #require(TranscriptMessage(json: json(#"{"role":"user","content":"x"}"#)))
        #expect(plain.displayMetadata == nil)
        #expect(plain.noticeText == nil)
    }

    @Test func aPluginCardFromItsHistoryRow() throws {
        let message = try #require(TranscriptMessage(json: json(Self.cardRow)))
        let card = try #require(PluginCard(message: message))
        #expect(card.pluginID == "weather")
        #expect(card.cardID == "forecast-1208")
        #expect(card.text == "Rain after 3pm, 7°C")
        #expect(card.directiveName == "weather-forecast")
        #expect(card.key == "weather#forecast-1208")
    }

    @Test func aPluginCardFromTheLiveEvent() throws {
        let card = try #require(PluginCard(payload: json(
            #"{"plugin_id":"weather","card_id":"forecast-1208","directive":{"name":"weather-forecast","attrs":{"city":"Oslo"}},"text":"Rain after 3pm, 7°C"}"#)))
        let row = try #require(PluginCard(message: TranscriptMessage(json: json(Self.cardRow))!))
        #expect(card == row)
        #expect(card.key == row.key)
    }

    @Test func incompleteCardsAreRefused() throws {
        #expect(PluginCard(payload: json(#"{"plugin_id":"weather","text":"x"}"#)) == nil)
        #expect(PluginCard(payload: json(#"{"plugin_id":"weather","card_id":"c1","text":""}"#)) == nil)
        let other = try #require(TranscriptMessage(json: json(
            #"{"role":"user","content":"x","display_kind":"model_switch","display_metadata":{"display_text":"y"}}"#)))
        #expect(PluginCard(message: other) == nil)
    }
}
