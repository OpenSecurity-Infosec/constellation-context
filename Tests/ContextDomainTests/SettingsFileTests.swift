@testable import ContextDomain
import Foundation
import Testing

/// Loading and saving `settings.json`, always in a temp folder.
@Suite struct SettingsFileTests {
    private func inTempFolder(_ body: (URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("context-settings-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder.appendingPathComponent("settings.json"))
    }

    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func object(_ url: URL) throws -> NSDictionary {
        try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? NSDictionary)
    }

    private func object(_ text: String) throws -> NSDictionary {
        try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? NSDictionary)
    }

    /// Loads `text`, saves it untouched, and returns the settings and the new file.
    private func pass(_ text: String, change: (inout ContextSettings) -> Void = { _ in }) throws -> (ContextSettings, NSDictionary) {
        var result: (ContextSettings, NSDictionary)?
        try inTempFolder { url in
            try write(text, to: url)
            var settings = ContextSettings.load(from: url)
            change(&settings)
            try settings.save(to: url)
            result = (settings, try object(url))
        }
        return try #require(result)
    }

    /// Every key the version before the groups wrote.
    private let oldFile = #"""
    {"fontSize":18,"showMenuBarExtra":false,"pinOnTop":true,"hotKeyCode":3,"hotKeyModifiers":256,
     "obsidianVaultPath":"/tmp/sample/obsidian","themeMode":"dark","baseVaultPath":"/tmp/sample/base",
     "clipboardHistory":false,"aiBaseURL":"https://models.example/v1","aiModel":"sample-model",
     "extensionsAllowNetwork":true,"showInDock":false,"colorTheme":"forest","translucentWindow":true,
     "lastExportDirectory":"/tmp/sample/out"}
    """#

    @Test func oldFileLoadsAndNothingIsLostAfterASave() throws {
        let (settings, saved) = try pass(oldFile)
        #expect(settings.fontSize == 18)
        #expect(!settings.showMenuBarExtra)
        #expect(settings.pinOnTop)
        #expect(settings.hotKeyCode == 3)
        #expect(settings.hotKeyModifiers == 256)
        #expect(settings.obsidianVaultPath == "/tmp/sample/obsidian")
        #expect(settings.baseVaultPath == "/tmp/sample/base")
        #expect(!settings.clipboardHistory)
        #expect(settings.aiBaseURL == "https://models.example/v1")
        #expect(settings.aiModel == "sample-model")
        #expect(!settings.showInDock)
        #expect(settings.lastExportDirectory == "/tmp/sample/out")
        #expect(settings.writing == WritingSettings())
        #expect(saved == (try object(oldFile)))
    }

    @Test func keysFromANewerVersionSurviveAtEveryLevel() throws {
        let text = #"""
        {"fontSize":15,"later":{"a":[1,2.5,null,true,"x",{"b":[]}],"big":18446744073709551615,"price":0.1},
         "writing":{"waitMS":900,"mood":"calm"},
         "ais":{"known":{"helper":{"may":"suggests","mayWriteIn":["Projects/"]}},"rooms":3},
         "models":{"jobs":{"ask":{"model":"m","warmth":0.2}}},
         "refresh":{"jobs":{"embed":{"when":{"kind":"daily","hour":2,"weekdaysOnly":false},"x":1}}}}
        """#
        let (settings, saved) = try pass(text)
        #expect(settings.writing.waitMS == 900)
        #expect(settings.ais.level(of: "helper") == .suggests)
        #expect(saved == (try object(text)))

        // A change beside them does not disturb them.
        let (_, changed) = try pass(text) {
            $0.writing.waitMS = 100
            $0.ais.known["helper"]?.may = .reads
        }
        let writing = try #require(changed["writing"] as? [String: Any])
        #expect(writing["waitMS"] as? Int == 100)
        #expect(writing["mood"] as? String == "calm")
        let known = try #require((changed["ais"] as? [String: Any])?["known"] as? [String: [String: Any]])
        #expect(known["helper"]?["may"] as? String == "reads")
        #expect(known["helper"]?["mayWriteIn"] as? [String] == ["Projects/"])
    }

    @Test func oneBadValueResetsOnlyThatField() throws {
        let text = #"""
        {"fontSize":"huge","pinOnTop":true,
         "writing":{"waitMS":"soon","quietAfterPasses":9,"roomTokens":-4},
         "usage":7,
         "models":{"jobs":{"ask":5,"read":{"model":"m","thinking":12}}}}
        """#
        let (settings, saved) = try pass(text)
        #expect(settings.fontSize == 18)
        #expect(settings.pinOnTop)
        #expect(settings.writing.waitMS == 700)
        #expect(settings.writing.quietAfterPasses == 9)
        #expect(settings.writing.roomTokens == 4_000)
        #expect(settings.usage.dailyLimit == UsageRules().dailyLimit)
        #expect(settings.models.resolved("ask") == ModelsSettings.defaultJobs["ask"])
        #expect(settings.models.resolved("read")?.model == "m")
        #expect(settings.models.resolved("read")?.thinking == .low)
        // The unreadable originals stay on disk until someone changes them.
        #expect(saved == (try object(text)))
    }

    @Test func unknownChoiceUsesTheDefaultAndKeepsItsTextUntilChanged() throws {
        let text = #"{"usage":{"atLimit":"askTheTeam"},"writing":{"length":"page"},"ais":{"known":{"x":{"may":"owns"}}}}"#
        let (settings, saved) = try pass(text)
        #expect(settings.usage.atLimit == .pauseBackground)
        #expect(settings.writing.length == .sentence)
        #expect(settings.ais.level(of: "x") == .reads)
        #expect(saved == (try object(text)))

        let (_, changed) = try pass(text) { $0.usage.atLimit = .pauseAll }
        #expect((changed["usage"] as? [String: String]) == ["atLimit": "pauseAll"])
        #expect((changed["writing"] as? [String: String]) == ["length": "page"])
    }

    @Test func aDamagedPrivacyListNeverShrinks() throws {
        let text = ##"{"ais":{"noAIEverSees":["#clients",5]},"writing":{"neverFrom":"#diary"}}"##
        let (settings, saved) = try pass(text)
        #expect(settings.ais.noAIEverSees == ["#clients", "#private"])
        #expect(settings.writing.neverFrom == ["#diary", "#private"])
        #expect(saved == (try object(text)))
    }

    /// After damage nobody knows what the person had hidden, and a save by the
    /// app must not turn that into "nothing".
    @Test(arguments: ["", "{", "[]", #"{"ais":3}"#, #"{"ais":[]}"#, ##"{"ais":{"noAIEverSees":["#a"],"noAIEverSees":[]}}"##])
    func aLostPrivacyListStaysLostUntilThePersonSays(text: String) throws {
        #expect(throws: (any Error).self) { try ContextSettings.noAIEverSees(in: Data(text.utf8)) }
        try inTempFolder { url in
            try write(text, to: url)
            var settings = ContextSettings.load(from: url)
            #expect(!settings.ais.knowsWhatNoAISees)
            for size in [17.0, 18] {
                settings.fontSize = size
                try settings.save(to: url)
                settings = ContextSettings.load(from: url)
                #expect(settings.fontSize == size && !settings.ais.knowsWhatNoAISees)
                #expect(throws: (any Error).self) { try ContextSettings.noAIEverSees(in: Data(contentsOf: url)) }
            }
            // Put back as it was, by undo.
            let before = settings.ais.savedList
            settings.ais.noAIEverSees = ["#private", "#client"]
            #expect(settings.ais.knowsWhatNoAISees)
            try settings.save(to: url)
            #expect(try ContextSettings.noAIEverSees(in: Data(contentsOf: url)) == ["#private", "#client"])
            settings.ais.savedList = before
            try settings.save(to: url)
            #expect(!ContextSettings.load(from: url).ais.knowsWhatNoAISees)
        }
    }

    /// A key twice in another group says nothing about the list: it is known,
    /// and still there after a save.
    @Test(arguments: [
        ##"{"fontSize":12,"ais":{"noAIEverSees":["#client","Clients/"]},"fontSize":19}"##,
        ##"{"general":{"vimMode":true,"vimMode":false},"ais":{"noAIEverSees":["#client","Clients/"]}}"##,
        ##"{"ais":{"noAIEverSees":["#client","Clients/"]},"later":[{"ais":1,"ais":2}],"a\"{\\":{"x":"}","x":1e3}}"##,
    ])
    func anUnrelatedKeyTwiceLeavesTheListAlone(text: String) throws {
        #expect(!ContextSettings.hasEachKeyOnce(Data(text.utf8)))
        #expect(try ContextSettings.noAIEverSees(in: Data(text.utf8)) == ["#client", "Clients/"])
        try inTempFolder { url in
            try write(text, to: url)
            var settings = ContextSettings.load(from: url)
            #expect(settings.ais.knowsWhatNoAISees && settings.ais.noAIEverSees == ["#client", "Clients/"])
            settings.fontSize = 21
            try settings.save(to: url)
            try settings.save(to: url)
            #expect(try ContextSettings.noAIEverSees(in: Data(contentsOf: url)) == ["#client", "Clients/"])
            // The value that was dropped is in one copy beside it.
            #expect(try String(contentsOf: url.appendingPathExtension("unreadable-1"), encoding: .utf8) == text)
            #expect(!FileManager.default.fileExists(atPath: url.appendingPathExtension("unreadable-2").path))
        }
    }

    /// A key twice among the AIs' own settings: no AI gets anything until the
    /// person chooses, and no line of any copy is lost by the saves before that.
    @Test(arguments: [
        ##"{"ais":{"noAIEverSees":["#client","Clients/"],"noAIEverSees":["#diary"]}}"##,
        ##"{"ais":{"noAIEverSees":["#client","Clients/"]},"ais":{"noAIEverSees":["#diary"]}}"##,
        ##"{"ais":{"noAIEverSees":["#client","Clients/"]},"\u0061is":{"noAIEverSees":["#diary",5]}}"##,
        ##"{"ais":{"noAIEverSees":["#client","Clients/","#diary"]},"ais":3}"##,
        ##"{"ais":{"known":{"x":{"may":"reads","may":"writes"}},"noAIEverSees":["#client","Clients/","#diary"]}}"##,
    ])
    func aDoubtfulListKeepsEveryLineThroughSaves(text: String) throws {
        #expect(throws: (any Error).self) { try ContextSettings.noAIEverSees(in: Data(text.utf8)) }
        try inTempFolder { url in
            try write(text, to: url)
            for size in [17.0, 18, 19] {
                var settings = ContextSettings.load(from: url)
                #expect(!settings.ais.knowsWhatNoAISees)
                #expect(settings.ais.noAIEverSees == ["#client", "Clients/", "#diary", "#private"])
                settings.fontSize = size
                try settings.save(to: url)
                #expect(throws: (any Error).self) { try ContextSettings.noAIEverSees(in: Data(contentsOf: url)) }
            }
            // The person says the list on screen is right.
            var settings = ContextSettings.load(from: url)
            let lines = settings.ais.noAIEverSees
            settings.ais.noAIEverSees = lines
            try settings.save(to: url)
            #expect(try ContextSettings.noAIEverSees(in: Data(contentsOf: url)) == lines)
        }
    }

    /// Against Foundation: what the walk takes for one value is one.
    @Test func theKeyWalkFollowsRealJSON() throws {
        let text = #"{"a":[],"b":{},"c":[1,-2.5e-3,true,null,"\"]}{\\",{"d":[[]],"é":"\u00e9"}],"e":{"f":{"g":" "}}}"#
        for options in [JSONSerialization.WritingOptions(), .prettyPrinted] {
            let data = try JSONSerialization.data(withJSONObject: JSONSerialization.jsonObject(with: Data(text.utf8)), options: options)
            let walk = JSONKeyWalk(data, wanted: ["c"])
            #expect(walk.isComplete && walk.repeated.isEmpty)
            let whole = try JSONDecoder().decode([String: JSONValue].self, from: data)
            #expect(walk.found.count == 1 && walk.found.first == whole["c"])
        }
        #expect(JSONKeyWalk(Data(#"{"a":{"b":1,"b":2},"a":[{"c":1,"c":1}]}"#.utf8)).repeated == [["a", "b"], ["a"], ["a", "[]", "c"]])
        for cut in [#"{"a":"#, #"{"a"#, "[1,", "", #"{"a":1}x"#] { #expect(!JSONKeyWalk(Data(cut.utf8)).isComplete, "\(cut)") }
    }

    @Test func theListIsReadStrictlyForAIs() throws {
        func list(_ text: String) throws -> [String] { try ContextSettings.noAIEverSees(in: Data(text.utf8)) }
        #expect(try list("{}") == ["#private"])
        #expect(try list(#"{"ais":{"future":1}}"#) == ["#private"])
        // As for every setting: null is nothing chosen.
        #expect(try list(#"{"ais":{"noAIEverSees":null}}"#) == ["#private"])
        #expect(try list(#"{"ais":{"noAIEverSees":[]}}"#) == [])
        #expect(try list(##"{"ais":{"noAIEverSees":["#a \"b\" \\", "C/"]},"fontSize":"?"}"##) == [##"#a "b" \"##, "C/"])
        for bad in [##"["#a", 5]"##, "5", #""lost""#, #"{"a":1}"#] {
            #expect(throws: (any Error).self, "\(bad)") { try list(#"{"ais":{"noAIEverSees":\#(bad)}}"#) }
        }
        try inTempFolder { url in
            #expect(ContextSettings.load(from: url).ais.knowsWhatNoAISees, "no file: nobody chose anything")
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            #expect(!ContextSettings.load(from: url).ais.knowsWhatNoAISees)
        }
    }

    @Test func changesInEveryGroupSurvive() throws {
        try inTempFolder { url in
            var settings = ContextSettings()
            settings.fontSize = 20
            settings.general.vimMode = true
            settings.general.notesTaken = .neverAdd
            settings.general.keys[KeyAction.nextModel.rawValue] = "control+m"
            settings.writing.askOthers = .everyTime
            settings.writing.instructions = "Be brief."
            settings.models.jobs["ask"] = ModelChoice(model: "m", thinking: .high, fallback: "", maxTokens: 9)
            settings.usage.dailyLimit = 1_000
            settings.ais.known["helper"] = AIAccess(may: .writes)
            settings.ais.noAIEverSees = []
            settings.ais.trustedEditsSaveRightAway = false
            for (id, when) in [
                ("a", RefreshWhen.every(minutes: 5)), ("b", .daily(hour: 0, weekdaysOnly: true)),
                ("c", .weekly(weekday: 7, hour: 23)), ("d", .afterQuiet(minutes: 0)), ("e", .whenChanged),
            ] {
                var choice = RefreshChoice()
                choice.when = when
                settings.refresh.jobs[id] = choice
            }
            try settings.save(to: url)
            #expect(ContextSettings.load(from: url) == settings)
        }
    }

    @Test func clearingAnOptionalSettingRemovesIt() throws {
        let (_, saved) = try pass(oldFile) { $0.obsidianVaultPath = nil }
        #expect(saved["obsidianVaultPath"] == nil)
        #expect(saved["baseVaultPath"] != nil)
    }

    @Test func aFileThatCannotBeParsedIsCopiedBeforeItIsReplaced() throws {
        for broken in [#"{"fontSize": 18, "#, "[1,2]", ""] {
            try inTempFolder { url in
                try write(broken, to: url)
                var settings = ContextSettings.load(from: url)
                #expect(settings == ContextSettings())
                #expect(try String(contentsOf: url, encoding: .utf8) == broken, "a load never writes")

                settings.fontSize = 16
                try settings.save(to: url)
                try settings.save(to: url)
                let copy = url.appendingPathExtension("unreadable-1")
                #expect(try String(contentsOf: copy, encoding: .utf8) == broken)
                #expect(ContextSettings.load(from: url).fontSize == 16)

                // A second accident does not replace the first copy.
                try write("oops", to: url)
                try settings.save(to: url)
                #expect(try String(contentsOf: copy, encoding: .utf8) == broken)
                #expect(try String(contentsOf: url.appendingPathExtension("unreadable-2"), encoding: .utf8) == "oops")
                let names = try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
                #expect(names.count == 3)
            }
        }
    }

    @Test func aMissingFileGivesDefaultsAndLeavesNoCopy() throws {
        try inTempFolder { url in
            #expect(ContextSettings.load(from: url) == ContextSettings())
            try ContextSettings().save(to: url)
            let names = try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
            #expect(names == ["settings.json"])
        }
    }

    /// So a default can still change for people who never chose.
    @Test func untouchedDefaultsAreNotFrozenIntoTheFile() throws {
        let (_, saved) = try pass("{}") { $0.writing.waitMS = 300 }
        #expect(saved == ["writing": ["waitMS": 300]])
        // A default the file already held stays.
        let (_, kept) = try pass(#"{"writing":{"askOthers":"whenPressed"}}"#)
        #expect(kept == ["writing": ["askOthers": "whenPressed"]])
    }

    @Test func numbersKeepTheirDigits() throws {
        let text = #"{"n":[9223372036854775807,-1,0.1,1e200,1e-200,12345678901234567890123]}"#
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
        let again = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(value))
        #expect(value == again)
        let list = try #require(object(String(decoding: JSONEncoder().encode(value), as: UTF8.self))["n"] as? [NSNumber])
        #expect(list[0].int64Value == .max)
        #expect(list[2].doubleValue == 0.1)
        #expect(list[3].doubleValue == 1e200)
        #expect(list[4].doubleValue == 1e-200)
        #expect(String(decoding: try JSONEncoder().encode(value), as: UTF8.self).contains("12345678901234567890123"))
    }
}
