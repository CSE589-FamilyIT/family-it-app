import Testing
import Foundation
@testable import FamilyITCore

@Test func spokenTextDropsMarkupAndLinks() {
    let spoken = SpokenText.prepare("**Open** Settings → Wi-Fi. Then visit https://zoom.us/j/123?pwd=abc & join.")
    #expect(spoken == "Open Settings , then Wi-Fi. Then visit the link and join.")
}

@Test func spokenTextSplitsSentencesForStreaming() {
    let chunks = SpokenText.chunks("I opened Safari. Now tap the blue button! Did that work?")
    #expect(chunks == ["I opened Safari.", "Now tap the blue button!", "Did that work?"])
}

@Test func spokenTextBreaksLongSentencesAtCommas() {
    let long = Array(repeating: "this is a fairly long clause that keeps going", count: 8).joined(separator: ", ") + "."
    let chunks = SpokenText.chunks(long, maxLength: 120)
    #expect(chunks.count > 1)
    #expect(chunks.allSatisfy { $0.count <= 120 })
    #expect(chunks.joined(separator: " ").filter(\.isLetter) == long.filter(\.isLetter))
}

@Test @MainActor func naturalSpeedFollowsSystemSlider() {
    #expect(SpeechSynthesizerService.naturalSpeed(fromSystemRate: 0) == 1.0)
    #expect(SpeechSynthesizerService.naturalSpeed(fromSystemRate: 0.42) == 1.0)
    #expect(SpeechSynthesizerService.naturalSpeed(fromSystemRate: 0.25) < 0.7)
    #expect(SpeechSynthesizerService.naturalSpeed(fromSystemRate: 0.55) > 1.2)
}
