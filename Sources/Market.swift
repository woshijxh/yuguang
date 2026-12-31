import AppKit

// MARK: - 行情解析

struct Quote {
    var price: Double
    var prevClose: Double
    var changePct: Double
    var high: Double
    var low: Double
    var bids: [(price: Double, vol: Double)] = []   // 买一..买五（A股有，港美为空）
    var asks: [(price: Double, vol: Double)] = []   // 卖一..卖五
    // 以下为扩展字段（接口没给的行情保持 0/nil，模板里显示「—」）
    var open: Double = 0                            // 今开
    var volume: Double = 0                          // 成交量：A股=手，港美股=股
    var amount: Double = 0                          // 成交额（元/港元/美元）
    var turnoverPct: Double?                        // 换手率 %（A股、美股有，港股无）
    var amplitudePct: Double?                       // 振幅 %
    var pe: Double?                                 // 市盈率 TTM
    var pb: Double?                                 // 市净率（仅 A 股可靠）
    var marketCap: Double?                          // 总市值（亿，A股/港股）
    var floatCap: Double?                           // 流通市值（亿，A股/港股）
    var volumeRatio: Double?                        // 量比（A股）
    var limitUp: Double?                            // 涨停价（A股）
    var limitDown: Double?                          // 跌停价（A股）
    var avgPrice: Double?                           // 均价（A股）
    var volumeUnit: String = "手"                    // 成交量单位
    var isAShare: Bool = true                       // 是否 A 股（决定量纲与可用的分时接口）

    /// 盘中是否有成交量数据（缩量/停牌时为 0）
    var hasVolumeDetail: Bool { volume > 0 || amount > 0 }

    /// 与上一轮行情逐字段比较；完全相同就没必要重建状态栏 / 面板 / 浮窗视图。
    /// 含元组的 struct 无法自动合成 Equatable，这里手写一份，字段有增减时记得同步。
    func matches(_ o: Quote) -> Bool {
        guard price == o.price, prevClose == o.prevClose, changePct == o.changePct,
              high == o.high, low == o.low, open == o.open,
              volume == o.volume, amount == o.amount,
              turnoverPct == o.turnoverPct, amplitudePct == o.amplitudePct,
              pe == o.pe, pb == o.pb, marketCap == o.marketCap, floatCap == o.floatCap,
              volumeRatio == o.volumeRatio, limitUp == o.limitUp, limitDown == o.limitDown,
              avgPrice == o.avgPrice, volumeUnit == o.volumeUnit, isAShare == o.isAShare,
              bids.count == o.bids.count, asks.count == o.asks.count else { return false }
        func same(_ a: [(price: Double, vol: Double)], _ b: [(price: Double, vol: Double)]) -> Bool {
            zip(a, b).allSatisfy { $0.0.price == $0.1.price && $0.0.vol == $0.1.vol }
        }
        return same(bids, o.bids) && same(asks, o.asks)
    }
}

// MARK: - 数值格式化（AppDelegate 与状态栏模板共用）

func fmtValue(_ v: Double) -> String {
    abs(v) >= 10000 ? String(format: "%.0f", v) : String(format: "%.2f", v)
}

/// 基金净值用 4 位小数（如 2.9620），股票/指数仍 2 位
func fmtByCode(_ v: Double, code: String) -> String {
    code.hasPrefix("jj") && v < 1000 ? String(format: "%.4f", v) : fmtValue(v)
}

/// 涨跌额（带正负号）
func chgTextOf(_ q: Quote) -> String {
    String(format: "%+.2f", q.price - q.prevClose)
}

func pctTextOf(_ q: Quote) -> String {
    abs(q.changePct) < 0.005 ? "0.00%" : String(format: "%+.2f%%", q.changePct)
}

/// 成交量缩写：A股用「手」、港美股用「股」，自动万/亿
func fmtVolumeOf(_ q: Quote) -> String? {
    guard q.volume > 0 else { return nil }
    return fmtBig(q.volume) + q.volumeUnit
}

/// 成交额缩写（元 → 万/亿）
func fmtAmountOf(_ q: Quote) -> String? {
    guard q.amount > 0 else { return nil }
    return fmtBig(q.amount)
}

/// 市值（单位：亿 → 万/亿/万亿）
func fmtCapOf(_ yi: Double?) -> String? {
    guard let yi, yi > 0 else { return nil }
    return fmtBig(yi * 1e8)
}

/// 大数缩写：1234 → "1234"，12345 → "1.23万"，1.23e8 → "1.23亿"，1.23e12 → "1.23万亿"
func fmtBig(_ v: Double) -> String {
    let a = abs(v)
    if a >= 1e12 { return String(format: "%.2f万亿", v / 1e12) }
    if a >= 1e8 { return String(format: "%.2f亿", v / 1e8) }
    if a >= 1e4 { return String(format: "%.2f万", v / 1e4) }
    return v == v.rounded() ? String(format: "%.0f", v) : String(format: "%.2f", v)
}

/// 可能缺失的百分比字段（缺失 → "—"）
func fmtOptPct(_ v: Double?) -> String? {
    guard let v, v > 0 else { return nil }
    return String(format: "%.2f%%", v)
}

/// 可能缺失的估值字段
func fmtOptNum(_ v: Double?, decimals: Int = 2) -> String? {
    guard let v, v > 0 else { return nil }
    return String(format: "%.\(decimals)f", v)
}

enum Market {
    /// 腾讯接口返回 GB18030 编码文本
    static func decode(_ data: Data) -> String? {
        let gbk = CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(UInt32(CFStringEncodings.GB_18030_2000.rawValue)))
        return String(data: data, encoding: String.Encoding(rawValue: gbk))
            ?? String(data: data, encoding: .utf8)
    }

    /// 一次性批量取行情（搜索窗口的板块行情板用；最多 60 只一次）
    static func fetchQuotes(_ codes: [String], completion: @escaping ([String: Quote]) -> Void) {
        let batch = Array(codes.prefix(60))
        guard !batch.isEmpty, let url = URL(string: "https://qt.gtimg.cn/q=" + batch.joined(separator: ",")) else {
            completion([:])
            return
        }
        var req = URLRequest(url: url)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.timeoutInterval = 10
        URLSession.shared.dataTask(with: req) { data, _, error in
            if let error { NSLog("gupiao: 板块行情获取失败 %@", error.localizedDescription) }
            let parsed = data.flatMap { Market.decode($0).flatMap { Market.parse($0) } } ?? [:]
            DispatchQueue.main.async { completion(parsed) }
        }.resume()
    }

    /// 批量验证代码并返回「代码 -> 股票名称」（批量添加用）
    static func fetchQuotesWithNames(_ codes: [String], completion: @escaping ([String: String]) -> Void) {
        let batch = Array(codes.prefix(60))
        guard !batch.isEmpty, let url = URL(string: "https://qt.gtimg.cn/q=" + batch.joined(separator: ",")) else {
            completion([:])
            return
        }
        var req = URLRequest(url: url)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.timeoutInterval = 10
        URLSession.shared.dataTask(with: req) { data, _, _ in
            var names: [String: String] = [:]
            if let data, let text = Market.decode(data),
               let re = try? NSRegularExpression(pattern: #"v_([A-Za-z0-9_]+)="([^"]*)""#) {
                let parsed = Market.parse(text)
                let ns = text as NSString
                for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                    let code = ns.substring(with: m.range(at: 1))
                    guard parsed[code] != nil else { continue }
                    let f = ns.substring(with: m.range(at: 2)).components(separatedBy: "~")
                    let name = f.count > 1 ? f[1].trimmingCharacters(in: .whitespaces) : ""
                    names[code] = name.isEmpty ? code : name
                }
            }
            DispatchQueue.main.async { completion(names) }
        }.resume()
    }

    /// 解析 v_sh600519="1~贵州茅台~..." 格式；关键字段下标对 A/HK/US 通用：
    /// 1=名称 3=现价 4=昨收 5=今开 6=成交量 30=时间 31=涨跌额 32=涨跌幅 33=最高 34=最低
    /// 37=成交额 38=换手率 39=市盈率 43=振幅 44/45=流通/总市值 46=市净率(A股) 47/48=涨/跌停 49=量比 51=均价
    /// 注意：港股的 46/47 不是市净率（46 是英文名），量纲也不同（A股成交额是万元、港股是元），
    /// 所以按市场分别取字段，取不到的宁可留空，模板里显示「—」，不要展示错的数据。
    static func parse(_ text: String) -> [String: Quote] {
        var out: [String: Quote] = [:]
        guard let re = try? NSRegularExpression(pattern: #"v_([A-Za-z0-9_]+)="([^"]*)""#) else { return out }
        let ns = text as NSString
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let code = ns.substring(with: m.range(at: 1))
            let f = ns.substring(with: m.range(at: 2)).components(separatedBy: "~")
            // 场外基金（jj 前缀）字段布局与股票不同：1=名称 5=单位净值 6=累计净值 7=日涨幅% 8=日期
            if code.hasPrefix("jj") {
                guard f.count > 7, let nav = Double(f[5]), nav > 0 else { continue }
                let pct = Double(f[7]) ?? 0
                let prev = nav / (1 + pct / 100)
                var q = Quote(price: nav, prevClose: prev, changePct: pct, high: nav, low: nav)
                q.isAShare = false
                out[code] = q
                continue
            }
            guard f.count > 34, let price = Double(f[3]), price > 0 else { continue }
            let prev = Double(f[4]) ?? 0
            let pct = prev > 0 ? (price / prev - 1) * 100 : (Double(f[32]) ?? 0)
            var q = Quote(price: price, prevClose: prev, changePct: pct,
                          high: Double(f[33]) ?? 0, low: Double(f[34]) ?? 0)
            // 五档盘口：字段 9-18 买一..买五，19-28 卖一..卖五（价、量交替）
            if f.count >= 29 {
                for i in stride(from: 9, to: 19, by: 2) {
                    q.bids.append((Double(f[i]) ?? 0, Double(f[i + 1]) ?? 0))
                }
                for i in stride(from: 19, to: 29, by: 2) {
                    q.asks.append((Double(f[i]) ?? 0, Double(f[i + 1]) ?? 0))
                }
            }
            func num(_ idx: Int) -> Double? {
                guard f.count > idx, let v = Double(f[idx]), v > 0 else { return nil }
                return v
            }
            let isHK = code.hasPrefix("hk")
            let isUS = code.hasPrefix("us")
            q.isAShare = !isHK && !isUS
            q.open = num(5) ?? 0
            q.volume = num(6) ?? 0
            q.volumeUnit = q.isAShare ? "手" : "股"
            // 成交额：A股给的是万元，港美股直接是元
            if let raw = num(37) { q.amount = q.isAShare ? raw * 1e4 : raw }
            q.amplitudePct = num(43)
            q.pe = num(39)
            if q.isAShare {
                q.turnoverPct = num(38)
                q.pb = num(46)
                q.volumeRatio = num(49)
                q.avgPrice = num(51)
                q.limitUp = num(47)
                q.limitDown = num(48)
                // 指数字段里涨停/跌停给的是 -1，已被 num() 过滤
            } else if isUS {
                q.turnoverPct = num(38)     // 美股有换手率，港股该字段为 0
            }
            if q.isAShare || isHK {
                q.floatCap = num(44)
                q.marketCap = num(45) ?? num(44)
            }
            out[code] = q
        }
        return out
    }
}

// MARK: - 热门大盘 / 行业 / 概念指数（代码都实测能取到行情）

/// 搜索窗口留空时列出来的行情板：大盘指数 / 行业板块 / 概念主题 / 海外市场
enum SectorCatalog {
    struct Entry {
        let group: String
        let name: String
        let code: String
    }

    static let entries: [Entry] = [
        // 大盘指数
        Entry(group: "大盘", name: "上证指数", code: "sh000001"),
        Entry(group: "大盘", name: "深证成指", code: "sz399001"),
        Entry(group: "大盘", name: "创业板指", code: "sz399006"),
        Entry(group: "大盘", name: "沪深300", code: "sh000300"),
        Entry(group: "大盘", name: "上证50", code: "sh000016"),
        Entry(group: "大盘", name: "中证500", code: "sh000905"),
        Entry(group: "大盘", name: "中证1000", code: "sh000852"),
        Entry(group: "大盘", name: "科创50", code: "sh000688"),
        Entry(group: "大盘", name: "红利指数", code: "sh000015"),
        // 行业板块
        Entry(group: "行业", name: "白酒", code: "sz399997"),
        Entry(group: "行业", name: "医疗", code: "sz399989"),
        Entry(group: "行业", name: "电子", code: "sz399811"),
        Entry(group: "行业", name: "新能源", code: "sz399808"),
        Entry(group: "行业", name: "证券", code: "sz399975"),
        Entry(group: "行业", name: "银行", code: "sz399986"),
        Entry(group: "行业", name: "煤炭", code: "sz399998"),
        Entry(group: "行业", name: "基建工程", code: "sz399995"),
        Entry(group: "行业", name: "军工", code: "sz399967"),
        Entry(group: "行业", name: "食品饮料", code: "sz399396"),
        Entry(group: "行业", name: "环保", code: "sh000827"),
        Entry(group: "行业", name: "地产", code: "sz399393"),
        Entry(group: "行业", name: "油气", code: "sz399439"),
        Entry(group: "行业", name: "农业", code: "sz399231"),
        Entry(group: "行业", name: "餐饮", code: "sz399238"),
        Entry(group: "行业", name: "科研服务", code: "sz399243"),
        // 概念主题
        Entry(group: "概念", name: "芯片", code: "sz980017"),
        Entry(group: "概念", name: "新能源车", code: "sz399417"),
        Entry(group: "概念", name: "养老产业", code: "sz399812"),
        // 海外市场
        Entry(group: "海外", name: "道琼斯", code: "usDJI"),
        Entry(group: "海外", name: "纳斯达克", code: "usIXIC"),
        Entry(group: "海外", name: "标普500", code: "usINX"),
        Entry(group: "海外", name: "恒生指数", code: "hkHSI"),
        Entry(group: "海外", name: "恒生科技", code: "hkHSTECH"),
    ]
}

// MARK: - 板块指标（腾讯板块排行接口）

/// 板块分类。前三个来自板块排行接口（board_type=hy/hy2/gn），
/// 最后一个是「大盘 + 海外」指数，走的是普通行情接口，没有板块级别的指标。
enum BoardKind: CaseIterable {
    case industry       // 申万一级行业
    case industry2      // 申万二级行业
    case concept        // 概念题材
    case index          // 大盘指数 + 海外市场

    /// 接口的 board_type 参数（index 不走这个接口）
    var apiValue: String {
        switch self {
        case .industry: return "hy"
        case .industry2: return "hy2"
        case .concept: return "gn"
        case .index: return "index"
        }
    }

    var title: String {
        switch self {
        case .industry: return "行业"
        case .industry2: return "二级"
        case .concept: return "概念"
        case .index: return "指数"
        }
    }

    /// 是否来自板块排行接口（指数页是另一套数据）
    var isRanked: Bool { self != .index }

    var index: Int { BoardKind.allCases.firstIndex(of: self) ?? 0 }
    static func at(_ index: Int) -> BoardKind {
        BoardKind.allCases.indices.contains(index) ? BoardKind.allCases[index] : .industry
    }
}

enum CodeMatcher {
    /// 申万一级行业板块代码（pt018xxxxx）与概念/二级行业区分
    static func isIndustryCode(_ code: String) -> Bool { code.hasPrefix("pt018") }
}

/// 板块指标的一行。排行接口能带回整个板块的扩展指标，比逐个板块拉指数行情丰富得多：
/// 成交额 / 换手率 / 量比 / 涨速 / 涨跌家数 / 主力净流入（当日 · 5 日 · 20 日）/
/// 5 日 · 20 日 · 60 日 · 年初至今 · 近 52 周涨幅 / 领涨股。
struct BoardQuote {
    struct Leader {
        var code: String      // sh600792（可直接喂给个股详情/加入自选）
        var name: String
        var price: Double
        var pct: Double
    }

    var code = ""                      // pt01801950（行情接口、分时接口同样认这个代码）
    var name = ""
    var kind: BoardKind = .industry
    var price = 0.0                    // 板块点位
    var change = 0.0                   // 涨跌额
    var changePct = 0.0                // 涨跌幅 %
    var pct5 = 0.0                     // 5 日涨幅 %
    var pct20 = 0.0                    // 20 日
    var pct60 = 0.0                    // 60 日
    var pctYear = 0.0                  // 年初至今
    var pct52w = 0.0                   // 近 52 周
    var turnover = 0.0                 // 成交额（万元）
    var turnoverRate = 0.0             // 换手率 %
    var volumeRatio = 0.0              // 量比
    var speed = 0.0                    // 涨速 %
    var floatCap = 0.0                 // 流通市值（亿元）
    var totalCap = 0.0                 // 总市值（亿元）
    var upCount = 0                    // 上涨家数
    var stockCount = 0                 // 成分股数量
    var mainNetIn = 0.0                // 主力净流入（万元）
    var mainNetIn5 = 0.0               // 5 日主力净流入
    var mainNetIn20 = 0.0              // 20 日主力净流入
    var leader: Leader?

    /// 下跌家数：接口只给「上涨家数 / 成分股数量」，平盘算在剩下的里面
    var downCount: Int { max(0, stockCount - upCount) }
    /// 上涨占比（0-1），用来画多空条
    var breadth: Double { stockCount > 0 ? Double(upCount) / Double(stockCount) : 0.5 }
}

/// 个股的所属板块（个股详情窗的「所属板块」区用）。
/// 接口：stockinfo/plateNew，A 股才有数据（港美股 / 基金 / 指数返回空）。
/// id 就是板块代码（0180xxxx 行业 / 02xxxxxx 概念），加 pt 前缀即可直接当板块用。
struct StockBoardRef {
    var code = ""          // pt01801120
    var name = ""
    var tag = ""           // 「涨停28」「走势最相关」这类接口给的标注
}

enum StockBoards {
    static func fetch(code: String, completion: @escaping (_ industry: [StockBoardRef],
                                                           _ concepts: [StockBoardRef],
                                                           _ area: String?) -> Void) {
        guard let url = URL(string: "https://proxy.finance.qq.com/ifzqgtimg/appstock/app/stockinfo/plateNew?code=\(code)") else {
            completion([], [], nil); return
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        req.cachePolicy = .reloadIgnoringLocalCacheData
        URLSession.shared.dataTask(with: req) { data, _, error in
            if let error { NSLog("gupiao: 所属板块获取失败 %@", error.localizedDescription) }
            var industry: [StockBoardRef] = []
            var concepts: [StockBoardRef] = []
            var area: String?
            if let data,
               let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
               let root = obj["data"] as? [String: Any] {
                for p in (root["plate"] as? [[String: Any]] ?? []) {
                    guard let id = (p["code"] as? String) ?? (p["id"] as? String),
                          let name = p["name"] as? String, !name.isEmpty else { continue }
                    industry.append(StockBoardRef(code: "pt" + id, name: name, tag: p["level"] as? String == "2" ? "二级行业" : ""))
                }
                for c in (root["concept"] as? [[String: Any]] ?? []) {
                    guard let id = c["id"] as? String,
                          let name = c["name"] as? String, !name.isEmpty else { continue }
                    concepts.append(StockBoardRef(code: "pt" + id, name: name, tag: c["tag"] as? String ?? ""))
                }
                area = (root["area"] as? [[String: Any]])?.first?["name"] as? String
            }
            DispatchQueue.main.async { completion(industry, concepts, area) }
        }.resume()
    }
}

/// 板块的成分股（板块详情窗里的「成分股榜」用）。
/// 接口同一家：rank/hs/getBoardRankList?board_code=ptXXXX，一次带回整只股票的指标。
struct BoardConstituent {
    var code = ""          // sh600792
    var name = ""
    var price = 0.0        // 现价
    var changePct = 0.0    // 涨跌幅 %
    var turnover = 0.0     // 成交额（万元）
    var turnoverRate = 0.0 // 换手率 %
    var volumeRatio = 0.0  // 量比
    var speed = 0.0        // 涨速 %
    var amplitude = 0.0    // 振幅 %
    var floatCap = 0.0     // 流通市值（亿元）
    var totalCap = 0.0     // 总市值（亿元）
    var pe = 0.0           // 市盈率 TTM
}

enum BoardRank {
    /// 接口一次最多 200 条（再多会返回 count too large）
    static let pageSize = 200

    private static let base = "https://proxy.finance.qq.com/cgi/cgi-bin/rank/pt/getRank"

    /// 取一页板块指标（当前用于申万一级行业的市场涨跌统计）
    static func fetch(kind: BoardKind,
                      offset: Int = 0,
                      count: Int = pageSize,
                      completion: @escaping (_ boards: [BoardQuote], _ total: Int) -> Void) {
        guard kind.isRanked else { completion([], 0); return }
        var comps = URLComponents(string: base)
        comps?.queryItems = [
            URLQueryItem(name: "board_type", value: kind.apiValue),
            URLQueryItem(name: "sort_type", value: "PriceRatio"),
            URLQueryItem(name: "direct", value: "down"),
            URLQueryItem(name: "offset", value: String(max(0, offset))),
            URLQueryItem(name: "count", value: String(min(count, pageSize))),
        ]
        guard let url = comps?.url else { completion([], 0); return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        req.cachePolicy = .reloadIgnoringLocalCacheData
        URLSession.shared.dataTask(with: req) { data, _, error in
            if let error { NSLog("gupiao: 板块指标获取失败 %@", error.localizedDescription) }
            var boards: [BoardQuote] = []
            var total = 0
            if let data,
               let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
               let root = obj["data"] as? [String: Any] {
                total = root["total"] as? Int ?? 0
                for row in (root["rank_list"] as? [Any] ?? []) {
                    guard let row = row as? [String: Any], let b = parse(row, kind: kind) else { continue }
                    boards.append(b)
                }
            }
            DispatchQueue.main.async { completion(boards, total) }
        }.resume()
    }

    /// 取板块的成分股榜单。sort 用涨幅（领涨/领跌靠 direct 区分）或成交额；
    /// 量比/换手这些 sort_type 接口不认，试过会整个报错。
    static func fetchConstituents(code: String,
                                  sort: String = "PriceRatio",
                                  direct: String = "down",
                                  count: Int = 30,
                                  completion: @escaping ([BoardConstituent], _ total: Int) -> Void) {
        var comps = URLComponents(string: "https://proxy.finance.qq.com/cgi/cgi-bin/rank/hs/getBoardRankList")
        comps?.queryItems = [
            URLQueryItem(name: "board_code", value: code),
            URLQueryItem(name: "sort_type", value: sort),
            URLQueryItem(name: "direct", value: direct),
            URLQueryItem(name: "offset", value: "0"),
            URLQueryItem(name: "count", value: String(min(count, pageSize))),
        ]
        guard let url = comps?.url else { completion([], 0); return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        req.cachePolicy = .reloadIgnoringLocalCacheData
        URLSession.shared.dataTask(with: req) { data, _, error in
            if let error { NSLog("gupiao: 成分股获取失败 %@", error.localizedDescription) }
            var out: [BoardConstituent] = []
            var total = 0
            if let data,
               let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
               let root = obj["data"] as? [String: Any] {
                total = root["total"] as? Int ?? 0
                for row in (root["rank_list"] as? [Any] ?? []) {
                    guard let row = row as? [String: Any], let c = parseConstituent(row) else { continue }
                    out.append(c)
                }
            }
            DispatchQueue.main.async { completion(out, total) }
        }.resume()
    }

    private static func parseConstituent(_ row: [String: Any]) -> BoardConstituent? {
        guard let code = row["code"] as? String,
              let name = row["name"] as? String, !name.isEmpty else { return nil }
        func num(_ key: String) -> Double {
            if let s = row[key] as? String { return Double(s) ?? 0 }
            if let d = row[key] as? Double { return d }
            if let i = row[key] as? Int { return Double(i) }
            return 0
        }
        var c = BoardConstituent()
        c.code = code
        c.name = name
        c.price = num("zxj")
        c.changePct = num("zdf")
        c.turnover = num("turnover")
        c.turnoverRate = num("hsl")
        c.volumeRatio = num("lb")
        c.speed = num("speed")
        c.amplitude = num("zf")
        c.floatCap = num("ltsz")
        c.totalCap = num("zsz")
        c.pe = num("pe_ttm")
        return c
    }

    private static func parse(_ row: [String: Any], kind: BoardKind) -> BoardQuote? {
        guard let code = row["code"] as? String,
              let name = row["name"] as? String, !name.isEmpty else { return nil }
        // 接口的数字大多是字符串（"1.22"），偶尔给数值，两种都兜住
        func num(_ key: String) -> Double {
            if let s = row[key] as? String { return Double(s) ?? 0 }
            if let d = row[key] as? Double { return d }
            if let i = row[key] as? Int { return Double(i) }
            return 0
        }

        var b = BoardQuote()
        b.code = code
        b.name = name
        b.kind = kind
        b.price = num("zxj")
        b.change = num("zd")
        b.changePct = num("zdf")
        b.pct5 = num("zdf_d5")
        b.pct20 = num("zdf_d20")
        b.pct60 = num("zdf_d60")
        b.pctYear = num("zdf_y")
        b.pct52w = num("zdf_w52")
        b.turnover = num("turnover")
        b.turnoverRate = num("hsl")
        b.volumeRatio = num("lb")
        b.speed = num("speed")
        b.floatCap = num("ltsz")
        b.totalCap = num("zsz")
        b.mainNetIn = num("zljlr")
        b.mainNetIn5 = num("zljlr_d5")
        b.mainNetIn20 = num("zljlr_d20")
        // 涨跌家数："20/33" = 上涨 20 家 / 成分股 33 只
        if let range = row["zgb"] as? String {
            let parts = range.components(separatedBy: "/")
            if parts.count == 2 {
                b.upCount = Int(parts[0]) ?? 0
                b.stockCount = Int(parts[1]) ?? 0
            }
        }
        if let l = row["lzg"] as? [String: Any],
           let lcode = l["code"] as? String, let lname = l["name"] as? String, !lname.isEmpty {
            func lnum(_ key: String) -> Double {
                if let s = l[key] as? String { return Double(s) ?? 0 }
                if let d = l[key] as? Double { return d }
                return 0
            }
            b.leader = BoardQuote.Leader(code: lcode, name: lname, price: lnum("zxj"), pct: lnum("zdf"))
        }
        return b
    }

    // MARK: 数值格式化（板块详情专用，和个股那套分开，免得互相影响）

    /// 面板内容宽度（与自选页四列固有宽度一致，避免刷新时宽度跳动）
    static let panelWidth: CGFloat = 344

    /// 名称按可用宽度截短（够放就原样返回，尾字换省略号）
    static func fit(_ name: String, font: NSFont, width: CGFloat) -> String {
        guard width > 0 else { return "" }
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        if (name as NSString).size(withAttributes: attrs).width <= width { return name }
        var chars = Array(name)
        while !chars.isEmpty {
            chars.removeLast()
            let probe = String(chars) + "…"
            if (probe as NSString).size(withAttributes: attrs).width <= width { return probe }
        }
        return "…"
    }

    /// 成交额：接口给万元 → 亿/万亿
    static func fmtTurnover(_ wan: Double) -> String {
        guard wan > 0 else { return "—" }
        return fmtBig(wan * 1e4)
    }

    /// 主力净流入：接口给万元，带正负号
    static func fmtMainIn(_ wan: Double) -> String {
        let yuan = wan * 1e4
        let sign = yuan > 0 ? "+" : (yuan < 0 ? "-" : "")
        return sign + fmtBig(abs(yuan))
    }

    static func fmtPct(_ v: Double) -> String {
        String(format: "%+.2f%%", v)
    }
}

/// 把「大盘 + 海外」的普通行情包装成板块行，好让指数页复用同一套行视图
func boardFromIndex(entry: SectorCatalog.Entry, quote: Quote?) -> BoardQuote {
    var b = BoardQuote()
    b.code = entry.code
    b.name = entry.name
    b.kind = .index
    guard let q = quote else { return b }
    b.price = q.price
    b.change = q.price - q.prevClose
    b.changePct = q.changePct
    b.turnover = q.amount / 1e4            // 元 → 万元，和板块接口保持同一量纲
    b.turnoverRate = q.turnoverPct ?? 0
    b.volumeRatio = q.volumeRatio ?? 0
    b.floatCap = q.floatCap ?? 0
    b.totalCap = q.marketCap ?? 0
    b.leader = nil
    return b
}

// MARK: - 股票搜索（腾讯 smartbox 联想接口）

struct SearchResult {
    var code: String    // 完整代码 sh600519 / hk00700 / usBRK.A
    var name: String    // 中文名（直接用作别名）
    var kind: String    // 中文类型：股票/指数/ETF/LOF
}

enum StockSearch {
    /// smartbox 返回纯 ASCII（中文以 \uXXXX 转义），UTF-8 解码即可
    static func fetch(_ query: String, completion: @escaping ([SearchResult]) -> Void) {
        var comps = URLComponents(string: "https://smartbox.gtimg.cn/s3/")
        comps?.queryItems = [URLQueryItem(name: "v", value: "2"), URLQueryItem(name: "q", value: query), URLQueryItem(name: "t", value: "all")]
        guard let url = comps?.url else { completion([]); return }
        var req = URLRequest(url: url)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.timeoutInterval = 8
        URLSession.shared.dataTask(with: req) { data, _, error in
            if let error { NSLog("gupiao: 搜索失败 \(error.localizedDescription)") }
            let results = data.flatMap { parse(String(data: $0, encoding: .utf8) ?? "") } ?? []
            DispatchQueue.main.async { completion(results) }
        }.resume()
    }

    /// 添加前验证代码在行情接口真实有效（过滤外汇/权证等杂项与无效代码）
    static func verify(_ code: String, completion: @escaping (Bool) -> Void) {
        guard let url = URL(string: "https://qt.gtimg.cn/q=\(code)") else { completion(false); return }
        var req = URLRequest(url: url)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.timeoutInterval = 8
        URLSession.shared.dataTask(with: req) { data, _, _ in
            let ok = data.flatMap { Market.decode($0).flatMap { Market.parse($0)[code] } } != nil
            DispatchQueue.main.async { completion(ok) }
        }.resume()
    }

    /// 行 v_hint="us~brk.a.n~伯克希尔~bkxe~GP^..."，条目以 ^ 分隔
    static func parse(_ text: String) -> [SearchResult] {
        guard let start = text.range(of: #"v_hint=""#), let end = text.range(of: #"""#, range: start.upperBound..<text.endIndex) else { return [] }
        let body = String(text[start.upperBound..<end.lowerBound])
        var out: [SearchResult] = []
        for entry in body.split(separator: "^") {
            let f = entry.components(separatedBy: "~")
            guard f.count >= 5, ["sh", "sz", "hk", "us", "jj"].contains(f[0]), !f[1].isEmpty else { continue }
            out.append(SearchResult(code: fullCode(market: f[0], code: f[1]),
                                    name: unescape(f[2]),
                                    kind: kindName(f[4])))
        }
        return out
    }

    /// 美股代码末段可能是交易所后缀（.n/.oq/.am/.ps），行情接口不带后缀无效（如 usBRK 必须写 usBRK.A）
    static func fullCode(market: String, code: String) -> String {
        guard market == "us" else { return market + code }
        let exchanges: Set<String> = ["n", "oq", "am", "ps"]
        let parts = code.split(separator: ".")
        if parts.count > 1, let last = parts.last, exchanges.contains(String(last)) {
            return market + parts.dropLast().joined(separator: ".")
        }
        return market + code
    }    /// 响应里的中文是 \uXXXX 转义，包一层 JSON 直接反解
    static func unescape(_ s: String) -> String {
        guard let obj = (try? JSONSerialization.jsonObject(with: Data("{\"t\":\"\(s)\"}".utf8))) as? [String: String],
              let t = obj["t"] else { return s }
        return t
    }

    static func kindName(_ raw: String) -> String {
        switch raw {
        case "ZS": return "指数"
        case "ETF": return "ETF"
        case "LOF": return "LOF"
        case "KJ": return "基金"
        default: return "股票"
        }
    }
}
