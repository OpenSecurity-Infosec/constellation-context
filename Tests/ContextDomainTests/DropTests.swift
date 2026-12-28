import ContextDomain
import CoreGraphics
import Foundation
import Testing

@Suite struct DropTests {
    @Test func aSourceReadsBackAsItWasWritten() throws {
        let source = PhotoSource(photo: "walkthrough notes.png", spot: PhotoSpot(x: 24, y: 80, width: 510, height: 38))
        #expect(source.text == "walkthrough notes.png#24,80,510,38")
        #expect(PhotoSource(source.text) == source)
        #expect(PhotoSource("Photos/a#b.jpg#0,0,1,1")?.photo == "Photos/a#b.jpg")
    }

    @Test func anotherSourceIsNoPhoto() {
        for text in ["", "Priya", "https://example.com/a.png", "https://example.com/a.png#1,2,3,4", "a.png", "a.png#", "a.png#1,2,3", "a.png#1,2,3,4,5", "a.png#1,2,0,4", "a.png#-1,2,3,4", "a.png#1, 2,3,4", "a.pdf#1,2,3,4",
                     "../a.png#1,2,3,4", "/etc/a.png#1,2,3,4", "x/../../a.png#1,2,3,4", ".hidden/a.png#1,2,3,4", "a.png#1,2,3,99999999999999999999"] {
            #expect(PhotoSource(text) == nil, "\(text)")
        }
    }

    @Test func aSpotIsInThePictureAndNeverSmallerThanWhatWasRead() throws {
        let size = CGSize(width: 1000, height: 500)
        #expect(PhotoSpot(PassageArea(page: 1, x: 0.1004, y: 0.2, width: 0.5, height: 0.1), of: size) == PhotoSpot(x: 100, y: 100, width: 501, height: 50))
        // The recognizer goes a little over the edge now and then.
        #expect(PhotoSpot(PassageArea(page: 1, x: -0.01, y: 0.95, width: 1.2, height: 0.1), of: size) == PhotoSpot(x: 0, y: 475, width: 1000, height: 25))
        #expect(PhotoSpot(PassageArea(page: 1, x: 0.5, y: 0.5, width: 0, height: 0.1), of: size) == nil)
        #expect(PhotoSpot(PassageArea(page: 1, x: .nan, y: 0, width: 1, height: 1), of: size) == nil)
        #expect(PhotoSpot(x: 10, y: 10, width: 10, height: 10).union(PhotoSpot(x: 5, y: 30, width: 50, height: 5)) == PhotoSpot(x: 5, y: 10, width: 50, height: 25))
    }

    @Test func eachRuleIsInTheTableOnce() {
        #expect(Set(DropRule.all.map(\.id)).count == DropRule.all.count)
        #expect(DropRule.rule(from: .photo, onto: .table)?.makes == .rows)
        #expect(DropRule.rule(from: .error, onto: .code)?.makes == .fix)
        #expect(DropRule.rule(from: .photo, onto: .code) == nil && DropRule.rule(from: .error, onto: .table) == nil)
    }
}
