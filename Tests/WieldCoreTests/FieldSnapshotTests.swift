import Foundation
import Testing
@testable import WieldCore

@Suite struct FieldSnapshotTests {
    @Test func anEmptyFieldThatGainedTextIsNotHeld() throws {
        let empty = try #require(FieldSnapshot(of: "", around: NSRange(location: 0, length: 0)))
        #expect(empty.isHeld(by: ""))
        // The user, or Wield's own typing at a point, filled the field after the capture.
        #expect(!empty.isHeld(by: "Alice"))
    }

    @Test func aWholeShortFieldIsComparedWhole() throws {
        let snapshot = try #require(FieldSnapshot(of: "teh cat sat", around: NSRange(location: 0, length: 3)))
        #expect(snapshot.window == NSRange(location: 0, length: 11))
        #expect(snapshot.isHeld(by: "teh cat sat"))
        // A change outside the replaced word, at the same length.
        #expect(!snapshot.isHeld(by: "teh dog sat"))
        #expect(!snapshot.isHeld(by: "teh cat sat!"))
    }

    @Test func repeatedTextAtTheSameOffsetIsNotHeld() throws {
        // The edit is the second "ab". Text typed in front moves it, and another "ab" sits at its offset.
        let snapshot = try #require(FieldSnapshot(of: "ab ab", around: NSRange(location: 3, length: 2)))
        #expect(snapshot.text(in: NSRange(location: 3, length: 2)) == "ab")
        #expect(!snapshot.isHeld(by: "ab ab ab"))
        #expect(!snapshot.isHeld(by: "ab"))
    }

    @Test func aLongFieldIsComparedAroundTheRange() throws {
        let radius = FieldSnapshot.contextRadius
        let head = String(repeating: "h", count: radius + 10)
        let tail = String(repeating: "t", count: radius + 10)
        let value = head + "edit" + tail
        let range = NSRange(location: head.utf16.count, length: 4)
        let snapshot = try #require(FieldSnapshot(of: value, around: range))
        #expect(snapshot.window == NSRange(location: 10, length: radius * 2 + 4))

        // A same-length change inside the window is seen, at its first unit or next to the range.
        let windowStart = String(repeating: "h", count: 10) + "X" + String(repeating: "h", count: radius - 1)
        #expect(!snapshot.isHeld(by: windowStart + "edit" + tail))
        let nearRange = String(repeating: "h", count: radius + 9) + "X" + "edit" + tail
        #expect(!snapshot.isHeld(by: nearRange))
        // A same-length change past the window leaves the range and its surroundings as read.
        #expect(snapshot.isHeld(by: "X" + head.dropFirst() + "edit" + tail))
    }

    @Test func aReadThatDoesNotFitItsWindowMakesNoSnapshot() {
        #expect(FieldSnapshot(window: NSRange(location: 0, length: 5), text: "abc", fieldLength: 5) == nil)
        #expect(FieldSnapshot(window: NSRange(location: 2, length: 5), text: "abcde", fieldLength: 5) == nil)
        #expect(FieldSnapshot(of: "abc", around: NSRange(location: 2, length: 5)) == nil)
    }

    @Test func aWindowEdgeNeverSplitsAnEmoji() throws {
        let radius = FieldSnapshot.contextRadius
        // The emoji takes units 9 and 10. The window around the edit starts at unit 10.
        let head = String(repeating: "h", count: 9) + "\u{1F600}" + String(repeating: "h", count: radius - 1)
        let tail = String(repeating: "t", count: radius - 1) + "\u{1F600}" + String(repeating: "t", count: 9)
        let value = head + "edit" + tail
        let range = NSRange(location: head.utf16.count, length: 4)
        let snapshot = try #require(FieldSnapshot(of: value, around: range))
        #expect(snapshot.window == NSRange(location: 9, length: 2 * radius + 4 + 2))
        #expect(snapshot.isHeld(by: value))
        #expect(!snapshot.isHeld(by: value.replacingOccurrences(of: "\u{1F600}", with: "\u{1F601}")))
    }

    @Test func aReadOneUnitWiderThanTheWindowKeepsWholeEmoji() throws {
        let radius = FieldSnapshot.contextRadius
        let head = String(repeating: "h", count: 9) + "\u{1F600}" + String(repeating: "h", count: radius - 1)
        let value = head + "edit"
        let range = NSRange(location: head.utf16.count, length: 4)
        let fieldLength = value.utf16.count
        let read = FieldSnapshot.readRange(around: range, fieldLength: fieldLength)
        #expect(read == NSRange(location: 9, length: fieldLength - 9))
        let units = Array(value.utf16)[read.location..<NSMaxRange(read)]
        let text = try #require(String(utf16CodeUnits: Array(units), count: units.count) as String?)
        let snapshot = try #require(FieldSnapshot(read: text, in: read, around: range, fieldLength: fieldLength))
        #expect(snapshot.window == NSRange(location: 9, length: fieldLength - 9))
        #expect(snapshot.isHeld(by: value))
        #expect(FieldSnapshot(read: String(text.dropLast()), in: read, around: range, fieldLength: fieldLength) == nil)
    }

    @Test func offsetsCountUTF16Units() throws {
        // An emoji is two units, so the edit after it starts at 3.
        let snapshot = try #require(FieldSnapshot(of: "\u{1F600} hi", around: NSRange(location: 3, length: 2)))
        #expect(snapshot.text(in: NSRange(location: 3, length: 2)) == "hi")
        #expect(snapshot.isHeld(by: "\u{1F600} hi"))
        #expect(!snapshot.isHeld(by: "\u{1F601} hi"))
    }
}
