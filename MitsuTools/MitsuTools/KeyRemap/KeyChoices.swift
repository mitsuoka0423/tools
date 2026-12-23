import Carbon.HIToolbox

/// キーの置き換えの設定画面で、メニューから選べるキー。
/// ⌃↑（Mission Control）のように、システムが先に使うキーは、設定画面でキーを押しても、
/// アプリに届かず、入力できない。それを、メニューから選べるようにする。
nonisolated enum KeyChoices {
    struct Group: Sendable {
        let title: String
        let keyCodes: [Int]
    }

    static let groups: [Group] = [
        Group(title: "矢印", keyCodes: [kVK_UpArrow, kVK_DownArrow, kVK_LeftArrow, kVK_RightArrow]),
        Group(title: "移動・編集", keyCodes: [
            kVK_Home, kVK_End, kVK_PageUp, kVK_PageDown,
            kVK_Return, kVK_Tab, kVK_Space, kVK_Escape, kVK_Delete, kVK_ForwardDelete,
        ]),
        Group(title: "ファンクション", keyCodes: [
            kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
            kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20,
        ]),
        // JIS キーボードの英数・かなキー（入力方式の切り替えに使う）
        Group(title: "入力方式", keyCodes: [kVK_JIS_Eisu, kVK_JIS_Kana]),
    ]
}
