# CMUdict 离线美音词典

- 来源：[CMU Sphinx / CMUdict](https://github.com/cmusphinx/cmudict)。
- 固定提交：[74790861f652b15e4ac49015a90074ad62a27690](https://github.com/cmusphinx/cmudict/commit/74790861f652b15e4ac49015a90074ad62a27690)，提交日期 2025-10-24。
- 原始文件：`cmudict.dict`，未修改，3,618,488 bytes。
- SHA-256：`81917843c7f44ce2b094ac63873c2c7a4cf802040792c455ba3ca406891c3d22`。
- 许可：附带 `LICENSE-CMUdict.txt`，保留原始版权声明、再分发条件与免责声明。

运行时只访问随包文件。原始数据为美式英语 ARPAbet 音素与元音重音；应用按固定音素映射生成宽式 IPA，使用合法英语音节起首划分放置重音，不推断英音，不生成词典中不存在的词。多读音去重后最多显示三个。优先使用 macOS 当前已启用词典的原始发音字段；本文件用于系统词典缺词或返回其他词条时的后备。

macOS Dictionary Services 的公开 `DCSCopyTextDefinition` 会返回当前启用词典中的首个匹配词条，因此应用核对词头和音标／拼音字段，避免将英文 `run` 查询得到的中文“瞤 rún”等同音检索结果当成英文发音。中文不使用无上下文的机械汉字转写；仅显示查得词条中的拼音。

参考：[Apple Dictionary Services](https://developer.apple.com/documentation/coreservices/dictionary_services)、[DCSCopyTextDefinition](https://developer.apple.com/documentation/coreservices/1446842-dcscopytextdefinition)。

## 新手拼读

`supplement.dict` 是独立维护的补充美音词表，仅在 CMUdict 缺少完整词头时查询。首批补充 [anti-gravity](https://dictionary.cambridge.org/pronunciation/english/anti-gravity) 和 [antigravity](https://www.oxfordlearnersdictionaries.com/definition/american_english/antigravity)，采用 anti 读作 /ænti/ 的常见变体。系统原有音标优先保留。

美音拼读和中文近似音来自同一组本地音素。英文按发音重拼，多音节词的大写部分表示主重音。中文谐音仅供记忆，无法准确表示所有英语音素。慢读使用系统美音朗读原词，遇到多音词时系统语音可能选用其他读法。
