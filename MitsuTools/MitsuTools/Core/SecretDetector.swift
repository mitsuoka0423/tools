import Foundation

/// テキストに含まれる機密情報（API キー・トークン・秘密鍵など）の 1 か所。
struct SecretMatch: Hashable {
    /// 種類（「GitHub トークン」など）
    let label: String
    /// 隠す範囲（UTF-16 の位置）。接続文字列ならパスワードの部分だけ。
    let range: NSRange
}

/// secretlint の推奨ルール（@secretlint/secretlint-rule-preset-recommend）を Swift に移したもの。
/// 元のルール: https://github.com/secretlint/secretlint/tree/main/packages/@secretlint/core/src/builtin/rules （MIT）
///
/// 元のルールとの違い:
/// - ファイル名で絞るルール（npm の package.json・.npmrc）は、クリップボードにファイル名が無いので、常に調べる。
/// - AWS のアクセスキー ID・アカウント ID は、secretlint でも初期設定では調べないので、入れていない。
/// - GCP のサービスアカウントの JSON は、中の秘密鍵を privatekey のルールで見つけられるので、別には調べない。
/// - 本家のルールが増えたら、ここに足す。
enum SecretDetector {
    /// これより大きいテキストは調べない（2 MB で 0.1 秒ほど）。
    /// ⌘V を止めて調べる間、キー入力が待たされるので、長くかかるものは諦める。
    static let maxScanBytes = 2 * 1024 * 1024

    /// テキストを調べて、機密情報の場所を返す。重なる場所は 1 つにまとめる。
    static func scan(_ text: String) -> [SecretMatch] {
        guard !text.isEmpty, text.utf8.count <= maxScanBytes else { return [] }
        // UTF-16 で持つ NSString に一度だけ変える。Swift の String のまま検索すると、そのたびに変換が走って遅い
        let ns = NSString(string: NSMutableString(string: text))
        let source = ns as String
        var found: [SecretMatch] = []
        // まずキーワードがあるかだけを見る。無ければ正規表現を動かさない（長いテキストでも速くするため）。
        // NSString の検索は 1 MB で数 ms かかるので、UTF-8 のバイト列を memmem で探す
        let bytes = Array(text.utf8)
        var lowered: [UInt8]?
        for rule in rules {
            let haystack: [UInt8]
            if rule.keywordsIgnoreCase {
                if lowered == nil { lowered = bytes.map { $0 >= 0x41 && $0 <= 0x5A ? $0 | 0x20 : $0 } }
                haystack = lowered!
            } else {
                haystack = bytes
            }
            guard rule.keywords.contains(where: { contains(haystack, rule.keywordsIgnoreCase ? $0.lowercased() : $0) }) else { continue }
            for result in rule.regex.matches(in: source, range: NSRange(location: 0, length: ns.length)) {
                guard rule.validate?(result, ns) ?? true else { continue }
                let range = rule.maskGroup.map { result.range(withName: $0) } ?? result.range
                guard range.location != NSNotFound, range.length > 0 else { continue }
                found.append(SecretMatch(label: rule.label, range: range))
            }
        }
        // 前から順に、前の場所と重なるものは捨てる（同じ位置なら長いほうを残す）
        found.sort { $0.range.location != $1.range.location ? $0.range.location < $1.range.location : $0.range.length > $1.range.length }
        var result: [SecretMatch] = []
        for match in found {
            if let last = result.last, NSMaxRange(last.range) > match.range.location { continue }
            result.append(match)
        }
        return result
    }

    /// 機密情報の部分だけを伏せ字にしたテキスト。
    static func masked(_ text: String, matches: [SecretMatch]) -> String {
        guard !matches.isEmpty else { return text }
        let ns = NSMutableString(string: text)
        // 後ろから置き換えると、前の位置がずれない
        for match in matches.sorted(by: { $0.range.location > $1.range.location }) {
            ns.replaceCharacters(in: match.range, with: maskPiece(ns.substring(with: match.range)))
        }
        return ns as String
    }

    private static func contains(_ haystack: [UInt8], _ needle: String) -> Bool {
        let n = Array(needle.utf8)
        return haystack.withUnsafeBytes { h in
            n.withUnsafeBytes { k in memmem(h.baseAddress, h.count, k.baseAddress, k.count) != nil }
        }
    }

    /// 1 か所の伏せ字。長い 1 行の値は、どれか分かるように先頭と末尾の 4 文字だけ残す。
    /// 前後の空白・改行は残す（秘密鍵の本文を伏せても、END の行が前の行につながらないように）。
    private static func maskPiece(_ piece: String) -> String {
        let leading = piece.prefix { $0.isWhitespace }
        let trailing = piece.reversed().prefix { $0.isWhitespace }.reversed()
        let secret = piece.trimmingCharacters(in: .whitespacesAndNewlines)
        let masked = secret.count >= 24 && !secret.contains(where: \.isNewline)
            ? String(secret.prefix(4)) + "****" + String(secret.suffix(4))
            : "****"
        return leading + masked + String(trailing)
    }

    // MARK: - ルール

    private struct Rule {
        let label: String
        let regex: NSRegularExpression
        /// これを 1 つも含まないテキストは調べない
        let keywords: [String]
        /// キーワードを大文字・小文字を区別せずに探すか
        let keywordsIgnoreCase: Bool
        /// 隠す範囲の名前付きグループ。nil ならマッチ全体。
        var maskGroup: String?
        /// 見本の値などを除くための追加の確認
        var validate: ((NSTextCheckingResult, NSString) -> Bool)?

        init(_ label: String, _ pattern: String, keywords: [String], caseInsensitive: Bool = false,
             keywordsIgnoreCase: Bool = false, mask: String? = nil, validate: ((NSTextCheckingResult, NSString) -> Bool)? = nil) {
            self.label = label
            // パターンは固定なので、作れなければ開発中に気づけるよう止める
            self.regex = try! NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : [])
            self.keywords = keywords
            self.keywordsIgnoreCase = caseInsensitive || keywordsIgnoreCase
            self.maskGroup = mask
            self.validate = validate
        }
    }

    /// JS の (?<!\p{L}) と同じ。前が文字でないこと。
    private static let start = #"(?<!\p{L})"#

    private static let rules: [Rule] = [
        // aws
        Rule("AWS シークレットアクセスキー",
             #"["']?(?:AWS|aws|Aws)?_?(?:SECRET|secret|Secret)_?(?:ACCESS|access|Access)_?(?:KEY|key|Key)["']?\s*(?::|=>|=)\s*["']?(?<secret>[A-Za-z0-9/\+=]{40})["']?\b"#,
             keywords: ["secret_access", "secretaccess"], keywordsIgnoreCase: true, mask: "secret",
             validate: { r, s in s.substring(with: r.range(withName: "secret")) != "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY" }),
        // privatekey（GCP のサービスアカウントの鍵もこれで見つかる）
        Rule("秘密鍵",
             #"-----BEGIN[ ]?(?:(?:RSA|DSA|EC|OPENSSH|PGP) )?PRIVATE KEY(?: BLOCK)?-----\n?(?<secret>[A-Za-z0-9+/=\s\\]{100,10000})\n?-----END[ ]?(?:(?:RSA|DSA|EC|OPENSSH|PGP) )?PRIVATE KEY(?: BLOCK)?-----"#,
             keywords: ["PRIVATE KEY"], mask: "secret",
             validate: { r, s in isPrivateKeyBody(s.substring(with: r.range(withName: "secret"))) }),
        // npm
        Rule("GitHub トークン", #"https?://(?<secret>.{1,256}):x-oauth-basic@github.com/"#,
             keywords: [":x-oauth-basic@github"], mask: "secret"),
        Rule("npm 認証トークン", #"_authToken=(?<secret>[^$].*)"#, keywords: ["_authToken="], mask: "secret"),
        Rule("npm アクセストークン", start + #"npm_[A-Za-z0-9_]{36}(?![A-Za-z0-9_])"#, keywords: ["npm_"]),
        // basicauth
        Rule("Basic 認証のパスワード",
             #"(?:https?|ftp|ftps)://(?<user>[-a-zA-Z0-9_]{1,256}):(?<secret>[-a-zA-Z0-9_]{1,256})@[-a-zA-Z0-9%._+~#=]{1,256}\.[a-zA-Z0-9()]{1,6}\b"#,
             keywords: ["http://", "https://", "ftp://", "ftps://"], mask: "secret",
             validate: { r, s in
                 isLikelyBasicAuth(user: s.substring(with: r.range(withName: "user")),
                                   password: s.substring(with: r.range(withName: "secret")))
             }),
        // slack
        Rule("Slack トークン",
             #"\b(?:xoxb|xoxp|xapp|xoxa|xoxo|xoxr)-(?:\d-)?(?:\d{0,39}[a-zA-Z][a-zA-Z0-9]{0,39}-){0,2}\d{2,40}-(?:[a-zA-Z0-9]{1,40}-){0,4}[a-zA-Z0-9]{6,}\b"#,
             keywords: ["xoxb-", "xoxp-", "xapp-", "xoxa-", "xoxo-", "xoxr-"]),
        Rule("Slack Incoming Webhook",
             #"https://hooks\.slack\.com/services/T[a-zA-Z0-9]{1,40}/B[a-zA-Z0-9]{1,40}/[a-zA-Z0-9]{1,40}"#,
             keywords: ["hooks.slack.com/services/"], caseInsensitive: true),
        // sendgrid（JS の \w は英数字と _ だけなので、そのように書く）
        Rule("SendGrid API キー", start + #"SG\.[A-Za-z0-9_]{1,128}\.[A-Za-z0-9_]{1,128}[-_]?[A-Za-z0-9_]{1,128}(?![A-Za-z0-9_])"#,
             keywords: ["SG."]),
        // shopify
        Rule("Shopify トークン", start + #"(?:shppa|shpca|shpat|shpss)_[a-zA-Z0-9]{32,64}(?![a-zA-Z0-9])"#,
             keywords: ["shppa_", "shpca_", "shpat_", "shpss_"]),
        // stripe
        Rule("Stripe キー", start + #"(?:sk_live|sk_test|rk_live|rk_test)_[a-zA-Z0-9]{24,99}(?![a-zA-Z0-9])"#,
             keywords: ["sk_live_", "sk_test_", "rk_live_", "rk_test_"]),
        // github
        Rule("GitHub トークン", start + #"(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9_]{36}(?![A-Za-z0-9_])"#,
             keywords: ["ghp_", "gho_", "ghu_", "ghs_", "ghr_"]),
        Rule("GitHub トークン", start + #"github_pat_[A-Za-z0-9_]{82}(?![A-Za-z0-9_])"#, keywords: ["github_pat_"]),
        Rule("GitHub トークン",
             start + #"ghs_[0-9]{1,20}_[A-Za-z0-9_-]{1,1000}\.[A-Za-z0-9_-]{1,10000}\.[A-Za-z0-9_-]{1,1000}(?![A-Za-z0-9_-])"#,
             keywords: ["ghs_"]),
        // gitlab
        Rule("GitLab トークン", start + #"glpat-[A-Za-z0-9_-]{20,128}(?![A-Za-z0-9_-])"#, keywords: ["glpat-"]),
        // grafana
        Rule("Grafana トークン", start + #"glc_[A-Za-z0-9+/]{32,400}={0,2}(?![A-Za-z0-9+/=])"#, keywords: ["glc_"]),
        Rule("Grafana トークン", start + #"glsa_[A-Za-z0-9]{32}_[A-Fa-f0-9]{8}(?![A-Fa-f0-9])"#, keywords: ["glsa_"]),
        // openai
        Rule("OpenAI API キー",
             #"sk-(?:proj|svcacct|admin)-(?:[A-Za-z0-9_-]{74}|[A-Za-z0-9_-]{58})T3BlbkFJ(?:[A-Za-z0-9_-]{74}|[A-Za-z0-9_-]{58})\b|sk-[a-zA-Z0-9]{20}T3BlbkFJ[a-zA-Z0-9]{20}"#,
             keywords: ["T3BlbkFJ"]),
        // anthropic
        Rule("Anthropic API キー", start + #"sk-ant-api0\d-[A-Za-z0-9_-]{90,128}AA(?![A-Za-z0-9_-])"#, keywords: ["sk-ant-api0"]),
        // groq
        Rule("Groq API キー", start + #"gsk_[a-zA-Z0-9]{52}(?![a-zA-Z0-9])"#, keywords: ["gsk_"]),
        // huggingface
        Rule("Hugging Face トークン", start + #"hf_[a-zA-Z]{34}(?![a-zA-Z])"#, keywords: ["hf_"]),
        // linear
        Rule("Linear API キー", start + #"lin_api_[a-zA-Z0-9_]{32,128}(?![a-zA-Z0-9_])"#, keywords: ["lin_api_"]),
        // notion
        Rule("Notion トークン", start + #"ntn_[0-9]{11}[A-Za-z0-9]{35}(?![A-Za-z0-9])"#, keywords: ["ntn_"]),
        // 1password
        Rule("1Password サービスアカウントのトークン",
             start + #"ops_(?<body>ey[A-Za-z0-9+/=]{100,1280}fQ={0,2})(?![A-Za-z0-9+/=])"#, keywords: ["ops_"],
             validate: { r, s in isBase64JSONObject(s.substring(with: r.range(withName: "body"))) }),
        // database-connection-string
        Rule("MongoDB の接続文字列",
             #"mongodb(?:\+srv)?://(?:(?<user>[^:/\s]{1,100}):(?<secret>[^@/\s]{1,200})@)?(?<host>[^/\s?]{1,100})(?:/(?<database>[^?\s]{0,100}))?(?:\?(?<options>[^\s]{0,500}))?"#,
             keywords: ["mongodb://", "mongodb+srv://"], caseInsensitive: true, mask: "secret", validate: isLikelyDatabaseCredential),
        Rule("MySQL の接続文字列",
             #"(?:jdbc:)?mysql(?:x)?://(?:(?<user>[^:/\s]{1,100}):(?<secret>[^@/\s]{1,200})@)?(?<host>[^/\s?]{1,100})(?:/(?<database>[^?\s]{0,100}))?(?:\?(?<options>[^\s]{0,500}))?"#,
             keywords: ["mysql://", "mysqlx://"], caseInsensitive: true, mask: "secret", validate: isLikelyDatabaseCredential),
        Rule("PostgreSQL の接続文字列",
             #"postgres(?:ql)?://(?:(?<user>[^:/\s]{1,100}):(?<secret>[^@/\s]{1,200})@)?(?<host>[^/\s?]{1,100})(?:/(?<database>[^?\s]{0,100}))?(?:\?(?<options>[^\s]{0,500}))?"#,
             keywords: ["postgres://", "postgresql://"], caseInsensitive: true, mask: "secret", validate: isLikelyDatabaseCredential),
        // hashicorp-vault
        Rule("HashiCorp Vault トークン", start + #"hvs\.[A-Za-z0-9_-]{90,120}(?![A-Za-z0-9_-])"#, keywords: ["hvs."]),
        Rule("HashiCorp Vault トークン", start + #"hvb\.[A-Za-z0-9_-]{138,300}(?![A-Za-z0-9_-])"#, keywords: ["hvb."]),
        Rule("HashiCorp Vault トークン", start + #"hvr\.[A-Za-z0-9_-]{90,120}(?![A-Za-z0-9_-])"#, keywords: ["hvr."]),
        // vercel
        Rule("Vercel トークン", start + #"(?:vcp|vci|vca|vcr|vck)_[A-Za-z0-9]{20,60}(?![A-Za-z0-9])"#,
             keywords: ["vcp_", "vci_", "vca_", "vcr_", "vck_"]),
        // databricks
        Rule("Databricks トークン", start + #"dapi[A-Fa-f0-9]{32}(?:-[0-9])?(?![A-Fa-f0-9])"#, keywords: ["dapi"]),
        // docker
        Rule("Docker Hub トークン", start + #"dckr_pat_[a-zA-Z0-9_-]{27}(?![a-zA-Z0-9_-])"#, keywords: ["dckr_pat_"]),
        // figma
        Rule("Figma トークン", start + #"figd_[A-Za-z0-9_-]{40,200}(?![A-Za-z0-9_-])"#, keywords: ["figd_"]),
        // cloudflare
        Rule("Cloudflare トークン", start + #"(?:cfk|cfut|cfat)_[A-Za-z0-9]{40}[0-9a-f]{8}(?![A-Za-z0-9])"#,
             keywords: ["cfk_", "cfut_", "cfat_"]),
        // tailscale
        Rule("Tailscale キー", start + #"tskey-[a-z]{2,20}-[0-9A-Za-z_]{8,40}-[0-9A-Za-z_]{16,60}(?![0-9A-Za-z_])"#,
             keywords: ["tskey-"]),
    ]

    // MARK: - 見本の値を除く確認（secretlint と同じ基準）

    /// 秘密鍵の本文が、"..." などの見本ではなく本物らしいか。
    private static func isPrivateKeyBody(_ raw: String) -> Bool {
        let body = raw.replacingOccurrences(of: #"\s|\\n"#, with: "", options: .regularExpression)
        guard body.count >= 100,
              body.range(of: #"^[A-Za-z0-9+/]+=*$"#, options: .regularExpression) != nil else { return false }
        // ASN.1 の鍵は "MI"、OpenSSH の鍵は "openssh-key-v1" を Base64 にしたもので始まる
        return body.hasPrefix("MI") || body.hasPrefix("b3BlbnNzaC1rZXktdjE")
    }

    private static func isBase64JSONObject(_ base64: String) -> Bool {
        var s = base64.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        guard let data = Data(base64Encoded: s),
              let object = try? JSONSerialization.jsonObject(with: data) else { return false }
        return object is [String: Any]
    }

    /// ${VAR} や {{var}} のような、値ではなく変数を書いたもの
    private static func isVariableLike(_ s: String, extra: Bool) -> Bool {
        var patterns = [#"\$\{[^}]{1,50}\}"#, #"\{\{[^}]{1,50}\}\}"#, #"\{[^}]{1,50}\}"#, #"%[A-Z_]{1,30}%"#, #"\$[A-Z_]{1,30}"#]
        if extra { patterns.append(#"\$\([^)]{1,50}\)"#) }
        return patterns.contains { s.range(of: $0, options: .regularExpression) != nil }
    }

    private static func isRepeatedCharacter(_ s: String) -> Bool {
        s.range(of: #"^(.)\1{3,}$"#, options: .regularExpression) != nil
    }

    private static let basicAuthIgnored = [
        "localhost", "127.0.0.1", "password", "mypassword", "myusername",
        "{password}", "${password}", "{{password}}", "{username}", "${username}", "{{username}}",
        "YOUR_PASSWORD", "YOUR_USERNAME", "REPLACE_WITH_PASSWORD", "REPLACE_WITH_USERNAME",
    ].map { $0.lowercased() }

    private static func isLikelyBasicAuth(user: String, password: String) -> Bool {
        let u = user.lowercased(), p = password.lowercased()
        guard user.count >= 2, !isVariableLike(user, extra: false),
              !basicAuthIgnored.contains(where: { u.contains($0) }) else { return false }
        guard password.count >= 4, !isVariableLike(password, extra: false),
              !basicAuthIgnored.contains(where: { p.contains($0) }), !isRepeatedCharacter(password) else { return false }
        return true
    }

    private static let databaseIgnored = [
        "localhost", "127.0.0.1", "example.com", "example.org", "test.com", "password", "username", "secret",
        "mypassword", "myusername", "root", "admin", "user", "pass",
        "{password}", "${password}", "{{password}}", "{username}", "${username}", "{{username}}",
        "YOUR_PASSWORD", "YOUR_USERNAME", "REPLACE_WITH_PASSWORD",
    ].map { $0.lowercased() }

    private static func isLikelyDatabaseCredential(_ r: NSTextCheckingResult, _ s: NSString) -> Bool {
        let userRange = r.range(withName: "user"), passwordRange = r.range(withName: "secret")
        guard userRange.location != NSNotFound, passwordRange.location != NSNotFound else { return false }
        let user = s.substring(with: userRange), password = s.substring(with: passwordRange)
        guard !user.isEmpty, !password.isEmpty, user != password, password.count >= 4,
              !isVariableLike(password, extra: true),
              !databaseIgnored.contains(password.lowercased()), // 一致したときだけ除く（含むだけなら除かない）
              !isRepeatedCharacter(password) else { return false }
        return true
    }
}
