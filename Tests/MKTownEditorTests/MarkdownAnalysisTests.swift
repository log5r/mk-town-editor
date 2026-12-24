import Foundation
import XCTest
@testable import MKTownEditor

final class MarkdownAnalysisTests: XCTestCase {
    func testAnalysisDoesNotRetainPerScalarPositionDictionaries() {
        let source = String(repeating: "日本語🙂e\u{301}\r\n", count: 1_000)
        let analysis = MarkdownAnalysis(source)
        XCTAssertFalse(Mirror(reflecting: analysis).children.contains { $0.value is MarkdownPositionMap })
        let map = MarkdownPositionMap(source)
        XCTAssertTrue(analysis.blocks.allSatisfy { map.positions(for: $0.sourceRange) != nil })
    }

    func testBasicDialectLeavesExtendedBlocksAsOrdinaryText() {
        let source = "---\ntitle: Draft\n---\n\n| A |\n| --- |\n| B |\n\nText[^a]\n\n[^a]: Footnote"
        let extended = MarkdownAnalysis(source)
        let basic = MarkdownAnalysis(source, dialect: .basic)
        XCTAssertNotNil(extended.frontMatter)
        XCTAssertFalse(extended.footnotes.entries.isEmpty)
        XCTAssertTrue(extended.blocks.contains { $0.kind == .table })
        XCTAssertNil(basic.frontMatter)
        XCTAssertTrue(basic.footnotes.entries.isEmpty)
        XCTAssertFalse(basic.blocks.contains { $0.kind == .table })
        XCTAssertTrue(basic.blocks.contains { $0.content.contains("title: Draft") })
        XCTAssertTrue(basic.blocks.contains { $0.content.contains("[^a]: Footnote") })
    }
    func testFootnotesOrderReferencesAndHideDefinitionsFromBody() {
        let source = "Text[^b] and [^a], again[^b].\n\n[^a]: Alpha\n[^b]: Beta\n    continued\n\n```\n[^code]: Hidden\n```"
        let analysis = MarkdownAnalysis(source)
        XCTAssertEqual(analysis.footnotes.entries.map(\.id), ["b", "a"])
        XCTAssertEqual(analysis.footnotes.entries.map(\.number), [1, 2])
        XCTAssertEqual(analysis.footnotes.entries[0].content, "Beta\ncontinued")
        XCTAssertFalse(analysis.blocks.contains { $0.content.contains("Alpha") || $0.content.contains("Beta") })
        XCTAssertNil(analysis.footnotes.entry(for: "code"))
        XCTAssertNil(analysis.references["^a"])
    }

    func testFootnoteDefinitionDirectlyAfterParagraphDoesNotRemainInBody() {
        let source = "Text[^a]\n[^a]: Note\nFollowing"
        let analysis = MarkdownAnalysis(source)
        XCTAssertEqual(analysis.footnotes.entries.map(\.content), ["Note"])
        XCTAssertFalse(analysis.blocks.contains { $0.content.contains("[^a]:") })
        XCTAssertTrue(analysis.blocks.contains { $0.content.contains("Following") })
    }

    func testInlineFootnotesShareNumberingWithReferences() {
        let source = "一^[直接書く **脚注**]と二[^a]、三^[ 三番目 ]。\n\n[^a]: 参照形式"
        let footnotes = MarkdownAnalysis(source).footnotes
        XCTAssertEqual(footnotes.entries.map(\.content), ["直接書く **脚注**", "参照形式", "三番目"])
        XCTAssertEqual(footnotes.entries.map(\.number), [1, 2, 3])
        XCTAssertEqual((source as NSString).substring(with: footnotes.entries[0].firstReferenceRange),
                       "^[直接書く **脚注**]")
        // 本文から除く範囲は、参照形式の定義だけにする。
        XCTAssertEqual(footnotes.definitionRanges.count, 1)
    }

    func testInlineFootnotesAreFoundInEveryTextBlockInSourceOrder() {
        let source = "# 見出し^[a]\n\n- 項目^[b]\n  - [ ] 子^[c]\n\n> 引用^[d]\n\n| 列^[e] |\n| --- |\n| 値^[f \\| g] |\n\n末尾^[h]"
        XCTAssertEqual(MarkdownAnalysis(source).footnotes.entries.map(\.content),
                       ["a", "b", "c", "d", "e", "f \\| g", "h"])
    }

    func testInlineFootnoteContentKeepsBalancedBracketsAndLiterals() {
        let cases = [
            "A^[[リンク](https://example.com/a) 参照]": "[リンク](https://example.com/a) 参照",
            "A^[配列 a[0] の説明]": "配列 a[0] の説明",
            "A^[閉じ括弧 \\] を含む]": "閉じ括弧 \\] を含む",
            "A^[コード `]` を含む]": "コード `]` を含む",
            "A^[数式 $x]$ を含む]": "数式 $x]$ を含む"
        ]
        for (source, content) in cases {
            XCTAssertEqual(MarkdownAnalysis(source).footnotes.entries.map(\.content), [content], source)
        }
    }

    func testInlineFootnoteSyntaxStaysLiteralWhereItIsNotAFootnote() {
        for source in [
            "`^[code]`", "```\n^[code]\n```", "    ^[code]", #"\^[escaped]"#, "$x^[2]$", "$$\nx^[2]\n$$",
            "A^[]", "A^[  ]", "A^[閉じない", "A^[行を\nまたぐ]", "[リンク^[a]](https://example.com)",
            "[[ノート^[a]]]", "<!-- ^[comment] -->", "<mark>強調^[a]</mark>",
            "---\ntitle: ^[a]\n---\n本文", "本文\n\n[^x]: 定義 ^[a]"
        ] {
            XCTAssertTrue(MarkdownAnalysis(source).footnotes.entries.isEmpty, source)
        }
        XCTAssertTrue(MarkdownAnalysis("A^[a]", dialect: .basic).footnotes.entries.isEmpty)
    }

    /// 描画でコード・リンク・未対応の要素になる場所の脚注に、番号だけを割り当てない。
    func testInlineFootnotesInsideHTMLAndLinksDoNotConsumeNumbers() {
        for literal in [
            "<code>^[example]</code>", "<code class=\"x\">^[example]</code>", "<CODE>^[example]</CODE>",
            "<a href=\"https://example.com\">^[example]</a>", "<script>^[example]</script>",
            "[a ^[example] b][r]", "<https://example.com/^[example]>"
        ] {
            let source = "\(literal) 本文^[real]\n\n[r]: https://example.com"
            let entries = MarkdownAnalysis(source).footnotes.entries
            XCTAssertEqual(entries.map(\.content), ["real"], literal)
            XCTAssertEqual(entries.map(\.number), [1], literal)
        }
    }

    func testLiteralHTMLTagsDoNotHideInlineFootnotes() {
        for source in ["`<code>` A^[real] `</code>`", #"\<code> A^[real]"#, "<code/> A^[real]", "<abbr> A^[real]"] {
            XCTAssertEqual(MarkdownAnalysis(source).footnotes.entries.map(\.content), ["real"], source)
        }
    }

    /// 別の段落にあるバッククォートと対にして、間の脚注を消さない。
    func testStrayBackticksInOtherParagraphsDoNotHideInlineFootnotes() {
        let source = "閉じない ` 記号\n\n本文^[a]\n\n別の ` 記号"
        XCTAssertEqual(MarkdownAnalysis(source).footnotes.entries.map(\.content), ["a"])
    }

    func testReferencesInsideInlineFootnotesAreNotCounted() {
        let source = "A^[内側 [^x] の参照]\n\n[^x]: X"
        XCTAssertEqual(MarkdownAnalysis(source).footnotes.entries.map(\.content), ["内側 [^x] の参照"])
    }

    func testYAMLFrontMatterKeepsOriginalRangeButLeavesPreviewBody() {
        let source = "---\r\ntitle: Draft\r\nnotes: 🙂\r\n---\r\n# Body\r\nText"
        let analysis = MarkdownAnalysis(source)
        XCTAssertEqual(analysis.frontMatter?.content, "title: Draft\r\nnotes: 🙂\r\n")
        XCTAssertEqual(analysis.frontMatter?.raw, "---\r\ntitle: Draft\r\nnotes: 🙂\r\n---\r\n")
        XCTAssertEqual(analysis.blocks.first(where: { $0.kind == .heading(level: 1) })?.content, "Body")
        XCTAssertFalse(analysis.blocks.contains { $0.content.contains("title: Draft") })
        XCTAssertNil(MarkdownAnalysis("---\nNo closing marker").frontMatter)
    }

    func testFootnoteSyntaxInsideFrontMatterIsNotAnActiveFootnote() {
        let source = "---\n[^hidden]: metadata\n---\nText[^hidden]"
        let analysis = MarkdownAnalysis(source)
        XCTAssertTrue(analysis.footnotes.entries.isEmpty)
        XCTAssertTrue(analysis.footnotes.definitionRanges.isEmpty)
    }

    func testGitHubCalloutKeepsQuoteStructureButRemovesMarkerFromBody() throws {
        let analysis = MarkdownAnalysis("> [!WARNING]\n> Be careful\n> - item\n\n> ordinary")
        let callout = try XCTUnwrap(analysis.blocks.first { $0.calloutKind == .warning })
        XCTAssertEqual(callout.kind, .quote)
        XCTAssertTrue(analysis.children(of: callout).contains { $0.content.contains("Be careful") })
        XCTAssertFalse(analysis.children(of: callout).contains { $0.content.contains("[!WARNING]") })
        XCTAssertEqual(analysis.blocks.filter { $0.kind == .quote }.count, 2)
        XCTAssertNil(MarkdownCalloutKind.parse("[!UNKNOWN]"))
    }

    func testEveryBlockRangePointsIntoOriginalUnicodeSource() {
        let source = "# 題🙂\r\n\r\n- 一\r\n  - 二\r\n"
        let analysis = MarkdownAnalysis(source)
        let original = source as NSString

        XCTAssertEqual(analysis.blocks.map(\.kind), [
            .heading(level: 1), .blank, .unorderedList, .unorderedList, .blank
        ])
        XCTAssertEqual(analysis.blocks.map { original.substring(with: $0.sourceRange) }, [
            "# 題🙂\r\n", "\r\n", "- 一\r\n", "  - 二\r\n", ""
        ])
        for block in analysis.blocks {
            XCTAssertNotNil(MarkdownPositionMap(source).positions(for: block.sourceRange))
        }
    }

    func testNestedListsAndQuotesExposeParentChildRelationships() {
        let analysis = MarkdownAnalysis("- parent\n  1. child\n  - sibling\n- next\n> quote\n>> nested")

        XCTAssertEqual(analysis.rootBlocks.map(\.id), [0, 3, 4])
        XCTAssertEqual(analysis.children(of: analysis.blocks[0]).map(\.id), [1, 2])
        XCTAssertEqual(analysis.children(of: analysis.blocks[4]).map(\.id), [5, 6])
        XCTAssertEqual(analysis.blocks[6].kind, .quote)
        XCTAssertEqual(analysis.children(of: analysis.blocks[6]).map(\.id), [7])
        XCTAssertEqual(analysis.blocks[1].kind, .orderedList(number: 1))
        XCTAssertEqual(analysis.blocks[1].sourceIndent, "  ")
        XCTAssertEqual(analysis.blocks[1].nestingDepth, 1)
        XCTAssertEqual(analysis.blocks[3].nestingDepth, 0)
    }

    func testLongerClosingFenceAndUnclosedFenceKeepSourceRange() {
        let source = "~~~~rust\nlet x = 1\n~~~~~\n```swift\nunfinished"
        let blocks = MarkdownAnalysis(source).blocks

        XCTAssertEqual(blocks.count, 2)
        XCTAssertEqual(blocks.map(\.codeLanguage), ["rust", "swift"])
        XCTAssertEqual(blocks[1].content, "unfinished")
        XCTAssertEqual(NSMaxRange(blocks[1].sourceRange), (source as NSString).length)
    }

    func testParagraphGroupsLinesAndClassifiesBreaks() {
        let source = "first\nsecond  \nthird\\\nfourth\n\nnext"
        let analysis = MarkdownAnalysis(source)

        XCTAssertEqual(analysis.blocks.map(\.kind), [.paragraph, .blank, .paragraph])
        XCTAssertEqual(analysis.blocks[0].lineBreaks, [.soft, .hard, .hard])
        XCTAssertEqual((source as NSString).substring(with: analysis.blocks[0].sourceRange),
                       "first\nsecond  \nthird\\\nfourth\n")
    }

    func testEvenBackslashesRemainASoftBreak() {
        let analysis = MarkdownAnalysis("escaped\\\\\nnext")

        XCTAssertEqual(analysis.blocks[0].lineBreaks, [.soft])
    }

    func testListItemCanContainMultipleParagraphsAndMixedNestedMarkers() {
        let source = "- parent\n\n  second paragraph\n  continues  \n  here\n  1. ordered child\n  - bullet child\n- next"
        let analysis = MarkdownAnalysis(source)
        let parent = analysis.blocks[0]

        XCTAssertEqual(analysis.children(of: parent).map(\.kind), [
            .blank, .paragraph, .orderedList(number: 1), .unorderedList
        ])
        XCTAssertEqual(analysis.blocks[2].content, "second paragraph\ncontinues  \nhere")
        XCTAssertEqual(analysis.blocks[2].lineBreaks, [.soft, .hard])
        XCTAssertEqual(analysis.blocks.last?.parentID, nil)
    }

    func testImmediateContinuationStaysInFirstListParagraph() {
        let source = "- parent\n  continued\n  - child"
        let analysis = MarkdownAnalysis(source)

        XCTAssertEqual(analysis.blocks.count, 2)
        XCTAssertEqual(analysis.blocks[0].content, "parent\ncontinued")
        XCTAssertEqual(analysis.blocks[0].lineBreaks, [.soft])
        XCTAssertEqual(analysis.blocks[1].parentID, analysis.blocks[0].id)
    }

    func testQuoteGroupsParagraphsNestedBlocksAndOriginalSourceRanges() {
        let source = "> first🙂\r\n> second\r\n>\r\n> - item\r\n>   - child\r\n>\r\n> ```swift\r\n> let x = 1\r\n> ```\r\n>> nested"
        let analysis = MarkdownAnalysis(source)
        let quote = analysis.rootBlocks[0]
        let children = analysis.children(of: quote)

        XCTAssertEqual(analysis.rootBlocks.map(\.kind), [.quote])
        XCTAssertEqual(children.map(\.kind), [
            .paragraph, .blank, .unorderedList, .blank, .codeBlock, .quote
        ])
        XCTAssertEqual(children[0].content, "first🙂\nsecond")
        XCTAssertEqual(children[0].lineBreaks, [.soft])
        XCTAssertEqual(analysis.children(of: children[2]).map(\.kind), [.unorderedList])
        XCTAssertEqual(children[4].codeLanguage, "swift")
        XCTAssertEqual(children[4].content, "let x = 1")
        let original = source as NSString
        XCTAssertEqual(original.substring(with: quote.sourceRange), source)
        XCTAssertEqual(original.substring(with: children[0].sourceRange), "> first🙂\r\n> second\r\n")
        XCTAssertEqual(original.substring(with: children[4].sourceRange), "> ```swift\r\n> let x = 1\r\n> ```\r\n")
        XCTAssertTrue(analysis.blocks.allSatisfy { MarkdownPositionMap(source).positions(for: $0.sourceRange) != nil })
    }

    func testLazyQuoteContinuationEndsAfterQuotedBlankLine() {
        let analysis = MarkdownAnalysis("> first\nsecond\n>\noutside")

        XCTAssertEqual(analysis.rootBlocks.map(\.kind), [.quote, .paragraph])
        XCTAssertEqual(analysis.children(of: analysis.rootBlocks[0]).map(\.kind), [.paragraph, .blank])
        XCTAssertEqual(analysis.children(of: analysis.rootBlocks[0])[0].content, "first\nsecond")
    }

    func testLazyQuoteContinuationDoesNotExtendAListOrCodeFence() {
        let list = MarkdownAnalysis("> - item\noutside")
        let code = MarkdownAnalysis("> ```\n> code\n> ```\noutside")
        let unclosedCode = MarkdownAnalysis("> ```\n> code\noutside")

        XCTAssertEqual(list.rootBlocks.map(\.kind), [.quote, .paragraph])
        XCTAssertEqual(code.rootBlocks.map(\.kind), [.quote, .paragraph])
        XCTAssertEqual(code.children(of: code.rootBlocks[0]).map(\.kind), [.codeBlock])
        XCTAssertEqual(unclosedCode.rootBlocks.map(\.kind), [.quote, .paragraph])
    }

    func testFencesKeepMarkerLengthLanguageAndLiteralContent() {
        let source = "  ~~~~swift title\n   let x = 1\n~~~\n```\n  ~~~~~ \nnext"
        let blocks = MarkdownAnalysis(source).rootBlocks

        XCTAssertEqual(blocks.map(\.kind), [.codeBlock, .paragraph])
        XCTAssertEqual(blocks[0].codeFenceMarker, "~")
        XCTAssertEqual(blocks[0].codeFenceLength, 4)
        XCTAssertEqual(blocks[0].codeLanguage, "swift")
        XCTAssertEqual(blocks[0].content, " let x = 1\n~~~\n```")
        XCTAssertEqual((source as NSString).substring(with: blocks[0].sourceRange),
                       "  ~~~~swift title\n   let x = 1\n~~~\n```\n  ~~~~~ \n")
    }

    func testIndentedCodeKeepsInteriorBlankLinesAndDoesNotInterruptParagraph() {
        let source = "    one\n\n        two\n\nplain\n    continuation\n\n\tthree"
        let blocks = MarkdownAnalysis(source).rootBlocks

        XCTAssertEqual(blocks.map(\.kind), [.codeBlock, .blank, .paragraph, .blank, .codeBlock])
        XCTAssertEqual(blocks[0].content, "one\n\n    two")
        XCTAssertEqual(blocks[0].codeFenceLength, nil)
        XCTAssertEqual(blocks[0].codeLanguage, nil)
        XCTAssertEqual(blocks[2].content, "plain\n    continuation")
        XCTAssertEqual(blocks[4].content, "three")
        XCTAssertEqual((source as NSString).substring(with: blocks[0].sourceRange), "    one\n\n        two\n")
    }

    func testFourSpaceFenceIsIndentedCodeAndBacktickInfoCannotContainBacktick() {
        let blocks = MarkdownAnalysis("    ```\n    literal\n    ```\n\n```swift`bad\ntext").rootBlocks

        XCTAssertEqual(blocks.map(\.kind), [.codeBlock, .blank, .paragraph])
        XCTAssertEqual(blocks[0].content, "```\nliteral\n```")
        XCTAssertNil(blocks[0].codeFenceLength)
        XCTAssertEqual(blocks[2].content, "```swift`bad\ntext")
    }

    func testIndentedCodeInsideQuoteDoesNotAbsorbOutsideParagraph() {
        let analysis = MarkdownAnalysis(">     code\noutside")

        XCTAssertEqual(analysis.rootBlocks.map(\.kind), [.quote, .paragraph])
        XCTAssertEqual(analysis.children(of: analysis.rootBlocks[0]).map(\.kind), [.codeBlock])
        XCTAssertEqual(analysis.children(of: analysis.rootBlocks[0])[0].content, "code")
    }

    func testIndentedCodeInsideListIsAChildRatherThanContinuationText() {
        let analysis = MarkdownAnalysis("- item\n      code\n        extra\n- next")
        let first = analysis.rootBlocks[0]
        let code = analysis.children(of: first)[0]

        XCTAssertEqual(analysis.rootBlocks.map(\.kind), [.unorderedList, .unorderedList])
        XCTAssertEqual(first.content, "item")
        XCTAssertEqual(code.kind, .codeBlock)
        XCTAssertEqual(code.content, "code\n  extra")
        XCTAssertEqual(code.nestingDepth, 1)
    }

    func testIndentedSyntaxAfterParagraphStaysInParagraph() {
        let analysis = MarkdownAnalysis("plain\n    # not a heading\n    ```\n\n    # code")

        XCTAssertEqual(analysis.rootBlocks.map(\.kind), [.paragraph, .blank, .codeBlock])
        XCTAssertEqual(analysis.rootBlocks[0].content, "plain\n    # not a heading\n    ```")
        XCTAssertEqual(analysis.rootBlocks[2].content, "# code")
    }

    func testTabIndentKeepsColumnsBeyondListCodeIndent() {
        let analysis = MarkdownAnalysis("- item\n\t\tcode")

        XCTAssertEqual(analysis.children(of: analysis.rootBlocks[0])[0].content, "  code")
    }

    func testCodeAfterQuoteIsNotConfusedWithQuoteChildParagraph() {
        let analysis = MarkdownAnalysis("> quoted\n    code")

        XCTAssertEqual(analysis.rootBlocks.map(\.kind), [.quote, .codeBlock])
        XCTAssertEqual(analysis.rootBlocks[1].content, "code")
    }

    func testSetextHeadingsCaptureMultilineSourceAndPreferParagraphOverDashRule() {
        let source = "first🙂\nsecond\n---\nnext\n===\n---"
        let blocks = MarkdownAnalysis(source).rootBlocks

        XCTAssertEqual(blocks.map(\.kind), [
            .heading(level: 2), .heading(level: 1), .horizontalRule
        ])
        XCTAssertEqual(blocks[0].content, "first🙂\nsecond")
        XCTAssertEqual(blocks[0].lineBreaks, [.soft])
        XCTAssertEqual((source as NSString).substring(with: blocks[0].sourceRange),
                       "first🙂\nsecond\n---\n")
    }

    func testATXClosingHashesAndThematicBreakSpacing() {
        let blocks = MarkdownAnalysis("  ##  title  ###  \n# no-close#\n# escaped \\###\n- - -\n *  * *\n___\n    ***").rootBlocks

        XCTAssertEqual(blocks.map(\.kind), [
            .heading(level: 2), .heading(level: 1), .heading(level: 1),
            .horizontalRule, .horizontalRule, .horizontalRule, .codeBlock
        ])
        XCTAssertEqual(blocks[0].content, "title")
        XCTAssertEqual(blocks[1].content, "no-close#")
        XCTAssertEqual(blocks[2].content, "escaped \\###")
        XCTAssertEqual(blocks[6].content, "***")
    }

    func testThematicBreakInterruptsParagraphButSetextDoesNotBecomeStandaloneHeading() {
        let blocks = MarkdownAnalysis("alpha\n* * *\n===\n\n---\n##\n####### invalid").rootBlocks

        XCTAssertEqual(blocks.map(\.kind), [
            .paragraph, .horizontalRule, .paragraph, .blank,
            .horizontalRule, .heading(level: 2), .paragraph
        ])
        XCTAssertEqual(blocks[2].content, "===")
        XCTAssertEqual(blocks[5].content, "")
    }

    func testGFMTableParsesAlignmentRowsAndOriginalRanges() {
        let source = "| Name | Score | Note |\r\n| :--- | ---: | :---: |\r\n| 🙂 | 42 | ok |\r\n| short |\r\n\r\nafter"
        let analysis = MarkdownAnalysis(source)
        let tableBlock = analysis.rootBlocks[0]
        let table = try! XCTUnwrap(tableBlock.table)

        XCTAssertEqual(analysis.rootBlocks.map(\.kind), [.table, .blank, .paragraph])
        XCTAssertEqual(table.header, ["Name", "Score", "Note"])
        XCTAssertEqual(table.alignments, [.leading, .trailing, .center])
        XCTAssertEqual(table.rows, [["🙂", "42", "ok"], ["short", "", ""]])
        XCTAssertEqual((source as NSString).substring(with: tableBlock.sourceRange),
                       "| Name | Score | Note |\r\n| :--- | ---: | :---: |\r\n| 🙂 | 42 | ok |\r\n| short |\r\n")
        XCTAssertEqual((source as NSString).substring(with: table.rowRanges[0]), "| 🙂 | 42 | ok |\r\n")
        XCTAssertTrue(MarkdownPositionMap(source).positions(for: tableBlock.sourceRange) != nil)
    }

    func testGFMTableSplitsOnlyUnescapedPipesIncludingInsideCodeSpans() {
        let source = "left|right\n---|---\n\\| escaped | `a\\|b`\n\\\\| separator | value\n`a|b` | tail"
        let table = try! XCTUnwrap(MarkdownAnalysis(source).rootBlocks[0].table)

        XCTAssertEqual(table.rows[0], ["\\| escaped", "`a\\|b`"])
        XCTAssertEqual(table.rows[1], ["\\\\", "separator"])
        XCTAssertEqual(table.rows[2], ["`a", "b`"])
    }

    func testGFMTableRequiresMatchingHeaderAndDelimiterColumns() {
        let mismatched = MarkdownAnalysis("a|b\n---|---|---")
        let setext = MarkdownAnalysis("title\n---")
        let invalidDelimiter = MarkdownAnalysis("a|b\n::---|---")
        let heading = MarkdownAnalysis("# a|b\n---|---")

        XCTAssertFalse(mismatched.blocks.contains(where: { $0.kind == .table }))
        XCTAssertFalse(setext.blocks.contains(where: { $0.kind == .table }))
        XCTAssertFalse(invalidDelimiter.blocks.contains(where: { $0.kind == .table }))
        XCTAssertFalse(heading.blocks.contains(where: { $0.kind == .table }))
    }

    func testGFMTableInsideQuoteAndListPreservesContainerRelationships() {
        let quote = MarkdownAnalysis("> a|b\n> -|-\n> 1|2")
        let list = MarkdownAnalysis("- parent\n  | a | b |\n  | - | - |\n  | 1 | 2 |\n- next")

        XCTAssertEqual(quote.children(of: quote.rootBlocks[0]).map(\.kind), [.table])
        XCTAssertEqual(quote.children(of: quote.rootBlocks[0])[0].table?.rows, [["1", "2"]])
        XCTAssertEqual(list.rootBlocks.map(\.kind), [.unorderedList, .unorderedList])
        XCTAssertEqual(list.children(of: list.rootBlocks[0]).map(\.kind), [.table])
        XCTAssertEqual(list.children(of: list.rootBlocks[0])[0].table?.rows, [["1", "2"]])
    }

    func testGFMTaskMarkersExposeStateWithoutChangingSourceRanges() {
        let source = "- [ ] 未完了🙂\n  - [x] 子\n1. [X] 完了\n- [ ]foo\n- [y] invalid"
        let blocks = MarkdownAnalysis(source).blocks

        XCTAssertEqual(blocks.map(\.task), [
            MarkdownTask(isChecked: false, content: "未完了🙂"),
            MarkdownTask(isChecked: true, content: "子"),
            MarkdownTask(isChecked: true, content: "完了"),
            nil, nil
        ])
        XCTAssertEqual(blocks[1].parentID, blocks[0].id)
        XCTAssertEqual((source as NSString).substring(with: blocks[0].sourceRange), "- [ ] 未完了🙂\n")
        XCTAssertEqual((source as NSString).substring(with: blocks[2].sourceRange), "1. [X] 完了\n")
    }

    func testTaskMarkerOnlyAppliesAtStartOfFirstListParagraph() {
        let blocks = MarkdownAnalysis("- text [x] later\n- [x]done\n- [ ]  \n  continues").rootBlocks

        XCTAssertNil(blocks[0].task)
        XCTAssertNil(blocks[1].task)
        XCTAssertEqual(blocks[2].task, MarkdownTask(isChecked: false, content: "\ncontinues"))
    }

    func testReferenceDefinitionsAreCollectedAcrossDocumentAndFirstWins() {
        let source = "[Example][  Mixed  CASE ]\n\n[ mixed case ]: /first \"Title\"\n[MIXED CASE]: /second"
        let analysis = MarkdownAnalysis(source)
        let reference = try! XCTUnwrap(analysis.references["mixed case"])

        XCTAssertEqual(analysis.rootBlocks.map(\.kind), [.paragraph, .blank])
        XCTAssertEqual(reference.destination, "/first")
        XCTAssertEqual(reference.title, "Title")
        XCTAssertEqual((source as NSString).substring(with: reference.sourceRange),
                       "[ mixed case ]: /first \"Title\"\n")
    }

    func testDefinitionsInsideQuoteAreAvailableOutsideAndFencesAreIgnored() {
        let source = "> [label]: /quote\n\n```\n[hidden]: /code\n```\n\n[label] [hidden]"
        let analysis = MarkdownAnalysis(source)

        XCTAssertEqual(analysis.references["label"]?.destination, "/quote")
        XCTAssertNil(analysis.references["hidden"])
    }
}
