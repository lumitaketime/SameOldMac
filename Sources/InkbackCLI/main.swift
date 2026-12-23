import Foundation
import InkbackCore

// inkback：Inkback 的命令列工具。
// 製書指令（ingest、run、export、eval、batch）在階段三之後加入。

let arguments = Array(CommandLine.arguments.dropFirst())
let command = arguments.first ?? ""

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}

switch command {
case "--version", "-v", "version":
    print("inkback \(InkbackCore.version)")

case "samples":
    // inkback samples <資料夾>：產生範例 EPUB
    guard arguments.count >= 2 else { fail("用法：inkback samples <資料夾>", code: 64) }
    let dir = URL(fileURLWithPath: arguments[1])
    do {
        for url in try SampleBooks.write(to: dir) { print(url.path) }
    } catch {
        fail("產生範例書失敗：\(error.localizedDescription)")
    }

case "epub-info":
    // inkback epub-info <書.epub>：顯示 EPUB 的書目、章節與目錄
    guard arguments.count >= 2 else { fail("用法：inkback epub-info <書.epub>", code: 64) }
    do {
        let book = try EPUBParser.parse(BookFiles.openSource(URL(fileURLWithPath: arguments[1])))
        print("書名：\(book.title)")
        print("作者：\(book.author.isEmpty ? "（不詳）" : book.author)")
        print("語言：\(book.language ?? "（未標示）")")
        print("翻頁方向：\(book.isRightToLeft ? "由右往左" : "由左往右")；直排：\(book.hasVerticalWriting ? "是" : "否")")
        print("封面：\(book.coverPath ?? "（沒有）")")
        print("章節：\(book.spine.count) 個")
        for (i, item) in book.spine.enumerated() {
            print(String(format: "  %3d  ", i) + item.path + (item.linear ? "" : "（非線性）"))
        }
        print("目錄：\(book.toc.count) 項")
        for e in book.toc {
            let indent = String(repeating: "  ", count: e.level + 1)
            let target = e.spineIndex.map { "第 \($0) 章" } ?? "（不在 spine 裡）"
            print("\(indent)\(e.title)　→ \(target)\(e.fragment.map { "#\($0)" } ?? "")")
        }
    } catch {
        fail("讀取失敗：\(error.localizedDescription)")
    }

case "", "--help", "-h", "help":
    print("""
    inkback \(InkbackCore.version)：Inkback 的命令列工具

    用法：
      inkback --version              顯示版本
      inkback samples <資料夾>        產生範例 EPUB（《論語》橫排、直排、插圖與長目錄）
      inkback epub-info <書.epub>    顯示 EPUB 的書目、章節與目錄
      inkback --help                 顯示這個說明

    製書指令（ingest、run、export、eval、batch）會在階段三之後加入。
    """)

default:
    fail("不認得的指令：\(arguments.joined(separator: " "))\n用 inkback --help 看用法。", code: 64)
}
