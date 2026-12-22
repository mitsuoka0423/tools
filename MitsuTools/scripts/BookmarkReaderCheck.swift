// BookmarkReader（Chrome 系のブックマークの読み込み）の確認。偽のデータだけを使い、本物のブックマークは読まない。
// Chrome 159 は、Google アカウントで同期するプロファイルのブックマークを、Bookmarks ではなく
// AccountBookmarks に置く（Bookmarks が無い）ことがある。その配置も確かめる。実行：scripts/check-bookmark-reader.sh
import Foundation

// 偽の Chrome データ置き場。BrowserSource は、ホームからの相対パスで場所を持つので、「..」でホームから戻って指す
let root = (ProcessInfo.processInfo.environment["BOOKMARK_TEST_DIR"] ?? NSTemporaryDirectory() + "mitsutools-bookmark-check") + "/fake"
let rel = String(repeating: "../", count: NSHomeDirectory().split(separator: "/").count) + root.dropFirst()

func tree(_ urls: [String], rootKeys: [String] = ["bookmark_bar", "other", "synced"], folder: String = "バー") -> Data {
    var roots: [String: Any] = [:]
    for (i, key) in rootKeys.enumerated() {
        let children: [[String: Any]] = i == 0 ? urls.map { ["type": "url", "name": "t-\($0)", "url": "https://\($0)/"] } : []
        roots[key] = ["type": "folder", "name": i == 0 ? folder : key, "children": children] as [String: Any]
    }
    return try! JSONSerialization.data(withJSONObject: ["roots": roots, "version": 1])
}
func setup(_ files: [String: Data], names: [String: String] = [:]) {
    try? FileManager.default.removeItem(atPath: root)
    try! FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    for (path, data) in files {
        let full = root + "/" + path
        try! FileManager.default.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: full, contents: data)
    }
    let info = names.mapValues { ["name": $0] }
    FileManager.default.createFile(atPath: root + "/Local State", contents: try! JSONSerialization.data(withJSONObject: ["profile": ["info_cache": info]]))
}
let source = BrowserSource(id: "chrome", name: "Google Chrome", bundleID: "x", format: .chromium, dataPath: rel)
func dedupe(_ items: [Bookmark]) -> [Bookmark] { var seen = Set<String>(); return items.filter { seen.insert($0.url.absoluteString).inserted } }

var failures = 0
func check(_ name: String, _ ok: Bool, _ detail: String = "") {
    if ok { print("ok   \(name)") } else { failures += 1; print("FAIL \(name) \(detail)") }
}
func read() -> [Bookmark] { (try? BookmarkReader.read(source)) ?? [] }
func groups(_ items: [Bookmark]) -> [String: Int] {
    Dictionary(grouping: items, by: { $0.folder.split(separator: "›").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? "" }).mapValues(\.count)
}
let names = ["Default": "職場", "Profile 1": "開発"]

// 報告された状況：Default（職場、メイン）は AccountBookmarks だけ。Profile 1（開発）は Bookmarks に 1 件
let many = (1...50).map { "site\($0).example" }
setup(["Default/AccountBookmarks": tree(many), "Default/EncryptedAccountBookmarks2": Data("v10xxxx".utf8),
       "Profile 1/Bookmarks": tree(["dev.example"]), "Profile 1/EncryptedBookmarks2": Data("v10xxxx".utf8)], names: names)
let a = read(); let g = groups(a)
check("Default が AccountBookmarks だけでも、メインの 50 件が読める", g["職場"] == 50, "\(g)")
check("Profile 1 の 1 件も読める（合計 51）", a.count == 51 && g["開発"] == 1, "\(a.count) \(g)")

// 従来の形（Bookmarks だけ）は、そのまま読める
setup(["Default/Bookmarks": tree(["a.example", "b.example"])])
check("従来の Bookmarks だけ（プロファイル 1 つ）→ 接頭辞なしで 2 件", read().count == 2 && read().allSatisfy { $0.folder == "バー" })

// Bookmarks と AccountBookmarks の両方：どちらも読む（同じ URL は、ストアの重複排除で 1 件になる）
setup(["Default/Bookmarks": tree(["local.example", "both.example"]), "Default/AccountBookmarks": tree(["acct.example", "both.example"])])
let b = read()
check("両方あるときは両方読む（4 件）", b.count == 4)
check("ストアの重複排除で 3 件になる", dedupe(b).count == 3)

// AccountBookmarks のルートの名前が違っても、たどる
setup(["Default/AccountBookmarks": tree(["x.example", "y.example"], rootKeys: ["account_bookmark_bar", "account_other", "account_mobile"], folder: "アカウントのバー")])
check("ルート名が違っても読める", read().count == 2, "\(read().count)")

// どちらも無いプロファイルは対象外。壊れたファイルは、そのファイルだけ飛ばす
setup(["Default/AccountBookmarks": tree(["ok.example"]), "Profile 1/Cookies": Data("x".utf8), "Profile 2/AccountBookmarks": Data("{ not json".utf8)], names: ["Default": "職場"])
let c = read()
check("ブックマークの無いプロファイルは対象外・壊れたファイルは飛ばす", c.count == 1, "\(c.count)")

// 更新日時：AccountBookmarks が変わったら、読み直しの判断に使う日時が変わる
setup(["Default/AccountBookmarks": tree(["a.example"])])
let t1 = BookmarkReader.modificationDate(source)
Thread.sleep(forTimeInterval: 1.1)
FileManager.default.createFile(atPath: root + "/Default/AccountBookmarks", contents: tree(["a.example", "b.example"]))
let t2 = BookmarkReader.modificationDate(source)
check("AccountBookmarks の更新で、更新日時が進む", t1 != nil && t2 != nil && t2! > t1!, "\(String(describing: t1)) \(String(describing: t2))")

print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
