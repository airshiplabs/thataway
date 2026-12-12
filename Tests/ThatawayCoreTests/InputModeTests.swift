import Foundation
import Testing
@testable import ThatawayCore

@Suite struct InputModeTests {
    @Test func toggleSwitchesToTheOtherMode() {
        #expect(InputMode.typing.toggled == .speech)
        #expect(InputMode.speech.toggled == .typing)
    }

    @Test func storedValueRoundTrips() throws {
        let data = try JSONEncoder().encode(InputMode.speech)
        #expect(try JSONDecoder().decode(InputMode.self, from: data) == .speech)
        #expect(InputMode(rawValue: "speech") == .speech)
        #expect(InputMode(rawValue: "unknown") == nil)
    }

    @Test func heardTextFillsAnEmptyBox() {
        #expect(Dictation.draft(base: "", heard: "what is this") == "what is this")
    }

    @Test func heardTextFollowsTypedTextWithASpace() {
        #expect(Dictation.draft(base: "Explain", heard: "this error") == "Explain this error")
        #expect(Dictation.draft(base: "Explain ", heard: "this error") == "Explain this error")
    }

    @Test func nothingHeardKeepsTheTypedText() {
        #expect(Dictation.draft(base: "Explain", heard: "") == "Explain")
    }
}
