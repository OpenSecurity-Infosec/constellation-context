/// Nouns that end like a word for how something is, and how to tell the two
/// apart where a sentence leaves no doubt.
extension SaidWords {
    private static func set(_ list: String) -> Set<String> { SecretWords.set(list) }

    /// "Elephant" ends like "important". Animals, plants, food and other things
    /// that nobody says of a password.
    static let nouns = set("""
        elephant pheasant cormorant croissant currant restaurant tyrant pendant infant peasant merchant servant sergeant \
        goldfish swordfish jellyfish starfish catfish crayfish cuttlefish sunfish blowfish angelfish shellfish radish relish horseradish dervish \
        seed steed weed reed seaweed shed sled vegetable constable \
        factory hickory victory ivory chicory library canary rosemary estuary sanctuary dromedary aviary olive chive beehive endive locomotive \
        monument basement garment pavement cement ornament parchment peppermint tournament \
        station champion dandelion scorpion stallion pavilion medallion bastion constellation carnation \
        lightning pudding sterling wedding building herring starling duckling dumpling darling sapling gosling earring shilling viking lapwing waxwing icing \
        octopus platypus walrus hibiscus asparagus crocus citrus lotus cactus eucalyptus lioness wilderness \
        könig honig essig käfig pfennig zeisig rettich teppich kranich nachbar minibar altar kolibri amboss \
        zeitung festung \
        café bébé canapé araignée cheminée poupée fusée musée dragée orchidée azalée scarabée \
        musique boutique brique moustique basilique mosaïque victoire balançoire armoire baignoire passoire patinoire nageoire \
        coccinelle hirondelle gazelle cannelle marelle dentelle tourterelle sauterelle ficelle chapelle vaisselle ombrelle citronnelle prunelle \
        helado pescado abogado soldado granada espada ensalada cascada empanada limonada mermelada almohada \
        vestido sonido partido comida bebida zanahoria victoria escritorio olivo oliva
        """)

    /// Said of nothing where "the password is" stands before it, but an answer
    /// or a mark of time elsewhere: "Summer?"
    private static let things = set("summer winter spring autumn midnight house school orange pizza coffee sommer herbst frühling schule haus été hiver printemps automne escuela casa verano invierno primavera otoño")

    /// Words with an ending that most nouns have, and yet said of passwords.
    private static let known = set("""
        mandatory compulsory obligatory advisory regulatory statutory satisfactory unsatisfactory contradictory introductory explanatory discriminatory participatory perfunctory accusatory \
        arbitrary necessary unnecessary temporary proprietary primary secondary tertiary binary customary ordinary extraordinary imaginary involuntary voluntary elementary supplementary complementary complimentary preliminary momentary literary military honorary solitary sanitary unitary legendary hereditary contrary revolutionary evolutionary stationary contemporary monetary rudimentary discretionary fragmentary disciplinary exclusionary precautionary probationary sedentary sensory subsidiary supervisory transitory unsanitary illusory exploratory defamatory inflammatory derogatory predatory \
        important unimportant redundant relevant irrelevant compliant noncompliant constant dominant significant insignificant blatant resistant tolerant intolerant instant vacant distant reluctant abundant hesitant dependant pleasant unpleasant brilliant elegant ignorant observant rampant reliant repugnant stagnant vibrant vigilant dormant exorbitant flagrant predominant variant invariant adamant extravagant defiant deviant extant arrogant buoyant militant nonchalant resonant radiant flamboyant malignant participant applicant \
        requirement requirements management entitlement development document payment assessment agreement commitment embarrassment environment deployment replacement improvement argument element implement department equipment \
        authentication authorization authorisation encryption decryption protection verification validation rotation question option exception production information description version permission expression session configuration identification duplication generation combination variation abbreviation concatenation transmission suggestion recommendation obligation limitation violation precaution prevention provision decision discussion section function action transition translation extension confusion solution \
        security insecurity complexity simplicity priority quality reality possibility impossibility necessity responsibility vulnerability utility identity liability availability confidentiality integrity authority capability property formality ambiguity uncertainty absurdity rarity \
        weakness uselessness madness awareness readiness business illness craziness nothingness strictness uniqueness randomness correctness \
        voraussetzung bedingung verschlüsselung vorschrift anmeldung anforderung verpflichtung empfehlung änderung prüfung lösung erinnerung einstellung sicherung zumutung katastrophe sicherheit vergangenheit wahrheit gewohnheit unsicherheit gelegenheit möglichkeit notwendigkeit kleinigkeit schwierigkeit nebensächlichkeit \
        set due raw odd dry wet shy fat hot ill mad fit apt dim tba idk lol art law lie gag bug hit hex web net ssh ssl tls api url pii phi put cut hid led met fed lit tot roh rot nul mal key fix sub opt run top mid why ago him her icy sly get rid sat sit add
        """)

    /// For the clearest form of all, "the password is" and one word more: a noun
    /// is one, whatever its ending, and so are "fox" and "elephant". What says
    /// how the password is, isn't, nor is an answer of every day.
    static func mayBeNoun(_ word: String) -> Bool {
        if mayBeOne(word) { return !known.contains(word) }
        guard word.count > 2, word.allSatisfy(\.isLetter), !hasNoGaps(Array(word.utf8)) else { return false }
        return things.contains(word) || nounEndings.contains { word.count > $0.count + 2 && word.hasSuffix($0) } && !known.contains(word) && isUnsaid(word)
    }

    /// More nouns than anything else have these. Of the words in "ed", "able",
    /// "ive" and "ing" only `nouns` are.
    private static let nounEndings = ["ory", "ary", "ant", "ment", "tion", "sion", "ity", "ness", "ung", "keit", "heit"]
}
