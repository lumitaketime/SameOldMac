import AppKit
import InkbackCore

/// 設定 → 翻頁：試翻
extension ReaderView {
    /// 打開示範書，停在第一個完整的雙頁
    public func openDemo() {
        capturesKeys = false
        zoomEnabled = false
        let demo = DemoBook()
        open(images: demo, book: PageBook.book(title: "論語", author: "", outline: [], rightToLeft: false), firstPageAlone: true,
             position: BookPosition(spine: 0, offset: min(3, demo.pageCount - 1), fraction: 0))
    }

    /// 書頁（雙頁合起來）在畫面上的位置
    public var pagesFrame: CGRect { geometry.pageRects.reduce(CGRect.null) { $0.union($1) } }
}
