import Foundation

/// BIP-39 English word list. SHA-256 of the newline-separated list: 2f5eed53a4727b4bf8880d8f3f199efc90e58503646d9ff8eff3a2ed3b24dbda
/// Decoy phrases only: never put funds behind them.
enum RecoveryPhrase {
    static func make(entropy: Data) throws -> String {
        guard entropy.count == 16, words.count == 2048 else { throw Issue("Invalid recovery phrase entropy or dictionary.") }
        let checksum = firstSHA256Byte(Array(entropy)) >> 4
        var bits = entropy.flatMap { byte in (0..<8).reversed().map { (Int(byte) >> $0) & 1 } }
        bits += (0..<4).reversed().map { (Int(checksum) >> $0) & 1 }
        return stride(from: 0, to: 132, by: 11).map { start in
            words[bits[start..<start+11].reduce(0) { ($0 << 1) | $1 }]
        }.joined(separator: " ")
    }

    /// Checks for twelve list words with a valid checksum, as make(entropy:) writes them.
    static func isWellFormed(_ phrase: String) -> Bool {
        let parts = phrase.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 12, words.count == 2048 else { return false }
        var bits: [Int] = []
        for part in parts {
            guard let index = words.firstIndex(of: part) else { return false }
            bits += (0..<11).reversed().map { (index >> $0) & 1 }
        }
        let entropy = stride(from: 0, to: 128, by: 8).map { start in
            UInt8(bits[start..<start+8].reduce(0) { ($0 << 1) | $1 })
        }
        let checksum = bits[128..<132].reduce(0) { ($0 << 1) | $1 }
        return Int(firstSHA256Byte(entropy) >> 4) == checksum
    }

    /// One SHA-256 block for a 16-byte input: BIP-39 needs only the first four bits.
    private static func firstSHA256Byte(_ input: [UInt8]) -> UInt8 {
        precondition(input.count == 16)
        let block = input + [0x80] + Array(repeating: UInt8(0), count: 46) + [0x80]
        precondition(block.count == 64)
        var w = [UInt32](repeating: 0, count: 64)
        for i in 0..<16 {
            for j in 0..<4 { w[i] = (w[i] << 8) | UInt32(block[i * 4 + j]) }
        }
        func rotate(_ x: UInt32, _ n: UInt32) -> UInt32 { (x >> n) | (x << (32 - n)) }
        for i in 16..<64 {
            let a = w[i-15], b = w[i-2]
            let s0 = rotate(a, 7) ^ rotate(a, 18) ^ (a >> 3)
            let s1 = rotate(b, 17) ^ rotate(b, 19) ^ (b >> 10)
            w[i] = w[i-16] &+ s0 &+ w[i-7] &+ s1
        }
        var a: UInt32 = 0x6a09e667, b: UInt32 = 0xbb67ae85, c: UInt32 = 0x3c6ef372, d: UInt32 = 0xa54ff53a
        var e: UInt32 = 0x510e527f, f: UInt32 = 0x9b05688c, g: UInt32 = 0x1f83d9ab, h: UInt32 = 0x5be0cd19
        for i in 0..<64 {
            let s1 = rotate(e, 6) ^ rotate(e, 11) ^ rotate(e, 25)
            let ch = (e & f) ^ (~e & g)
            let t1 = h &+ s1 &+ ch &+ constants[i] &+ w[i]
            let s0 = rotate(a, 2) ^ rotate(a, 13) ^ rotate(a, 22)
            let maj = (a & b) ^ (a & c) ^ (b & c)
            let t2 = s0 &+ maj
            h = g; g = f; f = e; e = d &+ t1; d = c; c = b; b = a; a = t1 &+ t2
        }
        return UInt8((a &+ 0x6a09e667) >> 24)
    }
    private static let constants: [UInt32] = [
        0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,
        0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,
        0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,
        0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,
        0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,
        0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,
        0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,
        0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2
    ]
    static let words = """
    abandon ability able about above absent absorb abstract absurd abuse access accident account accuse achieve acid
    acoustic acquire across act action actor actress actual adapt add addict address adjust admit adult advance
    advice aerobic affair afford afraid again age agent agree ahead aim air airport aisle alarm album
    alcohol alert alien all alley allow almost alone alpha already also alter always amateur amazing among
    amount amused analyst anchor ancient anger angle angry animal ankle announce annual another answer antenna antique
    anxiety any apart apology appear apple approve april arch arctic area arena argue arm armed armor
    army around arrange arrest arrive arrow art artefact artist artwork ask aspect assault asset assist assume
    asthma athlete atom attack attend attitude attract auction audit august aunt author auto autumn average avocado
    avoid awake aware away awesome awful awkward axis baby bachelor bacon badge bag balance balcony ball
    bamboo banana banner bar barely bargain barrel base basic basket battle beach bean beauty because become
    beef before begin behave behind believe below belt bench benefit best betray better between beyond bicycle
    bid bike bind biology bird birth bitter black blade blame blanket blast bleak bless blind blood
    blossom blouse blue blur blush board boat body boil bomb bone bonus book boost border boring
    borrow boss bottom bounce box boy bracket brain brand brass brave bread breeze brick bridge brief
    bright bring brisk broccoli broken bronze broom brother brown brush bubble buddy budget buffalo build bulb
    bulk bullet bundle bunker burden burger burst bus business busy butter buyer buzz cabbage cabin cable
    cactus cage cake call calm camera camp can canal cancel candy cannon canoe canvas canyon capable
    capital captain car carbon card cargo carpet carry cart case cash casino castle casual cat catalog
    catch category cattle caught cause caution cave ceiling celery cement census century cereal certain chair chalk
    champion change chaos chapter charge chase chat cheap check cheese chef cherry chest chicken chief child
    chimney choice choose chronic chuckle chunk churn cigar cinnamon circle citizen city civil claim clap clarify
    claw clay clean clerk clever click client cliff climb clinic clip clock clog close cloth cloud
    clown club clump cluster clutch coach coast coconut code coffee coil coin collect color column combine
    come comfort comic common company concert conduct confirm congress connect consider control convince cook cool copper
    copy coral core corn correct cost cotton couch country couple course cousin cover coyote crack cradle
    craft cram crane crash crater crawl crazy cream credit creek crew cricket crime crisp critic crop
    cross crouch crowd crucial cruel cruise crumble crunch crush cry crystal cube culture cup cupboard curious
    current curtain curve cushion custom cute cycle dad damage damp dance danger daring dash daughter dawn
    day deal debate debris decade december decide decline decorate decrease deer defense define defy degree delay
    deliver demand demise denial dentist deny depart depend deposit depth deputy derive describe desert design desk
    despair destroy detail detect develop device devote diagram dial diamond diary dice diesel diet differ digital
    dignity dilemma dinner dinosaur direct dirt disagree discover disease dish dismiss disorder display distance divert divide
    divorce dizzy doctor document dog doll dolphin domain donate donkey donor door dose double dove draft
    dragon drama drastic draw dream dress drift drill drink drip drive drop drum dry duck dumb
    dune during dust dutch duty dwarf dynamic eager eagle early earn earth easily east easy echo
    ecology economy edge edit educate effort egg eight either elbow elder electric elegant element elephant elevator
    elite else embark embody embrace emerge emotion employ empower empty enable enact end endless endorse enemy
    energy enforce engage engine enhance enjoy enlist enough enrich enroll ensure enter entire entry envelope episode
    equal equip era erase erode erosion error erupt escape essay essence estate eternal ethics evidence evil
    evoke evolve exact example excess exchange excite exclude excuse execute exercise exhaust exhibit exile exist exit
    exotic expand expect expire explain expose express extend extra eye eyebrow fabric face faculty fade faint
    faith fall false fame family famous fan fancy fantasy farm fashion fat fatal father fatigue fault
    favorite feature february federal fee feed feel female fence festival fetch fever few fiber fiction field
    figure file film filter final find fine finger finish fire firm first fiscal fish fit fitness
    fix flag flame flash flat flavor flee flight flip float flock floor flower fluid flush fly
    foam focus fog foil fold follow food foot force forest forget fork fortune forum forward fossil
    foster found fox fragile frame frequent fresh friend fringe frog front frost frown frozen fruit fuel
    fun funny furnace fury future gadget gain galaxy gallery game gap garage garbage garden garlic garment
    gas gasp gate gather gauge gaze general genius genre gentle genuine gesture ghost giant gift giggle
    ginger giraffe girl give glad glance glare glass glide glimpse globe gloom glory glove glow glue
    goat goddess gold good goose gorilla gospel gossip govern gown grab grace grain grant grape grass
    gravity great green grid grief grit grocery group grow grunt guard guess guide guilt guitar gun
    gym habit hair half hammer hamster hand happy harbor hard harsh harvest hat have hawk hazard
    head health heart heavy hedgehog height hello helmet help hen hero hidden high hill hint hip
    hire history hobby hockey hold hole holiday hollow home honey hood hope horn horror horse hospital
    host hotel hour hover hub huge human humble humor hundred hungry hunt hurdle hurry hurt husband
    hybrid ice icon idea identify idle ignore ill illegal illness image imitate immense immune impact impose
    improve impulse inch include income increase index indicate indoor industry infant inflict inform inhale inherit initial
    inject injury inmate inner innocent input inquiry insane insect inside inspire install intact interest into invest
    invite involve iron island isolate issue item ivory jacket jaguar jar jazz jealous jeans jelly jewel
    job join joke journey joy judge juice jump jungle junior junk just kangaroo keen keep ketchup
    key kick kid kidney kind kingdom kiss kit kitchen kite kitten kiwi knee knife knock know
    lab label labor ladder lady lake lamp language laptop large later latin laugh laundry lava law
    lawn lawsuit layer lazy leader leaf learn leave lecture left leg legal legend leisure lemon lend
    length lens leopard lesson letter level liar liberty library license life lift light like limb limit
    link lion liquid list little live lizard load loan lobster local lock logic lonely long loop
    lottery loud lounge love loyal lucky luggage lumber lunar lunch luxury lyrics machine mad magic magnet
    maid mail main major make mammal man manage mandate mango mansion manual maple marble march margin
    marine market marriage mask mass master match material math matrix matter maximum maze meadow mean measure
    meat mechanic medal media melody melt member memory mention menu mercy merge merit merry mesh message
    metal method middle midnight milk million mimic mind minimum minor minute miracle mirror misery miss mistake
    mix mixed mixture mobile model modify mom moment monitor monkey monster month moon moral more morning
    mosquito mother motion motor mountain mouse move movie much muffin mule multiply muscle museum mushroom music
    must mutual myself mystery myth naive name napkin narrow nasty nation nature near neck need negative
    neglect neither nephew nerve nest net network neutral never news next nice night noble noise nominee
    noodle normal north nose notable note nothing notice novel now nuclear number nurse nut oak obey
    object oblige obscure observe obtain obvious occur ocean october odor off offer office often oil okay
    old olive olympic omit once one onion online only open opera opinion oppose option orange orbit
    orchard order ordinary organ orient original orphan ostrich other outdoor outer output outside oval oven over
    own owner oxygen oyster ozone pact paddle page pair palace palm panda panel panic panther paper
    parade parent park parrot party pass patch path patient patrol pattern pause pave payment peace peanut
    pear peasant pelican pen penalty pencil people pepper perfect permit person pet phone photo phrase physical
    piano picnic picture piece pig pigeon pill pilot pink pioneer pipe pistol pitch pizza place planet
    plastic plate play please pledge pluck plug plunge poem poet point polar pole police pond pony
    pool popular portion position possible post potato pottery poverty powder power practice praise predict prefer prepare
    present pretty prevent price pride primary print priority prison private prize problem process produce profit program
    project promote proof property prosper protect proud provide public pudding pull pulp pulse pumpkin punch pupil
    puppy purchase purity purpose purse push put puzzle pyramid quality quantum quarter question quick quit quiz
    quote rabbit raccoon race rack radar radio rail rain raise rally ramp ranch random range rapid
    rare rate rather raven raw razor ready real reason rebel rebuild recall receive recipe record recycle
    reduce reflect reform refuse region regret regular reject relax release relief rely remain remember remind remove
    render renew rent reopen repair repeat replace report require rescue resemble resist resource response result retire
    retreat return reunion reveal review reward rhythm rib ribbon rice rich ride ridge rifle right rigid
    ring riot ripple risk ritual rival river road roast robot robust rocket romance roof rookie room
    rose rotate rough round route royal rubber rude rug rule run runway rural sad saddle sadness
    safe sail salad salmon salon salt salute same sample sand satisfy satoshi sauce sausage save say
    scale scan scare scatter scene scheme school science scissors scorpion scout scrap screen script scrub sea
    search season seat second secret section security seed seek segment select sell seminar senior sense sentence
    series service session settle setup seven shadow shaft shallow share shed shell sheriff shield shift shine
    ship shiver shock shoe shoot shop short shoulder shove shrimp shrug shuffle shy sibling sick side
    siege sight sign silent silk silly silver similar simple since sing siren sister situate six size
    skate sketch ski skill skin skirt skull slab slam sleep slender slice slide slight slim slogan
    slot slow slush small smart smile smoke smooth snack snake snap sniff snow soap soccer social
    sock soda soft solar soldier solid solution solve someone song soon sorry sort soul sound soup
    source south space spare spatial spawn speak special speed spell spend sphere spice spider spike spin
    spirit split spoil sponsor spoon sport spot spray spread spring spy square squeeze squirrel stable stadium
    staff stage stairs stamp stand start state stay steak steel stem step stereo stick still sting
    stock stomach stone stool story stove strategy street strike strong struggle student stuff stumble style subject
    submit subway success such sudden suffer sugar suggest suit summer sun sunny sunset super supply supreme
    sure surface surge surprise surround survey suspect sustain swallow swamp swap swarm swear sweet swift swim
    swing switch sword symbol symptom syrup system table tackle tag tail talent talk tank tape target
    task taste tattoo taxi teach team tell ten tenant tennis tent term test text thank that
    theme then theory there they thing this thought three thrive throw thumb thunder ticket tide tiger
    tilt timber time tiny tip tired tissue title toast tobacco today toddler toe together toilet token
    tomato tomorrow tone tongue tonight tool tooth top topic topple torch tornado tortoise toss total tourist
    toward tower town toy track trade traffic tragic train transfer trap trash travel tray treat tree
    trend trial tribe trick trigger trim trip trophy trouble truck true truly trumpet trust truth try
    tube tuition tumble tuna tunnel turkey turn turtle twelve twenty twice twin twist two type typical
    ugly umbrella unable unaware uncle uncover under undo unfair unfold unhappy uniform unique unit universe unknown
    unlock until unusual unveil update upgrade uphold upon upper upset urban urge usage use used useful
    useless usual utility vacant vacuum vague valid valley valve van vanish vapor various vast vault vehicle
    velvet vendor venture venue verb verify version very vessel veteran viable vibrant vicious victory video view
    village vintage violin virtual virus visa visit visual vital vivid vocal voice void volcano volume vote
    voyage wage wagon wait walk wall walnut want warfare warm warrior wash wasp waste water wave
    way wealth weapon wear weasel weather web wedding weekend weird welcome west wet whale what wheat
    wheel when where whip whisper wide width wife wild will win window wine wing wink winner
    winter wire wisdom wise wish witness wolf woman wonder wood wool word work world worry worth
    wrap wreck wrestle wrist write wrong yard year yellow you young youth zebra zero zone zoo
    """.split(whereSeparator: \.isWhitespace).map(String.init)
}
