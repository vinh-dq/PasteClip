import Foundation

/// The short labels of apps and web pages (buttons, menus, settings) in the languages most often
/// read here. On its own, without the screen around it, a word like "On", "Billing" or
/// "お気に入り" leaves a translation service guessing: Apple's made "On" the preposition and "Save"
/// a legal term. So a label that is exactly one of these gets the word apps use for it.
public enum InterfaceTerms {
    /// `text` in `target` when all of it is a known label, else nil. A closing colon or ellipsis,
    /// and capitals throughout, carry over.
    public static func translation(of text: String, to target: String) -> String? {
        var label = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var ending = ""
        while let last = label.last, ":：…".contains(last) || label.hasSuffix("...") {
            let mark = label.hasSuffix("...") ? "..." : String(last)
            ending = mark + ending
            label = String(label.dropLast(mark.count)).trimmingCharacters(in: .whitespaces)
        }
        guard let column = columns[Translator.base(of: target)], target != "zh-Hant",
              let row = index[key(label)] else { return nil }
        let found = rows[row][column]
        guard !found.isEmpty, key(found) != key(label) else { return nil }
        let shouting = label.count > 3 && label == label.uppercased() && label != label.lowercased()
        return (shouting ? found.uppercased() : found) + ending
    }

    /// The language of a label, when it's one of these in only one of them. A word or two is too
    /// short to tell otherwise.
    public static func language(of text: String) -> String? {
        let label = key(text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ":：…."))))
        guard let row = index[label] else { return nil }
        let found = columns.filter { key(rows[row][$0.value]) == label }.map(\.key)
        return found.count == 1 ? found[0] : nil
    }

    private static let columns = ["en": 0, "vi": 1, "ja": 2]

    private static func key(_ text: String) -> String {
        text.lowercased().precomposedStringWithCanonicalMapping.replacingOccurrences(of: "’", with: "'")
    }

    /// Each label's row, the first one it's in when it's in several.
    private static let index: [String: Int] = {
        var index: [String: Int] = [:]
        for (i, row) in rows.enumerated() {
            for word in row where !word.isEmpty && index[key(word)] == nil { index[key(word)] = i }
        }
        return index
    }()

    /// English, Vietnamese, Japanese.
    private static let rows: [[String]] = """
        On|Bật|オン
        Off|Tắt|オフ
        Enabled|Đã bật|有効
        Disabled|Đã tắt|無効
        Enable|Bật|有効にする
        Disable|Tắt|無効にする
        Yes|Có|はい
        No|Không|いいえ
        Save|Lưu|保存
        Save|Lưu|保存する
        Save as|Lưu thành|名前を付けて保存
        Save changes|Lưu thay đổi|変更を保存
        Cancel|Hủy|キャンセル
        Close|Đóng|閉じる
        Open|Mở|開く
        Done|Xong|完了
        Apply|Áp dụng|適用
        Submit|Gửi|送信
        Send|Gửi|送信する
        Confirm|Xác nhận|確認
        Continue|Tiếp tục|続ける
        Next|Tiếp|次へ
        Back|Quay lại|戻る
        Previous|Trước|前へ
        Skip|Bỏ qua|スキップ
        Retry|Thử lại|再試行
        Try again|Thử lại|もう一度試す
        Reset|Đặt lại|リセット
        Refresh|Làm mới|更新
        Reload|Tải lại|再読み込み
        Update|Cập nhật|アップデート
        Edit|Sửa|編集
        Delete|Xóa|削除
        Delete|Xóa|削除する
        Remove|Gỡ bỏ|取り除く
        Add|Thêm|追加
        Create|Tạo|作成
        New|Mới|新規
        Copy|Sao chép|コピー
        Paste|Dán|ペースト
        Cut|Cắt|カット
        Undo|Hoàn tác|元に戻す
        Redo|Làm lại|やり直す
        Select all|Chọn tất cả|すべて選択
        Clear|Xóa hết|クリア
        Search|Tìm kiếm|検索
        Filter|Lọc|フィルター
        Sort|Sắp xếp|並べ替え
        Sort by|Sắp xếp theo|並び順
        View|Xem|表示
        View all|Xem tất cả|すべて見る
        See more|Xem thêm|もっと見る
        Show more|Hiện thêm|さらに表示
        Show less|Thu gọn|折りたたむ
        Learn more|Tìm hiểu thêm|詳しくはこちら
        Details|Chi tiết|詳細
        Preview|Xem trước|プレビュー
        Download|Tải xuống|ダウンロード
        Upload|Tải lên|アップロード
        Install|Cài đặt|インストール
        Import|Nhập|インポート
        Export|Xuất|エクスポート
        Share|Chia sẻ|共有
        Print|In|印刷
        Sign in|Đăng nhập|サインイン
        Log in|Đăng nhập|ログイン
        Login|Đăng nhập|ログイン
        Sign up|Đăng ký|新規登録
        Register|Đăng ký|登録
        Sign out|Đăng xuất|サインアウト
        Log out|Đăng xuất|ログアウト
        Logout|Đăng xuất|ログアウト
        Forgot password?|Quên mật khẩu?|パスワードをお忘れですか？
        Password|Mật khẩu|パスワード
        Username|Tên đăng nhập|ユーザー名
        Email|Email|メールアドレス
        Home|Trang chủ|ホーム
        Dashboard|Bảng điều khiển|ダッシュボード
        Menu|Menu|メニュー
        Settings|Cài đặt|設定
        Preferences|Tùy chọn|環境設定
        Options|Tùy chọn|オプション
        General|Chung|一般
        Appearance|Giao diện|外観
        Language|Ngôn ngữ|言語
        Notifications|Thông báo|通知
        Privacy|Quyền riêng tư|プライバシー
        Security|Bảo mật|セキュリティ
        Privacy & Security|Quyền riêng tư & Bảo mật|プライバシーとセキュリティ
        Account|Tài khoản|アカウント
        Accounts|Tài khoản|アカウント
        My account|Tài khoản của tôi|マイアカウント
        Profile|Hồ sơ|プロフィール
        My page|Trang cá nhân|マイページ
        Users|Người dùng|ユーザー
        Billing|Thanh toán|お支払い
        Payment|Thanh toán|支払い
        Payment method|Phương thức thanh toán|お支払い方法
        Subscription|Gói đăng ký|サブスクリプション
        Pricing|Bảng giá|料金プラン
        Help|Trợ giúp|ヘルプ
        Support|Hỗ trợ|サポート
        FAQ|Câu hỏi thường gặp|よくある質問
        Contact|Liên hệ|お問い合わせ
        Contact us|Liên hệ|お問い合わせ
        About|Giới thiệu|概要
        About us|Về chúng tôi|会社概要
        Terms of service|Điều khoản dịch vụ|利用規約
        Privacy policy|Chính sách quyền riêng tư|プライバシーポリシー
        Advanced|Nâng cao|詳細設定
        Default|Mặc định|デフォルト
        Automatic|Tự động|自動
        Shortcuts|Phím tắt|ショートカット
        File|Tệp|ファイル
        Files|Tệp|ファイル
        Folder|Thư mục|フォルダ
        Window|Cửa sổ|ウインドウ
        Tools|Công cụ|ツール
        History|Lịch sử|履歴
        Favorites|Yêu thích|お気に入り
        Add to favorites|Thêm vào yêu thích|お気に入りに追加
        Cart|Giỏ hàng|カート
        Add to cart|Thêm vào giỏ hàng|カートに入れる
        Add to cart|Thêm vào giỏ hàng|カートに追加
        Checkout|Thanh toán|レジに進む
        Buy now|Mua ngay|今すぐ購入
        Order|Đơn hàng|注文
        Orders|Đơn hàng|ご注文
        Order history|Lịch sử đơn hàng|注文履歴
        Shipping|Vận chuyển|配送
        Shipping fee|Phí vận chuyển|送料
        Free shipping|Miễn phí vận chuyển|送料無料
        Price|Giá|価格
        Quantity|Số lượng|数量
        Subtotal|Tạm tính|小計
        Total|Tổng cộng|合計
        Tax included|Đã gồm thuế|税込
        Tax excluded|Chưa gồm thuế|税抜
        Discount|Giảm giá|割引
        Coupon|Mã giảm giá|クーポン
        In stock|Còn hàng|在庫あり
        Sold out|Hết hàng|売り切れ
        Out of stock|Hết hàng|在庫切れ
        Product number|Mã sản phẩm|商品番号
        Product name|Tên sản phẩm|商品名
        Best before|Hạn sử dụng|賞味期限
        Expiry date|Hạn sử dụng|消費期限
        Reviews|Đánh giá|レビュー
        Category|Danh mục|カテゴリー
        Categories|Danh mục|カテゴリ
        Name|Tên|名前
        Full name|Họ và tên|氏名
        Address|Địa chỉ|住所
        Phone number|Số điện thoại|電話番号
        Date|Ngày|日付
        Time|Thời gian|時間
        Status|Trạng thái|ステータス
        Status|Trạng thái|状態
        Type|Loại|種類
        Description|Mô tả|説明
        Title|Tiêu đề|タイトル
        Notes|Ghi chú|備考
        Comment|Bình luận|コメント
        Reply|Trả lời|返信
        Assignee|Người phụ trách|担当者
        Priority|Độ ưu tiên|優先度
        Due date|Hạn chót|期限
        Deadline|Hạn chót|締め切り
        To do|Cần làm|未着手
        In progress|Đang làm|進行中
        In progress|Đang xử lý|対応中
        In review|Đang review|レビュー中
        Completed|Đã hoàn thành|完了済み
        Pending|Đang chờ|保留
        Success|Thành công|成功
        Failed|Thất bại|失敗
        Error|Lỗi|エラー
        Warning|Cảnh báo|警告
        Loading|Đang tải|読み込み中
        Required|Bắt buộc|必須
        Optional|Không bắt buộc|任意
        Today|Hôm nay|今日
        Yesterday|Hôm qua|昨日
        Tomorrow|Ngày mai|明日
        """.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces).components(separatedBy: "|") }.filter { $0.count == 3 }
}
