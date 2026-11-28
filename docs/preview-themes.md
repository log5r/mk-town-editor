# プレビューの配色（テーマ）

プレビューの背景、本文、見出し、リンク、コード、コードブロックの字句の色を、テーマで切り替える。macOS版の機能で、iOS版にはまだない。HTML・PDFの書き出しには影響しない。編集画面も同じテーマから独立して選べる（[編集画面の配色](#編集画面の配色)）。編集画面とプレビューのそれぞれで、macOSのライト外観とダーク外観に別のテーマを使うこともできる（[外観に合わせた配色の切り替え](#外観に合わせた配色の切り替え)）。

## 選び方

- 「MKTownEditor」→「設定…」（⌘,）→「プレビュー」→「配色」
- メニューバーの「表示」→「プレビューの配色」

どちらも同じ設定を変更する。設定はアプリ全体に適用し、変更した時点で開いているプレビューに反映して保存する。外観に合わせて切り替えている場合、設定画面には「ライト外観の配色」と「ダーク外観の配色」が並び、メニューは現在の外観で使うテーマを表示して、選ぶとその外観の側を変える。

| 区分 | テーマ | 背景 |
| --- | --- | --- |
| 基本 | システム（既定） | GitHub風と同じ背景（ライト外観で #FFFFFF、ダーク外観で #0D1117）。文字はmacOSの色 |
| 基本 | 紙色 | 明るい |
| 標準装備 | GitHub風（ライト） | 明るい |
| 標準装備 | GitHub風（ダーク） | 暗い |
| 標準装備 | Tomorrow | 明るい |
| 標準装備 | Tomorrow Night | 暗い |
| 標準装備 | Dracula | 暗い |
| 標準装備 | Nord | 暗い |
| カスタム | 読み込んだJSONのテーマ | テーマによる |

「システム」は背景だけをGitHub風（ライト／ダーク）にそろえ、文字・見出し・リンクの色はmacOSの色のまま外観に追従する（2026-11-22から。以前は背景を塗らず、ウインドウの背景が見えていた）。背景は外観で解決する動的な `NSColor`（`PreviewTheme.systemPreviewBackground`）で、`PreviewTheme.previewBackground` が「システム」ではこの色、ほかのテーマではテーマの背景を返す。白い背景で行内コードの範囲が消えないよう、行内コードの背景も `controlBackgroundColor`（ライト外観で白）からGitHub風のコード背景（#F6F8FA / #151B23、`systemPreviewCodeBackground`）に変えた。一時停止中の帯（`PreviewUpdateControls`）も `controlBackgroundColor` で白いプレビューと同化するため、バーの素材（`.bar`）と下端の区切り線にした。コードブロックの枠、表の罫線と見出し行、引用線は文字色を薄く重ねて作るため、白い背景でも見える。

「システム」以外は、macOSの外観がダークでもテーマの色で表示する。ダーク外観でプレビューが暗すぎる場合は、明るいテーマか、背景が真っ黒でないTomorrow Night・Dracula・Nordを選ぶ。外観ごとに別のテーマを使う場合は「macOSの外観に合わせて配色を切り替える」をオンにする（[外観に合わせた配色の切り替え](#外観に合わせた配色の切り替え)）。

編集画面の既定の「紺色」はプレビューの選択肢に出さない。編集画面のために作った配色である。当初の理由は、紺の背景でリンク色 #4493F8 が約3.9:1になり、色を補正しないプレビューの基準（4.5:1）に届かないことだった。2026-11-22に文字色を明るくしたため（[紺色](#紺色)）、この理由は当てはまらなくなったが、プレビューの選択肢は変えていない。

## 設定画面で配色を編集する

「設定…」（⌘,）→「配色」を開き、「エディタ」か「プレビュー」を選ぶ。一覧から配色を選び、色見本の下にあるカラーウェルで色を変える。変更は見本と、その配色を使用中のすべての書類ウインドウに反映される。別の配色を適用するには「この配色を使用」を押す。ライト用とダーク用を切り替えている場合は、現在のmacOSの外観で使う配色が変わる。

- 「追加」は現在の外観に合った配色を作り、「複製」は選択した配色のコピーを作る。名前の変更と削除は「操作」メニューで行う。
- 標準の配色は「操作」→「元に戻す」で初期状態に戻る。「システム」を編集すると、変更を元に戻すまで編集中の色を使う。
- 文字色と背景色のコントラスト比が4.5:1を下回る項目には警告が出る。比率はカラーウェルの下で確認できる。
- 「操作」→「書き出す…」と共有ボタンは、選択した配色をJSONファイルにする。「読み込む…」でそのファイルを開くと、配色が追加され、その場で使われる。

キーボードで操作するときは、Tabで配色一覧やカラーウェルに移動し、配色一覧では矢印キーで選択する。カラーウェルを開くには、macOSの「アクセシビリティ」→「キーボード」でフルキーボードアクセスを有効にし、スペースバーで選択中のコントロールを実行する。VoiceOverでは配色の名前、カラーウェルの対象、およびコントラスト比の警告を確認できる。 [Macでフルキーボードアクセスを使用する](https://support.apple.com/ja-jp/guide/mac-help/mchlc06d1059/mac)

### JSONから追加する

「設定」→「配色」→「読み込む…」でJSONファイルを選ぶ。同じ `id` の配色を読み込むと、保存済みの配色をその場で更新する。スニペット付きの拡張から配色だけを削除するには、配色一覧の「操作」→「削除…」を使う。

JSONは宣言的な拡張（`DeclarativeExtension`）の形式で、色を `#RRGGBB` で書く。コードは実行しない。色の決め方、他のエディタの配色の移し方、読み込めないときの直し方は[カスタムテーマの作り方](preview-theme-authoring.md)にまとめている。

<!-- PreviewThemePresetTests.testDocumentedExampleThemeLoads がこのJSONを読み込んで検証する -->
```json
{
  "schemaVersion": 1,
  "id": "example.soft-light",
  "name": "Soft Light",
  "theme": {
    "name": "Soft Light",
    "background": "#FBFAF7",
    "body": "#2B2B2B",
    "heading": "#1B3A57",
    "code": "#2B2B2B",
    "link": "#1558B0",
    "codeBackground": "#F0EEE8",
    "syntax": {
      "keyword": "#8A2C6B",
      "type": "#1B5E7A",
      "string": "#8C3B12",
      "comment": "#636363",
      "number": "#3A3FA8",
      "attribute": "#6B5300",
      "variable": "#1F5F5B",
      "inserted": "#1D6630",
      "deleted": "#A11F2B"
    }
  }
}
```

| キー | 用途 | コントラストの相手 |
| --- | --- | --- |
| `background` | プレビューの背景。明るさから明・暗の外観を決める | — |
| `body` / `heading` / `link` | 本文、見出し、リンク | `background` |
| `code` | インラインコード、コードブロックの地の文字、コピーボタン | `background` と `codeBackground` |
| `codeBackground` | インラインコードとコードブロックの背景 | — |
| `syntax` | コードブロックの字句の色。省略できる。省いた字句は `code` の色になる | `codeBackground` |

`syntax` のキーは `keyword`、`type`、`string`、`comment`、`number`、`attribute`、`variable`、`inserted`、`deleted`（[字句の種類](code-syntax-highlighting.md#字句の種類と配色)）。これ以外のキーや `#RRGGBB` でない値があると読み込まない。

従来形式のJSONを読み込むときは、文字色と背景色のコントラスト比が4.5:1以上であることを検査する。設定画面から書き出した配色は、警告が表示されている色も保存して読み込める。ファイルは100KBまで。

## 標準装備の配色の出典と権利

色の値だけを自前の定義（`PreviewThemePreset`）に書いており、元のプロジェクトのファイルは同梱していない。いずれもMIT Licenseで公開されているパレットで、著作権表示は[サードパーティのライセンス](third-party-licenses.md#プレビューの配色)に載せている。

| テーマ | 出典 | ライセンス |
| --- | --- | --- |
| GitHub風 | [primer/primitives](https://github.com/primer/primitives)、[github-markdown-css](https://github.com/sindresorhus/github-markdown-css) | MIT |
| Tomorrow / Tomorrow Night | [chriskempson/tomorrow-theme](https://github.com/chriskempson/tomorrow-theme) | MIT |
| Dracula | [dracula/dracula-theme](https://github.com/dracula/dracula-theme) | MIT |
| Nord | [nordtheme/nord](https://github.com/nordtheme/nord) | MIT |

- GitHubの配色は、GitHubの製品や推奨と誤解されないよう「GitHub風」と表示する。GitHubのブランドガイドラインに、第三者のテーマ名を直接扱う規定は見つからなかった。
- **Monokaiは標準装備にしていない。** 原典（Wimer Hazenberg、2006年）には明示的なライセンスが見つからず、商標登録の有無も確認できなかった（2026-11-21調査）。highlight.jsやPygmentsは独自実装を自分のライセンスで配布しているが、原作者の許諾は示していない。使いたい場合は、利用者が上の形式でカスタムテーマとして追加する。
- Solarizedは本文色と背景のコントラストが4.5:1に届かない（明るい版で約4.1:1）ため、採用していない。

### コントラストのための補正

標準装備の配色は、字句の色がコード背景に対して4.5:1に届かない場合に、色相を保って明度だけを補正している。元の値と異なる色は次のとおり。

| テーマ | 字句 | 元の色 | 補正後 |
| --- | --- | --- | --- |
| Tomorrow | keyword | #8959A8 | #8858A6 |
| Tomorrow | type | #4271AE | #3F6CA7 |
| Tomorrow | string / inserted | #718C00 | #5E7400 |
| Tomorrow | comment | #8E908C | #6A6C69 |
| Tomorrow | number | #F5871F | #A25914 |
| Tomorrow | attribute | #3E999F | #30767A |
| Tomorrow Night | variable / deleted | #CC6666 | #D27878 |
| Dracula | comment | #6272A4 | #7B89B3 |
| Nord | comment | #616E88 | #8A94A7 |
| Nord | deleted | #BF616A | #CB7F86 |

Nordのコード背景は、公式のnord1（#3B4252）では多くの字句が基準に届かないため、背景（nord0）より暗い #272C36 にした。GitHub風は2026-11時点のPrimerの値を使い、補正していない。

## 実装

- `PreviewTheme`（`EditorSettings.swift`）に `.preset(PreviewThemePreset)` を追加した。設定には `"nord"` のような名前で保存する。システムと紙色は従来どおり `"system"`、`"paper"`、カスタムテーマは色の定義そのものを保存する。紺色は以前の版が読めるよう `"system"` で保存する（[設定の保存値と以前の版との互換](settings-backward-compatibility.md)）。知らないテーマ名と読めない色の定義は、投げずに「システム」として読む。
- 標準装備の配色はカスタムテーマと同じ `DeclarativeExtension.Theme` で定義する（`PreviewThemePreset.swift`）。`PreviewTheme.definition` が両者を同じ経路で扱うため、色の適用（`PreviewTypography.themed`）、コードブロックの枠、明暗の判定に分岐はない。
- `DeclarativeExtension.Theme.syntax` は省略可能で、項目のない既存のJSONと保存済みの設定はそのまま読める。
- 字句の色は `CodeSyntaxPalette.color(for:theme:)` が返す。`PreviewTypography.themed` は1ブロックにつき字句の種類ごとに一度だけ色を求める。
- 選択肢は `PreviewThemeOptions` が設定とメニューの両方に並べる。先頭の基本の配色は対象（`ThemeTarget`）ごとに違い、編集画面は紺色・紙色、プレビューはシステム・紙色（`ThemeTarget.basicThemes`）。
- `ThemeLibrarySettings` は配色の識別子を保存する。選択中の配色を改名・編集しても、同じ識別子を選んでいる固定・ライト・ダークの設定に変更が届く。標準配色の変更は標準配色の識別子に紐づけて保存するため、既定のまま使っている画面にも適用される。
- `ThemeLibraryTests` で、複製と編集、標準配色の復元、JSONの往復、同じファイルの再読み込み、設定アーカイブを検証する。`ThemeColorEditingTests` で、カラーウェルと描画に同じ色が使われ、基準を下回る色も書き出してから読み込めることを確認する。
- リンクの色は `PreviewLinkStyle.textViewAttributes(for:)` から `HoverLinkText` の `linkTextAttributes` へ渡す。`NSTextView` はリンクを `linkTextAttributes` で描き、文字列に付けた文字色（`.foregroundColor`）を無視するためである。構造化プレビューは文字列をすべて `NSTextView` で描き、SwiftUIの `Text` は使わない（2026-11-22から）。

### 不具合: テーマのリンク色が反映されない（2026-11-21修正）

紙色を含むどのテーマでも、リンクが既定の青（アクセントカラー）で表示されていた。`PreviewTypography.themed` はリンクの範囲に文字色を付けていたが、描画側がその属性を使っていなかった。当時の描画には SwiftUI の `Text`（リンクを tint で描く）と `NSTextView`（`linkTextAttributes` で描く）を使っていた。属性文字列を調べるテストは通るため、画面で確認するまで気付けなかった。`Text` には `.tint`、`HoverLinkText` には `linkTextAttributes` でテーマのリンク色を渡して修正した。システム配色では従来どおりアクセントカラーで描く。文書を文字列1つで描く `MarkdownTextPreview` と埋め込み文書はテーマの色を当てないため、対象外。

2026-11-22 に構造化プレビューの文字列をすべて `HoverLinkText` で描くようにし、`Text` に `.tint` を渡す経路（`PreviewLinkStyle.tint`）は削除した。現在は `linkTextAttributes` だけでテーマのリンク色を渡す。

## 編集画面の配色

2026-11-21に追加。編集画面（左側の原文）の背景、文字、選択範囲、カーソル、行番号、Markdownの記号、コードの字句の色を、プレビューとは別に選ぶ。

### 選び方と既定

- 「設定…」（⌘,）→「エディタ」→「表示」→「配色」
- メニューバーの「表示」→「エディタの配色」

選択肢は `PreviewThemeOptions` で、基本（紺色・紙色）・標準装備・カスタムテーマの順に並ぶ。「エディタ」の「カスタムテーマを読み込む…」は、読み込んだテーマを編集画面に選ぶ。追加したテーマはプレビューでも選べる。色を編集するときは「設定」→「配色」を使う。

設定が未保存のとき（初回起動や、以前の版の設定）は **紺色** で表示する（2026-11-22から。2026-11-21〜22の版はGitHub風（ダーク）だった）。値は `AppEditorSettings.editorTheme` に `PreviewTheme` と同じ形で保存し、`nil` を既定として `AppEditorSettings.theme(for: .editor, slot: .fixed)` が `EditorThemePalette.defaultTheme`（`.navy`）を返す。以前の版で明示的にGitHub風（ダーク）を選んで保存した設定は `"github-dark"` のまま残り、新しい既定に置き換わらない。編集画面で選んでいたカスタムテーマを削除すると、未設定（既定の「紺色」）に戻す。プレビューは従来どおり「システム」に戻す。

### 紺色

「紺色」は、GitHub風（ダーク）を基にした文字色（本文・リンク・コードの字句）を紺の背景 **#283264** に載せた配色（`PreviewTheme.navy`、色は `PreviewTheme.navyDefinition`）で、macOSの外観がライトでもダークの外観（`darkAqua`）で表示する。背景を固定の紺にしたため、外観には追従しない。ミニマップも `PreviewTheme.editorColors` を通じて同じ紺とダークの外観になる。

着色した文字（見出し・リンク・記号・行番号・コードの字句）は、紺の背景に対して **7:1以上**（WCAG AAA、`PreviewTheme.navyMinimumContrast`）にする。GitHub風（ダーク）の色のうち7:1に届かないものは、同じ色相の明るい色に置き換える。本文（#F0F6FC、約11:1）と、7:1以上ある string・attribute・inserted・deleted はGitHub風（ダーク）のまま使う。

| 色 | 使う要素 | GitHub風（ダーク） | 紺色 |
| --- | --- | --- | --- |
| link | 見出し、リンク、選択範囲に混ぜる色 | #4493F8（3.9:1） | #7ADCFF（7.8:1） |
| keyword | リストの記号、キーワード | #FF7B72（4.8:1） | #FFB4AC（7.2:1） |
| comment | 強調などの記号、行番号、コメント | #9198A1（4.2:1） | #C0C6D0（7.1:1） |
| type | 表の区切り、型 | #D2A8FF（6.2:1） | #DABAFF（7.2:1） |
| number | 数値 | #79C0FF（6.2:1） | #92CDFF（7.2:1） |
| variable | 変数 | #FFA657（6.3:1） | #FFB76E（7.1:1） |

#### 文字色を明るくした経緯（2026-11-22、Issue #99）

- **症状**：紺の背景で、見出し・リンクの青とリストの記号の赤が沈んで読みにくかった。
- **原因**：当初はGitHub風（ダーク）の色をそのまま使い、4.5:1に届かない色だけを `EditorThemePalette.readable` で白へ寄せていた。補正は4.5:1を満たした時点で止まるため、見出し・リンクは #60A3F9（約4.7:1）、記号・行番号は #9CA2AA（約4.7:1）、リストの記号は補正なしの #FF7B72（約4.8:1）と、基準をわずかに超えるだけだった。GitHub風（ダーク）の色は無彩色に近い #0D1117 に合わせて選ばれており、彩度のある紺の上では、同じコントラスト比でも青や赤が背景と近い色に見える。
- **対処**：背景の紺は配色のコンセプトなので変えず、`PreviewTheme.navyDefinition` に明るい色を直接定義した。見出しとリンクは明るい水色（#7ADCFF）にした。色は定義の値で7:1を満たすため、`readable` の補正は働かない。補正の基準（4.5:1）とほかのテーマの色は変えていない。
- **確認**：`testNavyPaletteKeepsNavyBackgroundAndUsesBrightColors` が、背景が #283264 のままであること、全要素が7:1以上で本文と別の色であること、定義の色が補正されずに使われることを確かめる。同じ原因がないか、ほかの標準テーマの編集画面の色も調べた（下の表）。紺色以外は背景の彩度が低く、今回は変えていない。

| テーマ | 編集画面で最もコントラストの低い色 |
| --- | --- |
| GitHub風（ダーク） | リンク #4493F8（約6.1:1） |
| Tomorrow Night | variable / deleted #D27878（約5.3:1） |
| Dracula | コメント（補正後、約4.5:1）、deleted #FF5555（約4.5:1） |
| Nord | コメント、deleted、attribute、number（いずれも補正後、約4.5:1） |

DraculaとNordには4.5:1付近の色が残っている。読みにくいという報告があれば、紺色と同じように明るい色を定義するか、補正の基準を上げるかを検討する。

選んだ理由：利用者が初期配色を「システム」と呼んでおり、以前の版の「システム」（macOSの外観に追従する `textBackgroundColor` と `.systemBlue` などの色）は無骨という要望だった。紺の背景はGitHub風（ダーク）の #0D1117 より明るく、白いプレビューと並べても黒い帯に見えない。

#### 「システム」からの改名（2026-11-22）

この配色は当初、編集画面の「システム」として入れた（`102130e`）。プレビューの「システム」は外観に追従するのに、編集画面の「システム」は外観に追従しない固定の紺で、同じ名前が別の振る舞いを指していた。外観に合わせた配色の切り替えを入れるにあたり、紙色と並ぶ独立した配色「紺色」（英語は "Navy"）に改名し、編集画面の選択肢から「システム」を外した。

- 保存値は当初 `"navy"` だったが、PR #98 より前の版が読めずに全設定を失うため（Issue #107）、`"system"` で保存するように変えた。`"navy"` も読む。詳細は[設定の保存値と以前の版との互換](settings-backward-compatibility.md)。以前の版で編集画面に保存した `"system"` は書き換えず、読むときに「紺色」として扱う。置き換えは `PreviewTheme.editorColors`（`.system` を `.navy` にする）の1か所で、`ThemeTarget.normalized` と `EditorThemePalette.init(theme:)` がこれを通す。設定画面とメニューの表示・選択状態も「紺色」になる。
- 編集画面に `.system` が渡ってきた場合も、落ちたり外観に追従する色に戻したりせず、紺の配色にする。
- 改名の時点では色を変えなかった。その後、文字色を明るくした（上の「文字色を明るくした経緯」）。編集画面に `.system` を渡したときに「紺色」と同じ配色になることは `testSystemEditorThemeUsesNavyPalette` が確かめる。

### テーマの色の割り当て

編集画面で明示的に指定した色は `EditorThemePalette` がそのまま使う。指定を省いた色は、テーマに含まれる色から次のように決める。 [カスタムテーマの作り方](preview-theme-authoring.md#エディタの色)

| 編集画面の要素 | 使うテーマの色 |
| --- | --- |
| 背景、行番号の背景 | `background` |
| 本文、カーソル、選択中の文字 | `body` |
| 見出し | `heading`。本文と同じ色のテーマ（GitHub風、Tomorrow、Tomorrow Night）は `link` |
| リンク | `link` |
| インラインコード、言語指定のないコードブロック、フェンス行 | `code`。本文と同じ色のテーマは字句 `string`（なければ `code`） |
| 強調などの記号、行番号の文字 | 字句 `comment`（なければ `body`） |
| 引用の記号 / リストの記号 / タスクの記号 / 表の区切り | 字句 `attribute` / `keyword` / `inserted` / `type`（なければ記号と同じ色） |
| コードブロックの字句 | `syntax` の各色。指定のない字句は `code`（プレビューと同じ） |
| 選択範囲 | `link` を背景に30%混ぜた色 |
| 現在行、対応する括弧の背景、選択した単語の出現箇所 | 本文、見出し、リンクの色をそれぞれ背景に混ぜた色。対応する括弧は輪郭も描く |

- 選択範囲では文字を本文の色にする（`selectedTextAttributes`）。字句の色のまま選択色に重ねると、Draculaのリンク色などで2:1を下回るためである。システム配色の選択（選択色と `selectedTextColor`）と同じ考え方である。本文と選択色のコントラストは標準装備の6種で5:1以上、紙色を含む全テーマで4.5:1以上ある。カスタムテーマは本文を背景に対してしか検査しないため、選択色に対して4.5:1に届かない場合は、選択中の文字の色（`selectedText`）だけ明度を補正する。白か黒のどちらかは必ず4.5:1以上になるため、補正は必ず基準を満たす。
- テーマの背景の明るさから、編集画面のスクロールビューに `darkAqua` か `aqua` の外観を設定する。プレースホルダー、不可視文字、インデントガイド、控えめに表示した記号、スクロールバー、検索バー、スペルの下線はシステムの色のまま、この外観で背景になじむ。ミニマップも `EditorThemeSurface` で同じ明暗と背景にする。
- 「紺色」も上の割り当てで色を導き、ダークの外観を設定する（2026-11-22から。それ以前の編集画面の「システム」は `.systemBlue` などのシステムの色のまま外観を設定しなかった）。

### コントラストの補正

プレビュー用のテーマは字句の色をコード背景（`codeBackground`）に対して検査する。編集画面では、エディタ用の指定がない字句を `background` 上で読みやすく補正する。たとえばDraculaのコメント #7B89B3 は #282A36 に対して約4.1:1である。`EditorThemePalette.readable` は、基準に届かない色を暗い背景では白、明るい背景では黒へ5%ずつ寄せ、最初に4.5:1を満たした色を使う。

### 適用の経路

- `MarkdownTextEditor` は `theme` を受け取り、変わったときだけ `EditorThemePalette` を作って `apply(to:in:)` で背景・文字色・カーソル・選択・外観・行番号（`MarkdownLineNumberRulerView.palette`）を設定する。文字色の設定は文字列全体の属性を書き換えるため、色が変わらなければ行わない。
- 構文の色は `MarkdownSyntaxHighlighter.apply(to:spans:palette:)` が配色から求める。共有解析の結果（`DocumentSnapshot.syntaxSpans`）は役割だけを持ち、色を持たない。そのためテーマを切り替えても再解析せず、`Coordinator.refreshSyntax` が配色の変化を塗り直しの条件に加えて全体を塗り直す。Tree-sitterの字句（[Tree-sitterの統合](tree-sitter-integration.md)）も同じ経路で色が変わる。
- 設定は `EditorSettingsStore` に保存し、全ウインドウの `EditorWorkspace` が同じストアを監視するため、切り替えは開いているすべての編集画面にすぐ反映する。画面に渡すテーマは、外観に合わせた切り替えを反映した `EditorSettingsStore.editorTheme` と `previewTheme` である。

### 迷った点

- **テーマ定義の共通化**：編集画面専用の色（記号、選択、カーソル）をJSONの形式や標準テーマに追加することも考えたが、カスタムテーマの作り方が複雑になる。既存の色からの導出で全標準テーマが基準を満たしたため、定義は増やさなかった。
- **選択範囲の色**：各テーマの公式の選択色（Draculaの #44475A など）は灰色系が多いが、灰色はmacOSの非アクティブな選択に見える。macOSの選択色がアクセントカラーに従うのに合わせ、テーマのリンク色を混ぜた。
- **カーソルの色**：macOS 14以降の既定はアクセントカラーだが、テーマの背景で確実に見えるよう本文の色にした。

## 外観に合わせた配色の切り替え

2026-11-22に追加。編集画面とプレビューのそれぞれで、macOSのライト外観のときのテーマとダーク外観のときのテーマを別々に選べる。

### 使い方

「設定…」（⌘,）の「エディタ」と「プレビュー」の「表示」で、「macOSの外観に合わせて配色を切り替える」をオンにする。オンにすると「配色」が「ライト外観の配色」と「ダーク外観の配色」の2つに替わる。選択肢はそれぞれの「配色」と同じである。オンのときの「カスタムテーマを読み込む…」は、読み込んだテーマを現在の外観の側に選ぶ。

メニューバーの「表示」→「エディタの配色」「プレビューの配色」は、現在の外観で使っているテーマを表示する。オンのときに選ぶと現在の外観の側が変わり、オフのときは固定の配色が変わる。

プレビューの「システム」は、切り替えをオフにしたままでも外観に合わせて背景と文字色が変わる。切り替えは、外観ごとにGitHub風やDraculaなど別のテーマを使いたい場合のための機能である。

### 保存する項目と既定

`AppEditorSettings` に次の6項目を追加した。すべてOptionalで、以前の版の保存データはそのまま読める。

| 項目 | 内容 | 未設定のとき |
| --- | --- | --- |
| `editorThemeFollowsAppearance` / `previewThemeFollowsAppearance` | 切り替えのオン・オフ | オフ（今までと同じ動作） |
| `editorLightTheme` / `editorDarkTheme` | 編集画面のライト時・ダーク時のテーマ | GitHub風（ライト） / 紺色 |
| `previewLightTheme` / `previewDarkTheme` | プレビューのライト時・ダーク時のテーマ | GitHub風（ライト） / GitHub風（ダーク） |

- オフのときは `editorTheme` / `previewTheme`（固定の配色）をそのまま使う。オンにしても固定の配色は消さないため、オフに戻すと元のテーマに戻る。
- 選んでいた拡張のテーマを削除すると、ライト用・ダーク用の項目も未設定（既定）に戻す。同じ `id` の拡張を読み込み直したときは新しいテーマへ移す（`AppEditorSettings.themeSelections`）。

### 配色の決定

設定と外観からテーマを決める処理は、`AppEditorSettings` の純粋な関数として `EditorSettings.swift` に置いた。

- `ThemeTarget`（`.editor` / `.preview`）が、対象ごとの保存先のキーパス、項目（`ThemeSlot`：`.fixed` / `.light` / `.dark`）ごとの既定、選択肢の先頭に並べる基本の配色をまとめる。
- `themeSlot(for:appearance:)` がオフなら `.fixed`、オンなら外観の側を返し、`theme(for:appearance:)` がその項目の値（未設定なら既定）を返す。編集画面向けの結果は `ThemeTarget.normalized` で「システム」を「紺色」に置き換える。
- メニューと「カスタムテーマを読み込む…」は、同じ `themeSlot(for:appearance:)` で保存先を決める（`selectTheme(_:for:appearance:)`）。

### 外観の検知

`EditorSettingsStore` が現在の外観（`InterfaceAppearance`：`.light` / `.dark`）を持ち、`NSApplication.effectiveAppearance` をKVOで監視して更新する。明暗が実際に変わったときだけ `objectWillChange` を送る。高コントラストの外観は `bestMatch(from: [.aqua, .darkAqua])` でライトかダークに寄せる。画面には決定済みのテーマ（`EditorSettingsStore.editorTheme` / `previewTheme`）を渡す。KVOのコールバックは値を変えたスレッドで呼ばれるため、メインスレッドなら `MainActor.assumeIsolated` でそのまま、それ以外ならメインアクターのタスクで更新する。

SwiftUIの `@Environment(\.colorScheme)` で決める方式は採らなかった。メニュー（`Commands`）は環境値を読めず、プレビューとミニマップは子ビューの `colorScheme` をテーマの明暗で上書きしているため、ビューの位置によって値が変わるからである。ストアに置けば、メニュー、設定画面、編集画面、プレビュー、別ウインドウのプレビューが同じ値を読める。

テストでは `EditorSettingsStore(defaults:prunesMissingDocuments:appearance:)` に外観を渡すと、その外観で始めてKVOを使わない。`updateAppearance(_:)` で外観の変化を再現できるため、ホストのMacの外観に左右されない。

## 検証

`EditorThemeTests` が編集画面の配色について次を確認する。

- 設定が未保存なら編集画面は「紺色」（背景 #283264、`darkAqua`）で、外観によらず変わらないこと。切り替えは編集画面・プレビューともオフで、プレビューは未設定（システム）のままであること
- 以前の版の設定（新しい項目なし）で、編集画面の `"system"` と未設定が「紺色」、`"github-dark"` がそのままになること。保存値は書き換えないこと（`testLegacyEditorThemeValuesAreReadAsNavy`）
- 「紺色」が `"system"` で保存され、読み込むと「紺色」に戻ること（`testNavyIsStoredAsSystemAndOfferedOnlyForEditor`。以前の版との互換は `SettingsBackwardCompatibilityTests`）。編集画面の選択肢に「システム」がなく「紺色」があり、プレビューの選択肢に「紺色」がないこと
- 編集画面の配色の保存と復元、以前の既定（GitHub風（ダーク））を明示的に選んだ設定が新しい既定に置き換わらないこと
- 「紺色」の配色が紺の背景（#283264）・ダークの外観で、着色した全要素が背景に対して7:1以上あり、本文と別の色であること。見出しとリンクが #7ADCFF で、定義の色が補正されずに使われること、ライト外観でも同じ紺であること（`testNavyPaletteKeepsNavyBackgroundAndUsesBrightColors`）。`.system` を渡しても同じ配色になること（`testSystemEditorThemeUsesNavyPalette`）
- ミニマップ用の色（`editorColors`）が「紺色」と以前の「システム」で紺とダークになり、ほかのテーマは変わらないこと
- カスタムテーマを編集画面に選べること、読み込み直しで選択が移ること、削除で既定に戻ること
- 全テーマで、編集画面の全要素の色が背景に対して、本文が選択色に対して4.5:1以上であること。補正が働くこと、補正が不要な色は変えないこと
- 2つのウインドウの編集画面が、テーマの切り替えで背景・文字色・選択・外観・行番号・見出しとJavaScript（Tree-sitter）の字句の色をすぐに変えること
- 切り替えをオンにして外観を変えると、2つのウインドウの編集画面が外観の側のテーマで塗り直されること（`testAppearanceChangeRecolorsEveryOpenEditorWhenFollowingAppearance`）

`AppearanceThemeSwitchingTests` が外観に合わせた切り替えについて次を確認する。

- オフなら外観によらず固定の配色、オンならライト／ダークでそれぞれのテーマ、未設定の側は既定になること。編集画面とプレビューが独立していること。オフに戻すと固定の配色に戻ること
- 編集画面の結果に「システム」が出ないこと（ライト用・ダーク用に保存されていても「紺色」にする）
- `selectTheme` が、オンなら現在の外観の側だけを、オフなら固定の配色を変えること
- 新しい項目の保存と復元、以前の版の設定で未設定になること
- 拡張の削除と読み込み直しで、ライト用・ダーク用の項目も既定に戻る／新しいテーマに移ること
- ストアの外観が変わると変更通知が1回出て、決定済みのテーマが変わること。明暗が同じなら通知しないこと
- `NSApp.appearance` を一時的に変えると、KVOでストアの外観が変わること（テスト後に元へ戻す）

`PreviewThemePresetTests` が次を確認する。

- 全標準テーマが全字句の色を持ち、カスタムテーマと同じ検査（4.5:1）を通ること
- 名前での保存と復元、未知の名前の拒否、背景の明るさによる明暗の判定
- コードブロックの字句・見出し・リンクへの色の適用、`syntax` を省いた字句が `code` の色になること
- 4.5:1の基準、未知の字句名、書式の誤り、コントラスト不足の字句色の拒否
- この文書のサンプルJSONが読み込めること

- リンクの描画（`linkTextAttributes`）にテーマのリンク色が渡ること
- 「システム」のプレビューの背景がライト外観で #FFFFFF、ダーク外観で #0D1117 に解決され、システムの文字色が4.5:1以上あること。ほかのテーマはテーマの背景のままであること
- 「システム」の行内コードの背景がGitHub風のコード背景（#F6F8FA / #151B23）で、プレビューの背景と区別でき、テーマを選ぶとテーマのコード背景に置き換わること

`PreviewAccessibilityTests.testPausedBarStaysDistinctOnWhiteSystemPreviewBackground` は、一時停止中の帯を白いプレビューの背景に置いて描画し、幅いっぱいに白でない行（区切り線か帯の面）があることを確かめる。帯の背景を以前の `controlBackgroundColor` に戻すと失敗することを確認した。

2026-11-21に `./start.sh` で起動したアプリ（macOSのライト外観）で次を目視した。

- 「表示」→「プレビューの配色」で全8種を切り替え、背景・本文・見出し・リンク・インラインコード・表・コードブロックの字句・diffの色が変わること
- 設定の「配色」がメニューの選択と一致すること
- 「カスタムテーマを読み込む…」でこの文書のサンプルを読み込むと、その場で選択されて反映されること。「拡張」で削除すると「システム」に戻ること

ダーク外観での表示、別ウインドウのプレビューは未確認。外観に合わせた切り替え（2026-11-22）は、システム設定の外観を変えての実機確認をしていない。

2026-11-22に、バンドルIDを変えたReleaseビルドで、ライト外観のmacOS 27.2で次を目視した。名称未設定の書類の分割表示で、エディタの背景が紺、プレビューの背景が白になった。本文のある書類のプレビュー表示で、背景が白、行内コードの背景が薄い灰色になった。本文のある書類の分割表示、ダーク外観、一時停止中の帯は、画面操作が中断されたため実機では確認していない。
