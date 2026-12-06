import SwiftUI

struct GeneralSettingsView: View {
    @State private var model = AppModel.shared
    private let permission = AccessibilityPermission.shared
    private let diskAccess = FullDiskAccessPermission.shared
    private let config = ConfigFile.shared
    private let privacy = PrivacySettings.shared

    var body: some View {
        Form {
            Section {
                Toggle("ログイン時に開く", isOn: $model.launchesAtLogin)
                Toggle(isOn: $model.showsMenuBarIcon) {
                    Text("メニューバーに表示")
                    Text("オフにしても、アプリをもう一度開けば設定が開きます。")
                }
            }

            Section("権限") {
                LabeledContent {
                    if permission.isTrusted {
                        Label("許可済み", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    } else {
                        // macOS の確認ダイアログを出す。ダイアログから「システム設定を開く」へ進める。
                        Button("許可する…") { permission.request() }
                    }
                } label: {
                    Text("アクセシビリティ")
                    Text("ウィンドウの移動、自動コピー、選んだ履歴の自動貼り付けに必要です。")
                }
                if !permission.isTrusted {
                    // 確認ダイアログは、一度出したアプリには出ないことがある。そのときの入口。
                    LabeledContent {
                        Button("システム設定を開く") { permission.openSystemSettings() }
                            .buttonStyle(.link)
                    } label: {
                        Text("ダイアログが出ないとき")
                        Text("一覧で MitsuTools がオンなのに許可されない場合は、「−」で消してから許可し直してください。")
                    }
                }
                LabeledContent {
                    if diskAccess.isGranted {
                        Label("許可済み", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    } else {
                        // フルディスクアクセスは、アプリから確認ダイアログを出せない。設定を開いてもらう。
                        Button("システム設定を開く") { diskAccess.openSystemSettings() }
                    }
                } label: {
                    Text("フルディスクアクセス")
                    Text("「通知（試験中）」だけが使います。Notification Center に保存された通知を読むのに必要です。")
                }
                if !diskAccess.isGranted {
                    // 一覧にアプリが出てこないことがあるので、そのときの入口（ドラッグで追加してもらう）
                    LabeledContent {
                        Button("アプリを Finder で表示") { diskAccess.revealSelfInFinder() }
                            .buttonStyle(.link)
                    } label: {
                        Text("一覧に MitsuTools がないとき")
                        Text("Finder で選択されたアプリを一覧へドラッグして追加してください。")
                    }
                }
            }

            Section {
                LabeledContent {
                    Button("Finder で表示") { config.revealInFinder() }
                } label: {
                    Text(config.displayPath).textSelection(.enabled)
                    Text("dotfiles で管理する場合は、このファイルをリンクしてください。編集して保存すると、すぐ反映されます。")
                }
                if let error = config.lastError {
                    Label("読み込めませんでした（\(error)）", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            } header: {
                Text("設定ファイル")
            }

            Section {
                AppListEditor(title: "機密情報を扱うアプリ",
                              subtitle: "クリップボード履歴に記録せず、自動コピーもしません",
                              bundleIDs: Binding(get: { privacy.sensitiveBundleIDs }, set: { privacy.sensitiveBundleIDs = $0 }))
                Toggle(isOn: Binding(get: { privacy.confirmSecretPaste }, set: { privacy.confirmSecretPaste = $0 })) {
                    Text("機密情報を貼り付ける前に確認する")
                    Text("API キーや秘密鍵など（secretlint の推奨ルールで見つかるもの）を含むテキストを貼るとき、そのまま貼るか・マスクして貼るか・貼らないかを選びます。クリップボード履歴か自動コピーがオンのときに働きます。")
                }
            } header: {
                Text("プライバシー")
            }

            Section("機能") {
                ForEach(model.modules, id: \.id) { module in
                    Toggle(isOn: Binding(
                        get: { model.isEnabled(module) },
                        set: { model.setEnabled($0, for: module) }
                    )) {
                        Label(module.displayName, systemImage: module.systemImage)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
    }
}

struct UpdateSettingsView: View {
    @State private var updater = Updater.shared

    var body: some View {
        Form {
            Section {
                Toggle("アップデートを自動で確認", isOn: $updater.automaticallyChecks)
                Toggle("アップデートを自動でダウンロード", isOn: $updater.automaticallyDownloads)
                    .disabled(!updater.automaticallyChecks)
            }
            Section {
                LabeledContent {
                    Button("今すぐ確認") { updater.checkForUpdates() }
                        .disabled(!updater.canCheckForUpdates)
                } label: {
                    Text("MitsuTools \(Bundle.main.shortVersion)（\(Bundle.main.buildNumber)）")
                    if !Updater.isEnabled {
                        Text("開発用ビルドでは、アップデートを確認しません。")
                    } else if let date = updater.lastCheckDate {
                        Text("最終確認：\(date.formatted(date: .abbreviated, time: .shortened))")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
    }
}

extension Bundle {
    var shortVersion: String { object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "-" }
    var buildNumber: String { object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "-" }
}
