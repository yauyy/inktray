import Foundation

/// Approximate respelling of one CMUdict reading. Never used as speech input.
struct EnglishReadingGuide: Equatable, Sendable {
    private(set) var english = ""
    private(set) var chinese = ""
    private var followsShortVowel = false

    private static let spellings = [
        "AA":"ah", "AE":"a", "AH":"uh", "AO":"aw", "AW":"ow", "AY":"eye", "EH":"eh", "ER":"er",
        "EY":"ay", "IH":"i", "IY":"ee", "OW":"oh", "OY":"oy", "UH":"oo", "UW":"oo",
        "HH":"h", "JH":"j", "DH":"th"
    ]
    private static let consonants = [
        "B":"布", "CH":"奇", "D":"德", "DH":"兹", "F":"夫", "G":"格", "HH":"赫", "JH":"吉",
        "K":"克", "L":"尔", "M":"姆", "N":"恩", "NG":"恩", "P":"普", "R":"尔", "S":"斯",
        "SH":"什", "T":"特", "TH":"斯", "V":"夫", "W":"乌", "Y":"伊", "Z":"兹", "ZH":"日"
    ]
    // Combine the last onset consonant with the vowel to avoid inserting an
    // extra Mandarin syllable for every sound (T + IY → 提, L + OW → 喽).
    private static let finals = ["AA","AE","AH","AH0","AO","AW","AY","EH","ER","EY","IH","IY","OW","OY","UH","UW","AN","ANG","EN","IN","ING"]
    private static let syllables: [String: String] = [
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
        "S":  "萨萨萨瑟索扫赛塞瑟塞西西搜索苏苏三桑森辛星",
        "SH": "沙沙沙舍硕稍晒谢舍谢希希秀水舒舒山商申欣星",
        "T":  "塔塔塔特托套泰特特忒提提透托图图坦汤滕廷听",
        "V":  "瓦瓦瓦弗沃沃外维维维维维沃沃乌乌万汪文文温",
        "W":  "哇哇哇沃沃哇歪威沃威威威沃沃乌乌万汪文温温",
        "Y":  "呀呀呀耶哟瑶耶耶耶耶伊伊哟哟优优烟央言因英",
        "Z":  "扎扎扎泽佐早再泽泽贼兹兹奏佐祖祖赞藏怎津京"
    ]

    mutating func append(onset: ArraySlice<String>, vowel: String, coda: ArraySlice<String>, stressed: Bool) {
        let base = String(vowel.dropLast())
        func spell(_ sound: String) -> String { Self.spellings[sound] ?? sound.lowercased() }
        let nucleus = base == "AY" && !onset.isEmpty ? "y" : spell(base)
        // Close stressed short vowels in the English spelling (GRAV·uh, HAP·ee).
        // Mandarin can instead join that consonant to the next vowel (哈·皮).
        var start = onset.map(spell).joined()
        if followsShortVowel, vowel.hasSuffix("0"), onset.count == 1, let sound = onset.first, !["W", "Y", "HH"].contains(sound) {
            english += start.uppercased()
            start = ""
        }
        followsShortVowel = coda.isEmpty && ["AE1", "EH1", "IH1", "AH1", "UH1"].contains(vowel)
        let spelling = start + nucleus + coda.map(spell).joined()
        if !english.isEmpty { english += "·"; chinese += "·" }
        english += stressed ? spelling.uppercased() : spelling

        var final = vowel == "AH0" ? vowel : base
        var tail = coda
        switch (base, tail.first) {
        case ("AE", "N"), ("AA", "N"): final = "AN"
        case ("AE", "NG"), ("AA", "NG"): final = "ANG"
        case ("AH", "N"), ("EH", "N"): final = "EN"
        case ("IH", "N"), ("IY", "N"): final = "IN"
        case ("IH", "NG"), ("IY", "NG"): final = "ING"
        default: break
        }
        if final != base && final != "AH0" { tail = tail.dropFirst() }
        let initial: String
        switch onset.last {
        case "TH": initial = "S"
        case "DH": initial = "Z"
        case "ZH": initial = "JH"
        case "NG": initial = "N"
        default: initial = onset.last ?? ""
        }
        guard let row = Self.syllables[initial], let column = Self.finals.firstIndex(of: final), column < row.count else { return }
        for sound in onset.dropLast() { chinese += Self.consonants[sound] ?? "" }
        chinese.append(row[row.index(row.startIndex, offsetBy: column)])
        for sound in tail { chinese += Self.consonants[sound] ?? "" }
    }
}
