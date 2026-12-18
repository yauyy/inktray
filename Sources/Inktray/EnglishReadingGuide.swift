import Foundation

/// Approximate respelling of one CMUdict reading. Never used as speech input.
struct EnglishReadingGuide: Equatable, Sendable {
    struct Syllable: Equatable, Sendable {
        let leading: String
        let core: String
        let trailing: String
        let stressed: Bool
    }

    private(set) var english = ""
    private(set) var syllables: [Syllable] = []
    var chinese: String { syllables.map { $0.leading + $0.core + $0.trailing }.joined(separator: "·") }
    private var previousOpenVowel: String?

    private static let spellings = [
        "AA":"ah", "AE":"a", "AH":"uh", "AO":"aw", "AW":"ow", "AY":"eye", "EH":"eh", "ER":"er",
        "EY":"ay", "IH":"i", "IY":"ee", "OW":"oh", "OY":"oy", "UH":"oo", "UW":"oo",
        "HH":"h", "JH":"j", "DH":"th"
    ]
    private static let consonants = [
        "B":"布", "CH":"奇", "D":"德", "DH":"德", "F":"弗", "G":"格", "HH":"赫", "JH":"吉",
        "K":"克", "L":"尔", "M":"姆", "N":"恩", "NG":"昂", "P":"普", "R":"儿", "S":"斯",
        "SH":"什", "T":"特", "TH":"斯", "V":"夫", "W":"乌", "Y":"伊", "Z":"兹", "ZH":"日"
    ]
    // Combine the last onset consonant with the vowel to avoid inserting an
    // extra Mandarin syllable for every sound (T + IY → 提, L + OW → 喽).
    private static let finals = ["AA","AE","AH","AH0","AO","AW","AY","EH","ER","EY","IH","IY","OW","OY","UH","UW","AN","ANG","EN","IN","ING"]
    private static let rows: [String: [String: String]] = [
        "":   "阿艾阿呃奥奥爱诶尔诶伊伊欧欧乌乌安昂恩因英",
        "B":  "巴巴巴伯波包拜贝博贝比比波波布布班邦本宾冰",
        "CH": "查查查彻绰超柴切彻切奇奇抽吹楚楚禅昌陈亲清",
        "D":  "达达达德多道戴德德得迪迪豆多杜杜丹当登丁丁",
        "F":  "法法发弗佛发菲费弗费菲菲佛佛夫夫范方芬芬风",
        "G":  "嘎嘎嘎格戈高盖盖格给吉吉够郭古古甘刚根金京",
        "HH": "哈哈哈哈霍豪嗨嘿赫黑希希厚霍胡胡汉杭亨欣兴",
        "JH": "扎加加哲卓焦杰杰哲杰吉吉周追朱朱詹张真金京",
        "K":  "卡卡卡克科考凯凯克凯基基寇阔库库坎康肯金青",
        "L":  "拉拉拉勒罗劳莱莱勒雷利利喽罗鲁鲁兰朗伦林灵",
        "M":  "马马马么莫茂麦梅默梅米米某莫穆穆曼芒门民明",
        "N":  "纳纳纳呢诺闹奈内讷内尼尼诺诺努努南囊嫩宁宁",
        "P":  "帕帕帕珀坡泡派佩珀佩皮皮坡珀普普潘庞喷拼平",
        "R":  "拉拉拉若若饶莱瑞热瑞瑞瑞柔若如如兰朗仁林灵",
        "S":  "萨萨萨瑟索扫赛瑟瑟塞西西搜索苏苏三桑森辛星",
        "SH": "沙沙沙舍硕稍晒谢舍谢希希秀水舒舒山商申欣星",
        "T":  "塔塔塔特托套泰特特忒提提透托图图坦汤滕廷听",
        "V":  "瓦瓦瓦弗沃沃外维维维维维沃沃乌乌万汪文文温",
        "W":  "哇哇哇沃沃哇歪威沃威威威沃沃乌乌万汪文温温",
        "Y":  "呀呀呀耶哟瑶耶耶耶耶伊伊哟哟优优烟央言因英",
        "Z":  "扎扎扎泽佐早再泽泽贼兹兹奏佐祖祖赞藏怎津京"
    ].mapValues { Dictionary(uniqueKeysWithValues: zip(finals, $0.map(String.init))) }

    // Fuse affricated tr/dr and glides only for compatible vowel sounds.
    // Other clusters keep their leading consonants as short cues.
    private static let clusters: [String: [String: String]] = [
        "TR": ["AA":"叉", "AE":"叉", "AH":"叉", "AH0":"车", "AO":"戳", "AW":"超", "AY":"揣", "EY":"吹", "OW":"抽", "UW":"初", "AN":"船", "ANG":"窗", "EN":"尘"],
        "DR": ["AA":"扎", "AE":"扎", "AH":"扎", "AH0":"者", "AO":"卓", "AW":"招", "AY":"拽", "EY":"追", "OW":"周", "UW":"朱", "AN":"转", "ANG":"壮", "EN":"真"],
        "KW": ["AA":"夸", "AE":"夸", "AH":"夸", "AH0":"阔", "AO":"阔", "AY":"快", "EY":"奎", "IH":"奎", "IY":"奎", "AN":"宽", "ANG":"匡", "IN":"昆"],
        "GW": ["AA":"瓜", "AE":"瓜", "AH":"瓜", "AH0":"郭", "AO":"郭", "AY":"怪", "EY":"归", "IH":"归", "IY":"归", "AN":"关", "ANG":"光", "IN":"滚"],
        "TW": ["AA":"托", "AO":"托", "AH0":"托", "EY":"推", "IH":"推", "IY":"推", "AN":"团", "IN":"吞"],
        "DW": ["AA":"多", "AO":"多", "AH0":"多", "EY":"堆", "IH":"堆", "IY":"堆", "AN":"端", "IN":"顿"],
        "MY": ["UW":"谬"], "NY": ["UW":"纽"], "HHY": ["UW":"休"], "LY": ["UW":"溜"]
    ]

    mutating func append(onset: ArraySlice<String>, vowel: String, coda: ArraySlice<String>, stressed: Bool) {
        let base = String(vowel.dropLast())
        func spell(_ sound: String) -> String { Self.spellings[sound] ?? sound.lowercased() }
        let nucleus = base == "AY" && !onset.isEmpty ? "y" : spell(base)
        // Close stressed short vowels in the English spelling (GRAV·uh, HAP·ee).
        // Mandarin can instead join that consonant to the next vowel (哈·皮).
        var start = onset.map(spell).joined()
        if let previousOpenVowel, ["AE1", "EH1", "IH1", "AH1", "UH1"].contains(previousOpenVowel),
           vowel.hasSuffix("0"), onset.count == 1, let sound = onset.first, !["W", "Y", "HH"].contains(sound) {
            english += start.uppercased()
            start = ""
        }
        let spelling = start + nucleus + coda.map(spell).joined()
        if !english.isEmpty { english += "·" }
        english += stressed ? spelling.uppercased() : spelling

        // Keep the dictionary spelling and IPA intact. Apply connected sounds
        // only to the Mandarin approximation of this American pronunciation.
        let flap = previousOpenVowel?.hasSuffix("0") == false && vowel.hasSuffix("0") && onset.elementsEqual(["T"])
            && !(vowel == "AH0" && coda.first == "N")
        previousOpenVowel = coda.isEmpty ? vowel : nil
        var sounds = flap ? ["D"] : Array(onset)
        if sounds.first == "S", sounds.count > 1 {
            switch sounds[1] {
            case "P": sounds[1] = "B"
            case "T": sounds[1] = "D"
            case "K": sounds[1] = "G"
            default: break
            }
        }

        appendApproximation(sounds: sounds, vowel: vowel, coda: coda, stressed: stressed)
    }

    private mutating func appendApproximation(sounds: [String], vowel: String, coda: ArraySlice<String>, stressed: Bool) {
        let base = String(vowel.dropLast())
        var final = vowel == "AH0" ? vowel : base
        var tail = coda
        switch (base, tail.first) {
        case ("AE", "N"), ("AA", "N"): final = "AN"
        case ("AE", "NG"), ("AA", "NG"), ("AO", "NG"): final = "ANG"
        case ("AH", "N"), ("EH", "N"): final = "EN"
        case ("IH", "N"), ("IY", "N"): final = "IN"
        case ("IH", "NG"), ("IY", "NG"): final = "ING"
        default: break
        }
        if final != base && final != "AH0" { tail = tail.dropFirst() }
        let initial: String
        switch sounds.last {
        case "TH": initial = "S"
        case "DH": initial = "D"
        case "ZH": initial = "R"
        case "NG": initial = "N"
        default: initial = sounds.last ?? ""
        }
        let merged = Self.clusters[sounds.suffix(2).joined()]?[final]
        let leading = sounds.dropLast(merged == nil ? 1 : 2).compactMap { Self.consonants[$0] }.joined()
        guard var core = merged ?? Self.rows[initial]?[final] else { return }
        var trailing = ""
        if final == "AH0", tail.first == "L" {
            if initial == "P" { core = "普" }
            if initial == "B" { core = "布" }
        }
        if base == "ER", core != "尔", tail.first != "L" { trailing = "儿" }
        if base == "OY" { trailing = "伊" }
        trailing += tail.compactMap { Self.consonants[$0] }.joined()
        syllables.append(Syllable(leading: leading, core: core, trailing: trailing, stressed: stressed))
    }
}
