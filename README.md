# MKTownEditor

macOS・iOS向けの、ローカルファイルを扱うMarkdownエディタです。原文とプレビューを確認しながら、メモや記事を編集できます。macOS版は標準の書類操作、検索、Undo / Redo、スペルチェックに対応し、日本語・英語のUIとVoiceOver向けのラベルを備えています。

iOS版はiPhone Duoの開閉に応じて編集・プレビューの配置を変え、標準の書類ブラウザでMarkdownを開いて編集・自動保存できます。[iOS版の起動方法・対応範囲](docs/iphone-duo-support.md)を参照してください。

文書内のテキスト検索・置換はmacOS・iOS・iPadOSで使えます。macOSでは⌘Fで検索、⌘⌥Fで置換を開きます。「編集」→「文書内検索・置換…」では、一致箇所の一覧と強調表示、全角・半角を区別しない検索なども使えます。繰り返し使う置換ルールは「編集」→「置換セット…」で保存し、まとめて適用できます。iOS・iPadOSではツールバーの虫眼鏡（または外付けキーボードの⌘F）から開き、検索欄のメニューで置換へ切り替えます。[操作と設計](docs/find-and-replace.md)を参照してください。

ObsidianのYAMLフロントマターは、小さい文字で整形表示できます。macOS版は「設定」→「プレビュー」、iOS版は書類画面の歯車の「設定」ボタンから、フロントマターの表示と整形をオンにしてください。

macOS版の設定画面は「MKTownEditor」→「設定…」（⌘,）で開きます。「プレビュー」で「本文の改行をそのまま表示」をオンにすると、段落内の改行1つも改行として表示します。iPhone / iPhone Duo版では書類画面の歯車から同じオプションを変更できます。フロントマターの表示・整形も同じ設定画面で切り替えられます。変更はすぐに反映され、次回起動時にも引き継ぎます。[プレビュー設定の仕様](docs/preview-markdown-settings.md)も参照してください。プレビューの配色は同じ画面の「配色」か「表示」→「プレビューの配色」で切り替えられ、JSONファイルで追加もできます（[プレビューの配色](docs/preview-themes.md)、[カスタムテーマの作り方](docs/preview-theme-authoring.md)）。編集画面の配色は「エディタ」の「配色」か「表示」→「エディタの配色」で別に選べます。既定は、編集画面が「紺色」（#283264の背景）、プレビューが「システム」（GitHub風と同じ背景で、ライト外観で白、ダーク外観で #0D1117）です（[編集画面の配色](docs/preview-themes.md#編集画面の配色)）。「エディタ」と「プレビュー」で「macOSの外観に合わせて配色を切り替える」をオンにすると、ライト外観とダーク外観で別の配色を選べます（[外観に合わせた配色の切り替え](docs/preview-themes.md#外観に合わせた配色の切り替え)）。

設定の「配色」タブでは、色見本を確認しながら配色を作成・複製・編集し、JSONで書き出せます。 [設定画面で配色を編集する](docs/preview-themes.md#設定画面で配色を編集する)

macOS版の「エディタ」→「表示」では、指定した桁のページガイド、折り返し行の字下げ、文末より先へのスクロールを設定できます。 [エディタの表示設定](docs/editor-display-layout.md)

エディタのフォントは、macOS版は「エディタ」の「フォント」で、標準の3種類かMacにインストールされているフォントから選べます。iPhone版は書類画面の歯車の「設定」で、iOS同梱の10種類から選べます（[エディタのフォントの選択](docs/editor-font-selection.md)）。

通常の編集とプレビューは、アカウントやAPIキーなしでオフラインでも使えます。

[主な機能](#主な機能) · [起動方法](#実行) · [基本操作](#基本操作) · [テスト](#テスト) · [数式の書き方](docs/features.md#数式の書き方)

## 主な機能

以下はmacOS版の機能です。

| 目的 | できること |
| --- | --- |
| 書く | 書式の挿入・補完、表のグリッド編集、集中モード、タイプライターモード |
| 確認する | 編集・分割・プレビュー表示、スクロール同期、数式・図・脚注の表示 |
| 移動・検索する | アウトライン、ブックマーク、正規表現検索、フォルダ全体の検索・置換 |
| ノートを管理する | ファイルサイドバー、タグ、Wikiリンク、バックリンク、日付ノート、タスク一覧 |
| 文章を整える | 用語辞書、Markdown診断・整形、文字数目標、読了時間の目安 |
| 取り込み・書き出す | HTML・RTFの取り込み、HTML・PDF・テキスト出力、印刷、添付を含むZIP出力 |
| 連携する | Gitの差分・履歴・コミット、iCloudの競合確認、共同編集、公開、AI推敲・翻訳 |

細かな操作、対応構文、機能ごとの制約は[機能ガイド](docs/features.md)にまとめています。コードブロックの色分けに使うTree-sitterの依存と更新手順は[Tree-sitterの導入](docs/tree-sitter-integration.md)にあります。

## 動作環境

- **アプリの実行**：macOS 14以降、またはiOS / iPadOS 18以降
- **iPhone Duo向けビルド**：Xcode 27.1以降（iOS 27.1 SDK以降）
- **ビルド・開発**：Xcode 27 / Swift 6.4（CIで検証している環境）
- **CIと同じチェックを実行する場合**：Python 3（設定検査にはmacOS標準の`plutil`と`/usr/bin/ruby`も使用）

Swift Packageの定義はSwift tools 6.0です。初回ビルドでは、依存ライブラリの取得にネットワーク接続が必要です。

## 実行

リポジトリのルートディレクトリで、次のコマンドを実行します。Releaseビルドからアプリバンドル`.build/MKTownEditor.app`を組み立てて起動します。

```sh
./start.sh
```

通常は差分ビルドを行います。ビルド成果物を削除してから起動する場合は`rebuild`を付けます。Debugの成果物も削除されます。`rebuild`時は、ビルドしたアプリを`install.sh`で`~/Applications`にも配置します。配置前に同じBundle IDのアプリを強制終了します。書類のパスを続けると、起動後にその書類を開きます。

```sh
./start.sh rebuild
./start.sh notes/example.md
```

アプリバンドルとして起動するので、URLスキーム、Markdownの書類タイプ、サービスメニュー、共同編集のローカルネットワーク利用など、Info.plistに依存する機能も使えます。バンドルの構成と制約（アドホック署名、起動中のアプリとの関係など）は[`start.sh` のアプリバンドル起動](docs/production-launcher.md)にまとめています。

Xcodeを使う場合は、`MKTownEditor.xcodeproj`を開きます。macOS・iOSのアプリとユニットテストを1つのプロジェクトで管理しています。

| 実行するアプリ | スキーム | 実行先 |
| --- | --- | --- |
| macOS版 | `MKTownEditor` | My Mac |
| iOS版 | `MKTownEditorMobile` | iOSシミュレータ、または接続したiPhone・iPad |

iOS実機でデバッグする場合は、[ローカル署名設定](docs/xcode-project-structure.md#ローカル署名設定)で開発チームを指定し、実行先に接続した端末を選んでください。TEAM IDはGitで追跡しないファイルに保存します。

Xcodeでペアリング済みのiPhone・iPadには、ターミナルからもビルドしてインストールできます。「Connect via network」を有効にした端末なら、ケーブルは不要です。事前準備とオプションは[iPhone・iPadへのインストール](docs/ios-device-install.md)を参照してください。

```sh
./install-ios.sh --launch
```

`swift run MKTownEditor`でも起動できますが、実行ファイルを直接起動するため、Info.plistに依存する機能は使えません（[`swift run` で起動したときに文字が入力できない問題](docs/package-launch-activation.md)）。SwiftUIのコンパイルエラーについては[原因と検証方法](docs/swiftui-build-errors.md)を参照してください。

## 基本操作

1. 「ファイル」メニューから書類を新規作成するか、既存のMarkdownファイルを開きます。起動時には名称未設定の書類が1つ開きます。何も入力していない名称未設定のウインドウは、次の起動では戻りません（[起動のたびに名称未設定ウインドウが増える問題](docs/untitled-window-accumulation.md)）。
2. ツールバーで「編集」「分割」「プレビュー」を切り替え、本文を編集します。保存済みの書類は、Finderでのダブルクリックやファイル > 開くなど、どの方法で開いてもプレビューで始まります。書類ごとに前回選んだ表示で開くには、設定の「一般」>「書類を開いたときの表示」で「前回の表示」を選びます。
3. 「Markdown」メニューから書式、リンク、画像、表などを挿入します。
4. 複数のノートを扱う場合は、「ファイル」→「フォルダを開く…」を選びます。フォルダごとに専用のウインドウが開き、サイドバーのファイルツリーで選んだ書類は同じウインドウのタブになります。書類を開いていない間は「書類を選択」と「新規Markdown書類…」を表示します。フォルダ全体の検索やファイル名で開く操作は、操作中のウインドウのフォルダが対象です。「ファイル」→「フォルダを閉じる」で、編集中の書類の保存を確認してからフォルダを閉じます。確認を1つでも取り消すと、どの書類も閉じません。閉じたフォルダは「ファイル」→「最近使ったフォルダ」から開き直せます。[フォルダのウインドウ](docs/folder-windows.md)
5. 編集した書類を保存します。HTMLやPDFなどを作成する場合は「書き出し」メニューを使います。

macOS版では「編集」→「iPhoneまたはiPadから挿入」で写真を撮ったり、書類をスキャンしたりできます。画像を添付するほか、[画像から必要な文字だけを取り出して挿入](docs/continuity-camera.md)できます。

macOS版では、同じフォルダにあるノートを `[[ MyNote ]]` のように参照し、拡張Markdownのプレビューからクリックして開けます。[Wikiリンクの書き方とリンク先の決まり方](docs/features.md#wikiリンクをプレビューから開く)

macOS版では、Shift JIS、EUC-JP、ISO-2022-JP、UTF-16の書類もFinderから直接開けます。文字化けした場合は「文字コード」→「別の文字コードで読み直す…」で本文を確認してください。[文字コードの判別と保存](docs/features.md#文字コードの判別と保存)

原文を誤って変更しないように参照するには、「編集」→「編集を禁止」か、「ファイル」→「読み取り専用で開く…」を選びます。読み取り専用でも、原文の選択、コピー、検索、書き出しができます。[読み取り専用で書類を参照する](docs/read-only-documents.md)

PDFからコピーした文章の語間が広いときは、macOS版の「編集」→「空白を整えてペースト」を使います。貼り付け済みの文章は、範囲を選んで「編集」→「空白と字下げ」→「選択範囲の空白を整える」で直せます。[整える空白と残す空白](docs/editor-whitespace.md#pdfなどからコピーした文章の空白)

macOS版の「編集」→「空白と字下げ」から、行末の空白を削除したり、選択行の字下げをスペースやタブに変換したりできます。書類の字下げの自動検出と保存時の空白削除は、設定の「エディタ」でオンにできます。[空白と字下げの操作](docs/editor-whitespace.md)

macOS版の「編集」→「行の操作」では、選択した行や書類全体を並べ替え、重複行を削除し、折り返された文章を1行に結合できます。区切り文字で分けた列や正規表現の一致部分を使った並べ替えもできます。[行の操作](docs/editor-line-operations.md)

macOS版では、選択した文字のUnicode情報を調べ、コードポイントを指定して文字を挿入できます。「編集」→「字種とUnicodeの変換」では、選択範囲の全角・半角やかなを変換し、Unicodeを正規化できます。設定で、制御文字やゼロ幅文字の位置も表示できます。[Unicode情報と不可視文字](docs/editor-unicode.md)

macOS版の「設定」→「一般」から、配色、用語辞書、ショートカットなどの設定をファイルに書き出せます。別のMacでは、読み込み前に現在の設定との差分を確認し、反映する項目を選べます。[設定のバックアップと移行](docs/settings-transfer.md)

macOS版の「スクリプト」→「スクリプトフォルダを開く」から、選択範囲や書類全体を処理するスクリプトを追加できます。AppleScriptやJXAからは、開いている書類の検索・置換や書き出しもできます。[スクリプトの設定と用語辞書](docs/user-scripts.md)

### よく使うショートカット

以下は初期設定です。書式コマンドなどの割り当ては設定画面で確認・変更できます。

| 操作 | ショートカット |
| --- | --- |
| コマンドパレット | ⌘⇧P |
| 文書内を検索 | ⌘F |
| 置換画面を開く | ⌘⌥F |
| 指定行へ移動 | ⌘L |
| 見出しへ移動 | ⌘⇧O |
| フォルダを開く | ⌘⌥O |
| 開いているフォルダのファイル名で開く | ⌘⌥P |
| フォルダ全体を検索 | ⌘⌥⇧F |
| 集中モードの切り替え | ⌘⇧J |

⌘はCommand、⌥はOption、⇧はShiftです。

### ターミナルから書類・行を開く

macOS版の「設定」→「一般」→「コマンドライン」で「インストールコマンドをコピー」を選び、ターミナルで実行します。アプリに同梱した`mktown-open`へのシンボリックリンクを`~/.local/bin`に作成します。新しく開くターミナルでも使うには、コピーしたコマンドの末尾にある`export`行を`~/.zshrc`などのシェル設定に追加します。

複数の書類と1つのフォルダを同時に指定できます。フォルダは「フォルダを開く…」と同じく専用のウインドウで開き、既に開いているフォルダはそのウインドウを使います。書類にはファイルURLも指定でき、既に開いている書類はそのウインドウを使います。

```sh
mktown-open ~/notes/overview.md ~/notes/todo.md ~/project
mktown-open --line 42 --column 5 ~/notes/overview.md
mktown-open --background --readonly ~/notes/overview.md
```

行と列は1から数えます。`--column`だけを指定した場合は1行目です。位置を指定すると編集表示で移動します。`--background`を付けると、アプリを前面に出さずに開きます。`--readonly`は読み取り専用で開く指定です。

パイプから渡したUTF-8のテキストは未保存の書類として開きます。ファイルと一緒に開くときは、標準入力の位置を`-`で指定します。空の未保存書類を開くには`--new`を、存在しないパスにファイルを作るには`--create`を指定します。

```sh
git log -5 --oneline | mktown-open
mktown-open --new
mktown-open --create ~/notes/draft.md
```

`--wait`を付けると、開いたウインドウがすべて閉じるまでコマンドが終了しません。フォルダを指定した場合は、そのフォルダを閉じるまで待ちます。編集可能な書類は編集表示で開きます。Gitのエディタに設定すると、コミットメッセージを保存してウインドウを閉じたあとに`git commit`が続行します。

```sh
git config --global core.editor 'mktown-open --wait'
```

開発時は`swift Tools/mktown-open.swift --line 42 ~/notes/overview.md`でも起動できます。既存のURLスキーム`mktowneditor://open?url=<パーセントエンコードしたfile URL>&line=42`も使えます。列には`&column=5`、読み取り専用には`&readonly=1`を付けます。

アプリとの通信と待機処理は[ターミナルから書類を開く処理](docs/terminal-document-open.md)を参照してください。

## 追加設定が必要な機能

| 機能 | 必要なもの |
| --- | --- |
| DOCX・ODT・EPUBへの書き出し | Pandocを別途導入し、設定で指定 |
| Graphvizの図 | Graphviz実行ファイルを別途導入し、設定で指定 |
| PlantUMLの図 | PlantUML JARとJavaを別途導入し、設定で指定 |
| WordPress・GitHub Pagesへの公開 | 送信先と認証情報の設定、ネットワーク接続 |
| AI推敲・翻訳 | OpenAI APIキーと送信先の設定、ネットワーク接続 |

Mermaidと数式の描画ライブラリは同梱しています。[数式の書き方](docs/features.md#数式の書き方)も参照してください。リモート画像の読み込みと外部ページの題名取得は、設定で有効にした場合に行います。

## テスト

すべてのSwiftユニットテストを実行します。

```sh
swift test
```

Xcodeでは`MKTownEditor`スキームでProduct > Testを選ぶと、アプリをホストにして同じテストを実行できます。アプリをホストにした実行ではイベントの区切りでUndoグループが閉じないため、複数のUndo単位を扱うテストは[テストでのUndoグループの区切り方](docs/undo-grouping-in-tests.md)に従って書きます。

CIと同じチェック（Pythonのスクリプトテスト、Swiftの全ユニットテスト、Releaseビルド）を実行する場合は、次のコマンドを使います。Python 3が必要です。

```sh
bash Tools/ci.sh
```

このコマンドは3つのチェックを順に実行し、失敗した時点で止まります。`bash Tools/ci.sh test`のように`python`・`test`・`release`を指定すると、そのチェックだけを実行します。

[GitHub ActionsのCI](.github/workflows/ci.yml)は通常のPull Requestで、macOS 27 / Xcode 27.0の3ジョブを並列実行します。PythonテストとiOSコンパイルを同じMacで順に行い、SwiftテストとReleaseビルドはそれぞれ別のMacで行います。関連ファイルの変更時と手動実行時は、macOS 26で[画像の文字認識](docs/continuity-camera.md#実装と検証)も検証します。

`main`へのpush時は、LinuxでPRの成功記録とマージ結果を照合します。検証済みの内容と一致すればmacOSジョブを省略します。直接push、判定できない場合、CI設定や依存の固定ファイルを変更した場合は検証します。すべての検証を明示的に実行するには、Actionsの「CI」から「Run workflow」を選びます。

依存ライブラリの取得結果は`Package.resolved`ごとにキャッシュします。実行ログはActionsの`ci-results-`で始まるアーティファクトから7日間ダウンロードできます。[CIの実行時間と短縮策](docs/ci-performance.md)に実行条件と調査結果をまとめています。

CIではiOSアプリとiOSユニットテストのコンパイルも検査します。Duoシミュレータでのテスト実行手順は[iOS版の検証](docs/iphone-duo-support.md#検証)にあります。

Xcodeプロジェクトの書式変更やワークフロー定義が原因で失敗した場合は、[CIの設定検査と検証方法](docs/ci-configuration-failures.md)を参照してください。

カバレッジの実測値、追加したいテスト、再計測手順は[テストカバレッジ調査（2026-10-23）](docs/test-coverage-audit.md)にまとめています。

## リリース配布

`v1.0.0`などのタグをpushすると、[Releaseワークフロー](.github/workflows/release.yml)が全ユニットテストを実行し、Developer ID署名・Appleの公証済みUniversalアプリをZIPにしてGitHub Releasesのドラフトへ登録します。初回に証明書と5項目のGitHub Secretsを設定し、リリースごとにダウンロードしたアプリを確認して公開します。

## 開発用ファイル

| 場所 | 内容 |
| --- | --- |
| [`Sources/MKTownEditor`](Sources/MKTownEditor) | アプリ本体と同梱リソース |
| [`Tests/MKTownEditorTests`](Tests/MKTownEditorTests) | Swiftのユニットテスト |
| [`Sources/MKTownMobile`](Sources/MKTownMobile) | Apple標準コンポーネントで構成したiOS画面 |
| [`Sources/MKTownMobileCore`](Sources/MKTownMobileCore) | iOS版の表示切り替え・Markdownプレビュー解析 |
| [`Support`](Support) | Info.plistとアプリアイコン（Icon Composerの書類。[アプリアイコン](docs/app-icon.md)を参照） |
| [`Tools`](Tools) | CI、アプリバンドルの組み立て、スクリプトのテスト、書類を開くCLI |
| [`Package.swift`](Package.swift) | Swift Packageの構成と依存ライブラリ |
| [`docs`](docs) | 機能ガイドなどの公開ドキュメント |

## ライセンス

[MIT License](LICENSE)。同梱する[Mermaid](Sources/MKTownEditor/Resources/Mermaid-LICENSE.txt)と依存ライブラリの[SwiftMath](https://github.com/mgriebling/SwiftMath)もMIT Licenseです。
コードブロックの色分けには、[swift-tree-sitter](https://github.com/tree-sitter/swift-tree-sitter)（BSD 3-Clause License）、[tree-sitter](https://github.com/tree-sitter/tree-sitter)、[tree-sitter-javascript](https://github.com/tree-sitter/tree-sitter-javascript)、[tree-sitter-typescript](https://github.com/tree-sitter/tree-sitter-typescript)、[tree-sitter-ruby](https://github.com/tree-sitter/tree-sitter-ruby)（いずれもMIT License）を使っています。著作権表示とライセンス全文は[サードパーティのライセンス](docs/third-party-licenses.md)にあります。
