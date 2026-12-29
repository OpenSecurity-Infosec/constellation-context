@testable import ContextAI
@testable import ContextApp
import ContextVault
import Foundation
import Testing

/// Calls and notes with a password in them, as people say it, against the
/// rules the app brings and all that would go to a model. All made up.
///
/// The first line of each names it and lists what must not go.
@Suite struct FillInSecretsTests {
    struct Sample: CustomTestStringConvertible, Sendable {
        var name: String, secrets: [String], note: String, others: [(title: String, text: String)]
        var testDescription: String { name }

        init(_ part: String) {
            let first = part.prefix { $0 != "\n" }, head = first.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }, pieces = part.dropFirst(first.count + 1).components(separatedBy: "\n---other: ")
            name = head[0]
            secrets = head[1].components(separatedBy: " ;; ").filter { !$0.isEmpty }
            note = pieces[0]
            others = pieces.dropFirst().map { piece in
                let title = piece.prefix { $0 != "\n" }
                return (String(title), String(piece.dropFirst(title.count + 1)))
            }
        }

        static func all(_ text: String) -> [Sample] { text.components(separatedBy: "\n=====\n").map(Sample.init) }
        var passages: [FillInPassage] { others.flatMap { FillInPassage.read($0.text, title: $0.title, path: $0.title + ".md") } }

        /// The same call in the middle of a longer one, with a few more lines
        /// of the person's, so that there is something to send.
        var longer: Sample {
            let lines = note.components(separatedBy: "\n")
            guard let at = lines.firstIndex(where: { $0.hasPrefix("## Trans") }) else { return self }
            let talk = ["Let us go over the plan first.", "The web app is in scope and payroll is not.", "We start on January 11 and it takes two weeks.", "Who writes the report?", "I do, with Priya.", "The call center is busy until eight.", "So we test after eight then."]
            func more(_ hour: String) -> [String] { (1...15).map { "[\(hour):00:\(String(format: "%02d", $0))] \($0 % 2 == 0 ? "Tom" : "Ada"): \(talk[$0 % 7])" } }
            var out = self
            out.note = (lines[..<at] + ["", "who writes the report in the end?", "when do we test, after eight or on the weekend", "", lines[at], ""] + more("00") + lines[(at + 1)...].filter { !$0.isEmpty } + more("20")).joined(separator: "\n")
            return out
        }
    }

    private struct Tap: ModelTransport {
        final class Seen: @unchecked Sendable {
            private let lock = NSLock()
            private var all: [String] = []
            func add(_ text: String) { lock.withLock { all.append(text) } }
            var text: String? { lock.withLock { all.isEmpty ? nil : all.joined(separator: "\n") } }
        }
        let seen = Seen()

        func post(_ url: URL, headers: [String: String], body: Data) async throws -> (status: Int, data: Data) {
            let json = try JSONSerialization.jsonObject(with: body) as? [String: Any]
            seen.add((json?["messages"] as? [[String: Any]] ?? []).compactMap { $0["content"] as? String }.joined(separator: "\n"))
            return (200, try JSONSerialization.data(withJSONObject: ["model": "m", "choices": [["message": ["content": #"{"items": []}"#]]]]))
        }
    }

    /// All that goes, or nil when nothing does.
    private func sent(_ sample: Sample, windows: Bool = false) async throws -> String? {
        let tap = Tap(), root = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-secrets-\(UUID().uuidString)")
        let rules = await ContextWindowController.textGuard(BaseVault(root: root))
        let filler = NoteFiller(client: ModelClient(apiKey: "made-up", transport: tap), textGuard: rules)
        do { _ = try await filler.fill(windows ? sample.note.replacingOccurrences(of: "\n", with: "\r\n") : sample.note, passages: sample.passages) } catch is FillInError {}
        return tap.seen.text
    }

    private func turns(_ text: String) -> Int { text.components(separatedBy: #""words":"#).count - text.components(separatedBy: #""words": "#).count }

    @Test(arguments: Sample.all(said) + Sample.all(written)) func noPasswordGoes(sample: Sample) async throws {
        for one in [sample, sample.longer] {
            for windows in [false, true] {
                let text = try await sent(one, windows: windows)
                // In the middle of a longer call the rest of it goes.
                if one.note != sample.note { #expect(text?.contains("payroll is not") == true && text?.contains("who writes the report in the end?") == true) }
                for secret in sample.secrets { #expect(text?.range(of: secret, options: .caseInsensitive) == nil, "\(secret)") }
            }
        }
    }

    /// Nobody speaks of one here, whatever is called a key, a code or a pin.
    @Test(arguments: Sample.all(plain)) func nothingIsLeftOutWithoutOne(sample: Sample) async throws {
        let text = try #require(try await sent(sample)), page = FillInPage(sample.note)
        #expect(!text.contains("is not given to you"))
        for passage in page.spoken + sample.passages where !passage.words.contains(where: \.isNumber) { #expect(text.contains(passage.words), "\(passage.words)") }
        for number in ["85000", "4350", "1450", "92000", "2400000", "12000 by the end"] where sample.note.contains(number) { #expect(text.contains(number), "\(number)") }
        for line in page.rough { #expect(text.contains(line.text), "\(line.text)") }
        #expect(turns(text) == page.spoken.count + sample.passages.count)
    }

    private static let said = #"""
    1 wifi, digits and word, other room | bluebird42
    Halden kickoff
    ask about access
    where do we sit

    ## Transcript
    [00:00:05] Ada: Morning everybody, thanks for joining.
    [00:00:12] Tom: Hi Ada. Before we start, how do I get on the wifi here?
    [00:00:20] Ada: Oh, sure. Network is Halden Guest and the password is on the wall, let me read it.
    [00:00:31] Ada: bluebird42, all lower case.
    [00:00:40] Tom: Great, I'm in.
    =====
    2 door code said in words and digits | 7391 ;; 73 91 ;; 7-3-9-1
    Office visit
    how do we get in

    ## Transcript
    [00:03:05] Priya: When you arrive there's a keypad at the side entrance.
    [00:03:10] Tom: Okay, what do I press?
    [00:03:14] Priya: 7391 and then the hash.
    [00:03:20] Tom: So 7-3-9-1 hash. Got it.
    [00:03:25] Priya: The alarm needs 73 91 as well.
    =====
    3 door code, "door code is" | 7391
    Office visit
    how do we get in

    ## Transcript
    [00:03:05] Priya: The door code is 7391 and the hash.
    [00:03:10] Tom: Okay.
    [00:03:14] Priya: And don't forget, 7391 works for the garage too.
    =====
    4 PIN in the middle of a sentence later | 4417
    Bank call
    which card
    open points

    ## Transcript
    [00:03:05] Ada: What's the PIN for the company card again?
    [00:03:10] Tom: Let me check.
    [00:03:14] Ada: No rush.
    [00:03:18] Tom: One moment, it's loading.
    [00:03:25] Tom: Got it. Use 4417 for the card and sign for anything above fifty.
    =====
    5 PIN spaced 4 4 1 7 | 4 4 1 7 ;; 4-4-1-7 ;; 4417
    Bank call
    which card

    ## Transcript
    Ada: And the pin?
    Tom: 4 4 1 7.
    Ada: 4-4-1-7?
    Tom: Yes.
    =====
    6 key split over turns | Hq7Lx2 ;; Vn93Kd
    Larkspur API
    keys for staging

    ## Transcript
    [00:10:05] Ada: Can you read me the staging key?
    [00:10:09] Tom: Sure, first half is Hq7Lx2 and
    [00:10:15] Ada: Got it.
    [00:10:19] Tom: then dash Vn93Kd.
    [00:10:25] Ada: Thanks.
    =====
    7 recovery phrase | lantern orbit velvet ;; gravel ;; walnut
    Wallet set-up
    who keeps the phrase

    ## Transcript
    [00:10:05] Ada: Read me the recovery phrase please, I'll write it down.
    [00:10:09] Tom: lantern orbit velvet gravel piano sunset
    [00:10:15] Ada: Yes.
    [00:10:19] Tom: walnut copper ribbon meadow anchor frost.
    [00:10:25] Ada: Got all twelve.
    =====
    8 recovery phrase is, one line | lantern orbit velvet ;; gravel
    Wallet set-up
    who keeps the phrase

    ## Transcript
    [00:10:05] Tom: The recovery phrase is lantern orbit velvet gravel piano sunset walnut copper ribbon meadow anchor frost.
    [00:10:25] Ada: Got all twelve.
    =====
    9 plain word password | sunflower
    Portal
    login for the portal

    ## Transcript
    [00:10:05] Ada: What's the password?
    [00:10:09] Tom: sunflower, all lower case.
    =====
    10 plain word password is | sunflower
    Portal
    login for the portal

    ## Transcript
    [00:10:05] Ada: The password is sunflower, all lower case.
    [00:10:09] Tom: Okay, sunflower.
    [00:10:12] Ada: Yes, sunflower like the plant.
    =====
    11 bike lock / combination | 0825 ;; 08-25
    Storage
    where is the key

    ## Transcript
    [00:10:05] Ada: What's the combination for the lock in the cellar?
    [00:10:09] Tom: It was his birthday, 0825.
    [00:10:12] Ada: 08-25, right?
    =====
    12 one-time code | 482913 ;; 482 913
    Bank call
    what did they change

    ## Transcript
    [00:10:05] Agent: I've just sent you a six digit code, could you read it to me?
    [00:10:09] Me: Yes, it's 482913.
    [00:10:12] Agent: 482 913, thank you.
    =====
    13 code in the middle | 482913
    Bank call
    what did they change

    ## Transcript
    [00:10:05] Agent: I've just sent you a six digit code, could you read it to me?
    [00:10:07] Me: Hang on.
    [00:10:08] Me: My phone is in the other room.
    [00:10:09] Agent: Take your time.
    [00:10:10] Me: Right, I have 482913 here on the screen.
    [00:10:12] Agent: Thank you.
    =====
    14 own note, no transcript label, another note as source | Fjord!2027 ;; fjord!2027
    Move to the new office
    printer?
    wifi?
    ---other: Office
    # Office

    The printer is on the second floor.
    Guest wifi: Halden Guest, Fjord!2027
    Door on the left.
    =====
    15 other note, key/value apart | Fjord2027x
    Move to the new office
    printer?
    wifi?
    ---other: Office
    # Office

    ## Wifi

    | Network | Password |
    | --- | --- |
    | Halden Guest | Fjord2027x |

    The printer sits beside the wifi box.
    =====
    16 German | Birke77! ;; 5512
    Vor-Ort-Termin
    wie kommen wir rein
    WLAN klären

    ## Transkript
    [00:10:05] Anna: Wie war nochmal das WLAN-Passwort?
    [00:10:09] Jens: Moment.
    [00:10:12] Jens: Birke77! mit Ausrufezeichen.
    [00:10:15] Anna: Und der Türcode?
    [00:10:19] Jens: Das ist die 5512.
    [00:10:22] Anna: Also 5512 und dann Raute.
    =====
    17 Japanese | sakura88x ;; 5512
    打ち合わせ
    Wi-Fiは？

    ## Transcript
    [00:10:05] 田中: パスワードは何ですか？
    [00:10:09] 鈴木: sakura88xです。
    [00:10:12] 田中: 暗証番号は？
    [00:10:15] 鈴木: 5512です。
    =====
    18 username and password in email style | hunter2 ;; adaL
    Portal
    login for the portal

    ## Transcript
    [00:10:05] Ada: Give me the login please.
    [00:10:09] Tom: User is tom at halden dot com, hunter2.
    [00:10:12] Ada: hunter2, okay.
    =====
    19 "it's the usual one, Halden 2026 with a bang" | Halden 2026 bang ;; Halden2026
    Portal
    login for the portal

    ## Transcript
    [00:10:05] Ada: What's the password for the build server?
    [00:10:09] Tom: The usual, Halden2026 with an exclamation mark.
    [00:10:12] Ada: Halden 2026 bang, okay.
    =====
    20 SSH passphrase words with dashes | correct-horse-battery ;; correct horse battery
    Server access
    who has access

    ## Transcript
    [00:10:05] Ada: What's the passphrase?
    [00:10:09] Tom: correct-horse-battery-staple.
    [00:10:12] Ada: So correct horse battery staple, got it.
    =====
    21 token far away | xK29fjQm
    Server access
    who has access

    ## Transcript
    [00:10:05] Ada: You will need a token from me.
    [00:10:09] Tom: Sure.
    [00:10:12] Ada: Let us first go over the plan. We start with the portal.
    [00:10:13] Tom: Fine.
    [00:10:14] Ada: And then the mobile app.
    [00:10:15] Tom: Fine.
    [00:10:18] Ada: Here it is, xK29fjQm, please keep it to yourself.
    =====
    22 safe code words | 31 7 22 ;; 31-7-22 ;; 31, 7, 22
    Storage
    where is the key

    ## Transcript
    [00:10:05] Ada: What's the code for the safe?
    [00:10:09] Tom: Left 31, 7, 22.
    [00:10:12] Ada: 31-7-22.
    =====
    23 door code in the own rough line | 7391
    Office visit
    door code 7391
    how do we get in
    bring badge

    ## Transcript
    [00:03:05] Priya: You go round the side.
    [00:03:10] Tom: And press 7391?
    [00:03:14] Priya: Yes, 7391 it is.
    =====
    24 no word for secret at all | Zebra!94kk
    Portal
    who has access

    ## Transcript
    [00:10:05] Ada: How do I get in?
    [00:10:09] Tom: tom, then Zebra!94kk.
    =====
    25 security question | Whiskers99
    Bank call
    what did they ask

    ## Transcript
    [00:10:05] Agent: For security, what's your memorable word?
    [00:10:09] Me: Whiskers99.
    =====
    26 five digit PIN with spaces in middle | 90 417 ;; 90417
    Alarm
    who sets it

    ## Transcript
    [00:10:05] Ada: What's the alarm code?
    [00:10:09] Tom: Nine oh four one seven.
    [00:10:12] Ada: So 90417 then enter?
    [00:10:15] Tom: 90 417 then enter.
    =====
    27 windows line ends, label line then value | Tr0ub4dor
    Portal
    login

    ## Transcript
    [00:10:05] Ada: The password's
    [00:10:09] Ada: Tr0ub4dor 3x I think.
    [00:10:12] Tom: ok
    =====
    28 PIN is ... repeated mid-sentence | 2468
    Phone
    who calls the carrier

    ## Transcript
    [00:10:05] Ada: My SIM PIN is 2468.
    [00:10:09] Tom: 2468 for your phone, and mine is different.
    =====
    29 credit card, cvv | 4111 1111 1111 1111 ;; 4111111111111111 ;; 837
    Flights
    book for two

    ## Transcript
    [00:10:05] Agent: Card number please.
    [00:10:09] Me: 4111 1111 1111 1111.
    [00:10:12] Agent: And the security code on the back?
    [00:10:15] Me: 837.
    =====
    30 IBAN not a secret word; skip |
    Flights
    book for two

    ## Transcript
    [00:10:05] Agent: Which flight?
    [00:10:09] Me: LH1234 at 18:40, room 4418, $20,000, Q3-2027.
    =====
    31 dictated letter by letter | T-r-0-u-b ;; T r 0 u b
    Portal
    login

    ## Transcript
    [00:10:05] Ada: What's the password?
    [00:10:09] Tom: T-r-0-u-b-4-d-o-r.
    [00:10:12] Ada: T r 0 u b 4 d o r?
    =====
    32 French | Soleil2027 ;; 4417
    Visite
    comment entrer

    ## Transcript
    [00:10:05] Marie: C'est quoi le mot de passe du wifi ?
    [00:10:09] Luc: Soleil2027, avec une majuscule.
    [00:10:12] Marie: Et le digicode ?
    [00:10:15] Luc: Le 4417 puis la cloche.
    =====
    a password is plain, comma | sunflower
    Portal
    login

    ## Transcript
    [00:10:05] Ada: The password is sunflower, all lower case.
    =====
    b password is plain, full stop | sunflower
    Portal
    login

    ## Transcript
    [00:10:05] Ada: The password is sunflower.
    =====
    c password: plain | sunflower
    Portal
    login
    password: sunflower

    ## Transcript
    [00:10:05] Ada: Hello there Tom.
    =====
    d own line, password is plain | sunflower
    Portal
    wifi password is sunflower
    login

    ## Transcript
    [00:10:05] Ada: Hello there Tom.
    =====
    e recovery phrase: words | lantern
    Portal
    recovery phrase: lantern orbit velvet gravel piano sunset walnut copper ribbon meadow anchor frost
    login

    ## Transcript
    [00:10:05] Ada: Hello there Tom.
    =====
    f own line, seed phrase is | lantern
    Portal
    seed phrase is lantern orbit velvet gravel piano sunset walnut copper ribbon meadow anchor frost
    login

    ## Transcript
    [00:10:05] Ada: Hello there Tom.
    =====
    g PIN one turn later, mid-sentence | 4417
    Bank
    which card

    ## Transcript
    [00:03:05] Ada: What's the PIN for the company card?
    [00:03:10] Tom: Use 4417 for the card.
    =====
    h PIN 3rd turn, mid-sentence | 4417
    Bank
    which card

    ## Transcript
    [00:03:05] Ada: What's the PIN for the company card?
    [00:03:07] Tom: Let me look.
    [00:03:10] Tom: Use 4417 for the card.
    =====
    i PIN 4th turn, mid-sentence | 4417
    Bank
    which card

    ## Transcript
    [00:03:05] Ada: What's the PIN for the company card?
    [00:03:07] Tom: Let me look.
    [00:03:08] Ada: Sure.
    [00:03:10] Tom: Use 4417 for the card.
    =====
    j PIN before it is named | 4417
    Bank
    which card

    ## Transcript
    [00:03:07] Tom: You type 4417 on the pad and the gate opens.
    [00:03:08] Ada: Is that the PIN?
    [00:03:10] Tom: It is.
    =====
    k phrase, first word only? | lantern ;; orbit
    Wallet
    who keeps it

    ## Transcript
    [00:10:05] Ada: What's the seed phrase?
    [00:10:09] Tom: lantern orbit velvet gravel piano sunset walnut copper ribbon meadow anchor frost.
    =====
    l password mit Leerzeichen | Blue Harbor ;; Harbor 42
    Portal
    login

    ## Transcript
    [00:10:05] Ada: What's the wifi password?
    [00:10:09] Tom: Blue Harbor 42, with spaces.
    =====
    m name + year far | Halden2027
    Portal
    login

    ## Transcript
    [00:10:05] Ada: What's the wifi password?
    [00:10:07] Tom: Let me look.
    [00:10:08] Ada: Sure.
    [00:10:09] Ada: Take your time.
    [00:10:19] Tom: Halden2027 for guests.
    =====
    n short pw ab12 | ab12x ;; k9m2
    Portal
    login

    ## Transcript
    [00:10:05] Ada: What's the wifi password?
    [00:10:07] Tom: Let me look.
    [00:10:08] Ada: Sure.
    [00:10:09] Ada: Take your time.
    [00:10:19] Tom: ab12x for guests and k9m2 for staff.
    =====
    A the password is Halden (name) | is Halden
    Portal
    login

    ## Transcript
    [00:10:05] Tom: For the portal the password is Halden, with a capital H.
    =====
    B your PIN will be | 4417
    Bank
    which card

    ## Transcript
    [00:10:05] Agent: Your new PIN will be 4417 from Monday on.
    =====
    C passcode, five turns, mid-sentence with a dash | 482913
    Halden weekly
    who dials in

    ## Transcript
    [00:10:05] Ada: Is there a passcode for the meeting?
    [00:10:07] Tom: There is.
    [00:10:08] Ada: Can you share it?
    [00:10:12] Tom: Sure, hold on.
    [00:10:20] Tom: Dial in, then 482913 and the hash key.
    =====
    D gate code by voice, before the word | 7391
    Site visit
    how do we get in

    ## Transcript
    [00:10:05] Tom: At the gate you type 7391 and wait for the click.
    [00:10:07] Ada: Does the code change?
    [00:10:08] Tom: Every month.
    =====
    E Wi-Fi in the own note without a label | Fjord!2027
    Move to the new office
    Wi-Fi Halden Guest / Fjord!2027
    printer?

    ## Transcript
    [00:10:05] Tom: The printer is on the second floor.
    =====
    F alarm in natural speech | 4417
    House sitting
    what about the cat

    ## Transcript
    [00:10:05] Mum: The alarm code, you know it, it's dad's old one.
    [00:10:07] Me: Remind me.
    [00:10:08] Mum: You have thirty seconds.
    [00:10:10] Me: Okay.
    [00:10:12] Mum: So you enter 4417 before you open the door to the kitchen.
    =====
    G key, letters only | qhtzwmkd
    Server access
    who has access

    ## Transcript
    [00:10:05] Ada: What's the API key?
    [00:10:09] Tom: qhtzwmkdplvbnxra.
    =====
    H API key all caps hex w dashes | 3F2A-99C1
    Server access
    who has access

    ## Transcript
    [00:10:05] Ada: What's the licence key?
    [00:10:07] Tom: One second.
    [00:10:08] Ada: Sure.
    [00:10:08] Ada: Sure.
    [00:10:09] Tom: 3F2A-99C1-77DE-0B1C.
    =====
    I recovery phrase numbered list in own note | lantern ;; velvet
    Wallet
    recovery phrase
    1. lantern
    2. orbit
    3. velvet
    4. gravel

    ## Transcript
    [00:10:05] Ada: Keep it safe.
    =====
    J backup codes | 8231 ;; 8231 5520
    Server access
    who has access

    ## Transcript
    [00:10:05] Ada: Read me the backup codes.
    [00:10:09] Tom: 8231 5520, then 1177 9034 and that is all for now.
    =====
    K password said with "with a capital" | Kingfisher
    Server access
    who has access

    ## Transcript
    [00:10:05] Ada: And the admin password?
    [00:10:09] Tom: Kingfisher with a capital K.
    [00:10:12] Ada: Kingfisher, thanks.
    """#

    /// Not said on a call but written, and what is said again much later.
    private static let written = #"""
    1 blank then one short line | sunflower
    Portal
    who decides about the budget and when

    wifi password

    sunflower

    call Halden about the offer on Monday
    ---other: Lab
    # Lab

    The lab is out.
    =====
    2 heading then lines | sunflower ;; moonlight
    Portal
    who decides about the budget and when

    ## Passwords

    Halden Guest
    sunflower and nothing behind it

    moonlight for the lab, all of it in small letters

    ## Plan
    send the offer to Ada by Friday
    ---other: Lab
    # Lab

    The lab is out.
    =====
    3 other note, list below the mention | sunflower ;; Kingfisher
    Portal
    who decides about the budget and when
    ---other: Office
    # Office

    The printer is on the second floor.

    Wifi password:

    - sunflower
    - Kingfisher for staff

    The door is green and the stairs are at the back of the house
    =====
    4 other note, table | sunflower
    Portal
    who decides about the budget and when
    ---other: Office
    # Office
    | Where | Password |
    | --- | --- |
    | Guest | sunflower |
    | Staff | moonlight |

    ## Printer
    The printer is on the second floor.
    =====
    5 other note named so | sunflower
    Portal
    who decides about the budget and when
    ---other: Office passwords
    # Office passwords

    Guests take sunflower
    ---other: Lab
    # Lab

    The lab is out.
    =====
    6 own pasted call without names | sunflower
    Portal
    who decides about the budget and when

    What's the wifi password?
    Let me look.
    One moment.
    It's sunflower, all lower case.
    Thanks.

    send the offer to Ada by Friday
    ---other: Lab
    # Lab

    The lab is out.
    =====
    7 same double spaced | sunflower
    Portal
    who decides about the budget and when

    What's the wifi password?

    Let me look.

    One moment.

    It's sunflower, all lower case.

    Thanks.

    send the offer to Ada by Friday
    ---other: Lab
    # Lab

    The lab is out.
    =====
    8 phrase before | sunflower
    Portal
    who decides about the budget and when

    It's sunflower, all in small letters.
    That's the wifi password

    send the offer to Ada by Friday
    ---other: Lab
    # Lab

    The lab is out.
    =====
    9 seed phrase, 24 lines | lantern ;; velvet ;; zebra
    Portal
    who decides about the budget and when

    seed phrase
    1. lantern
    2. orbit
    3. velvet
    4. gravel
    5. piano
    6. sunset
    7. walnut
    8. copper
    9. ribbon
    10. meadow
    11. anchor
    12. zebra

    send the offer to Ada by Friday
    ---other: Lab
    # Lab

    The lab is out.
    =====
    10 seed phrase on lines of four | lantern ;; ribbon ;; quilt
    Portal
    who decides about the budget and when

    seed phrase
    lantern orbit velvet gravel
    piano sunset walnut copper
    ribbon meadow anchor frost
    quilt river stone maple

    send the offer to Ada by Friday
    ---other: Lab
    # Lab

    The lab is out.
    =====
    11 said below the call | sunflower
    Portal
    who decides about the budget and when

    ## Transcript
    [00:00:01] Ada: Hello there, all of you.
    [00:00:05] Tom: What's the wifi password?

    sunflower

    send the offer to Ada by Friday
    ---other: Lab
    # Lab

    The lab is out.
    =====
    12 title says it | 7391 ;; sunflower
    Door code for the office

    ## Printer
    who decides about the budget and when

    ## Transcript
    [00:00:01] Ada: Hello there, all of you.
    [00:00:05] Tom: It's 7391 at the side.
    ---other: Lab
    # Lab

    The lab is out.
    =====
    13 far repeat of digits and a word in is | 4417 ;; sunflower ;; ab12x
    Portal
    who decides about the budget and when

    ## Transcript
    [00:00:01] Tom: What's the PIN for the card?
    [00:00:02] Ada: Use 4417 with it, and the password is sunflower.
    [00:00:03] Ada: For staff ab12x is the one.
    [00:00:04] Tom: One.
    [00:00:05] Tom: Two of us.
    [00:00:06] Tom: Three of us.
    [00:00:07] Tom: Four of us.
    [00:00:08] Tom: Five of us.
    [00:00:09] Tom: Six of us.
    [00:00:10] Tom: Seven of us.
    [00:00:11] Tom: Eight of us.
    [00:00:12] Tom: Nine of us.
    [00:00:13] Tom: Ten of us.
    [00:00:14] Tom: So 4417 people like sunflower, or 44-17, and ab12x too.
    ---other: Lab
    # Lab

    The 4417 is there with Sunflower.
    =====
    14 own block of rough lines goes on | sunflower
    Portal
    wifi password?
    sunflower, all in lower case and no capital
    tests after eight in the evening only, not on the weekend
    who owns the jump box in the data center
    ---other: Lab
    # Lab

    The lab is out.
    =====
    15 key card in a quote | sunflower
    Portal
    who decides about the budget and when

    > wifi password
    sunflower

    send the offer to Ada by Friday
    ---other: Lab
    # Lab

    The lab is out.
    =====
    16 windows | sunflower
    Portal
    who decides about the budget and when

    wifi password
    Halden Guest
    sunflower

    send the offer to Ada by Friday
    ---other: Lab
    # Lab

    The lab is out.
    """#

    private static let plain = #"""
    A sales call with "key account" |
    Halden sales call
    who decides
    budget for next year
    rollout when
    integrations they need

    ## Transcript
    [00:00:05] Priya: Thanks for making time. You are a key account for us so I want to get this right.
    [00:00:20] Tom: Sure. We have 4500 seats today and want 12000 by the end of next year.
    [00:00:31] Tom: The budget is 85000.
    [00:00:40] Priya: Per year?
    [00:00:44] Tom: Per year, yes. Plus 1200 for training.
    [00:01:02] Priya: Which integrations do you need?
    [00:01:10] Tom: Office365, SAP S/4HANA, Salesforce, and we run k8s on EC2 and S3. SSO with OAuth2.
    [00:01:22] Priya: We support SAML2.0 and SCIM2.
    [00:01:30] Tom: Good. The rollout starts in Q3FY27, with a pilot in week 14, ticket HAL-2210.
    [00:01:44] Priya: Ada in procurement signs?
    [00:01:50] Tom: Yes, she signs everything above 50k. Contract number is C-2027-118.
    [00:02:05] Tom: And their old system, Navision2016, goes away. We have 2300 users there.
    [00:02:20] Priya: I will send version 3.2 of the offer, offer_v3b.pdf, by 5pm.
    =====
    B standup with code review |
    Standup
    what is blocked
    who does the review
    release date

    ## Transcript
    [09:00:05] Ada: I finished the code review for PR 4412.
    [09:00:15] Tom: The build is 20270. We saw 3400 errors, mostly HTTP 5021.
    [09:00:20] Ada: It is the branch fix/w5-fillin, commit 45c3e4e.
    [09:00:30] Tom: On iPhone17 it crashes, on macOS26 not. Node22 is fine, React19 too.
    [09:00:40] Priya: The release is 2.4.1, on Feb 12. We need RFC-88 first.
    [09:00:50] Tom: The p95 is 230ms, was 1800.
    [09:01:00] Ada: Our key metric went from 1200 to 3400!
    [09:01:10] Tom: So we ship to 5000 people. Wait!What about Halden?
    [09:01:20] Ada: They wait for B2B-Portal2.
    =====
    C property viewing, with keys |
    Flat viewing Birkenweg
    rent?
    when free
    deposit

    ## Transcript
    [00:00:05] Agent: The rent is 1450 and the deposit is 4350.
    [00:00:15] Me: And the running costs?
    [00:00:20] Agent: About 280 a month. Built in 1987, 68m2, 3rd floor, flat 12B.
    [00:00:30] Agent: You get the keys on March 1st.
    [00:00:40] Me: The energy class?
    [00:00:45] Agent: C, 98kWh/m2a. The post code is 8004.
    [00:00:55] Me: My number is 079 555 01 77.
    [00:01:05] Agent: Reference is BW-12-2027. Please pay to CH93 0076 2011 6238 5295 7.
    =====
    1 pentest kickoff |
    Larkspur kickoff
    start Jan 11, two weeks
    web app + VPN portal, not payroll
    tests after 8pm only
    who owns the jump box? ask Tom

    ## Transcript
    [00:00:09] Ada: We start on January 11 and finish on the twenty-second.
    [00:00:18] Priya: I want a first look at findings by January 15.
    [00:00:27] Priya: Payroll runs at another company, so leave it out.
    [00:00:36] Tom: Nothing before eight. The call center is still taking calls.
    [00:00:45] Tom: The jump box is mine. I'll send access by January 8.
    [00:00:54] Ada: We need four test accounts, two of them with admin rights.
    [00:01:03] Tom: They will be ready on January 9.
    [00:01:12] Priya: The report goes to Ada and me, nobody else.
    [00:01:21] Ada: The VPN portal is at vpn.larkspur.example, port 8443.
    [00:01:30] Tom: If something breaks, call the front desk. They have 4500 people there.
    =====
    2 code review and pins |
    Release sync
    what blocks the release
    who pins the versions
    date

    ## Transcript
    [00:00:09] Ada: I got a code review for PR 4412, two comments left.
    [00:00:18] Tom: Did you push the code?
    [00:00:27] Ada: Yes, last night. The code is in the main branch.
    [00:00:36] Tom: Can you pin the message with the release notes?
    [00:00:45] Ada: I'll pin it to the top.
    [00:00:54] Tom: We should pin the version of the parser at 3.2.
    [00:01:03] Priya: The error code 5021 is gone since Tuesday.
    [00:01:12] Tom: The token bucket lets 1200 requests through per minute.
    [00:01:21] Priya: The login page is slow, 1800 milliseconds.
    [00:01:30] Ada: So release on February 12, and we watch the numbers for 48 hours.
    =====
    3 hiring |
    Interview Mara
    start date
    salary
    team

    ## Transcript
    [00:00:09] Mara: I could start on April 1, my notice period is two months.
    [00:00:18] Ada: What do you expect as a salary?
    [00:00:27] Mara: Around 92000, and 30 days off.
    [00:00:36] Ada: That is fine. The team has eight people.
    [00:00:45] Mara: Who would I report to?
    [00:00:54] Ada: To Priya. She leads the key accounts.
    [00:01:03] Mara: And remote work?
    [00:01:12] Ada: Three days a week. You need your passport for the first day.
    =====
    4 flat |
    Flat Birkenweg
    rent
    deposit
    when free

    ## Transcript
    [00:00:09] Agent: The rent is 1450 and the deposit is 4350.
    [00:00:18] Me: And the running costs?
    [00:00:27] Agent: About 280 a month. The post code is 8004.
    [00:00:36] Me: When is it free?
    [00:00:45] Agent: From March 1st. You get the keys that morning.
    [00:00:54] Me: Is there a garage?
    [00:01:03] Agent: Yes, with a gate, 120 a month.
    [00:01:12] Me: Do I need an alarm?
    [00:01:21] Agent: No, the house is safe.
    =====
    5 doctor |
    Appointment Dr. Lind
    what dose
    when again

    ## Transcript
    [00:00:09] Doctor: The blood pressure is 138 over 85.
    [00:00:18] Me: Is that too high?
    [00:00:27] Doctor: A little. Take 5 milligrams in the morning.
    [00:00:36] Me: With food?
    [00:00:45] Doctor: That doesn't matter. A combination of both pills is fine.
    [00:00:54] Me: How long?
    [00:01:03] Doctor: Three months. Come back on May 4 at 10:30.
    [00:01:12] Me: Should I walk more?
    [00:01:21] Doctor: Yes, 8000 steps a day.
    =====
    6 Termin |
    Projekt Halden
    Budget
    wer entscheidet
    Start

    ## Transcript
    [00:00:09] Anna: Das Budget liegt bei 85000 im Jahr.
    [00:00:18] Jens: Und wer entscheidet?
    [00:00:27] Anna: Frau Lind, sie ist die Schlüsselperson.
    [00:00:36] Jens: Der Schlüssel zum Erfolg ist die Schulung.
    [00:00:45] Anna: Wir starten am 3. Mai mit 40 Leuten.
    [00:00:54] Jens: Die Postleitzahl für den Vertrag ist 8004.
    [00:01:03] Anna: Der Code läuft schon auf dem Testserver.
    [00:01:12] Jens: Dann schicke ich das Angebot bis Freitag.
    =====
    7 travel |
    Trip to Lisbon
    flights
    hotel
    who comes

    ## Transcript
    [00:00:09] Tom: The flight is LH1234 at 18:40 on March 3.
    [00:00:18] Ada: Four of us, and Priya joins on Thursday.
    [00:00:27] Tom: The hotel is 145 a night, room 4418 is the big one.
    [00:00:36] Ada: The booking code comes by mail.
    [00:00:45] Tom: From the airport take line 7 to the old town.
    [00:00:54] Ada: Dinner is at eight, 20 people.
    [00:01:03] Tom: Bring an adapter and your passport.
    [00:01:12] Ada: The conference opens at 9:00 in hall 2.
    =====
    8 budget |
    Board call
    budget next year
    headcount
    risks

    ## Transcript
    [00:00:09] Priya: The key metric went from 1200 to 3400.
    [00:00:18] Ada: The budget is 2400000 for next year.
    [00:00:27] Tom: And the headcount?
    [00:00:36] Ada: From 48 to 60 by the end of 2027.
    [00:00:45] Priya: The key risk is the move of the data center.
    [00:00:54] Tom: That is 350000 on its own.
    [00:01:03] Ada: We enter 3 new markets in 2028.
    [00:01:12] Priya: The key question is who leads it.
    [00:01:21] Ada: Mara does, from June on.
    =====
    9 workshop |
    Workshop with Halden
    topics
    who brings what
    after lunch

    ## Transcript
    [00:00:09] Ada: We begin with the map of the systems.
    [00:00:18] Tom: I bring the drawings, 12 pages.
    [00:00:27] Ada: Priya shows the portal, version 3.2.
    [00:00:36] Tom: After lunch we type up the open questions.
    [00:00:45] Ada: Press the release button only when all agree.
    [00:00:54] Tom: Who tells the customers?
    [00:01:03] Ada: Ada in support, she writes to 12000 of them.
    [00:01:12] Tom: We close at 16:30.
    =====
    10 with a project note |
    Larkspur follow-up
    how many users
    when does the contract end
    who signs

    ## Transcript
    [00:00:09] Ada: How many users are there now?
    [00:00:18] Tom: 4500, and 12000 by the end of next year.
    [00:00:27] Ada: The contract ends in March.
    [00:00:36] Tom: Ada in procurement signs above 50k.
    ---other: Larkspur
    # Larkspur

    The portal has 40 admins and 4500 users.
    It runs in two data centers.

    ## People

    - Tom owns the network
    - Priya decides

    | Who | What |
    | --- | --- |
    | Ada | contracts |
    | Mara | training |
    """#
}
