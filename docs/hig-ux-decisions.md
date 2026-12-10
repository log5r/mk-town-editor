# HIGに沿ったUXの設計判断（#23〜#29、#52、#60〜#62）

Human Interface Guidelinesから外れていたUXを2026-10に直した。各項目の判断、採らなかった案、確認方法をまとめる。

## 新規書類と案内文（#28）

`MarkdownDocument()` は空の本文で始まる。案内文は `EditorTextView.placeholder` として描画するだけで、本文・保存内容・コピー・Undoに入らない。IMEの未確定文字列がある間は描画しない。VoiceOverには `accessibilityPlaceholderValue` で伝える。テンプレートはワークスペースの新規作成シートから選ぶ。

## プレビューの自動更新（#24）

自動更新中は何も表示しない。一時停止中だけ「プレビューは一時停止中 — 最新／未反映の変更あり」と「更新」「再開」を表示する。内部の世代番号は表示しない。切り替えは「表示」メニュー（⌥⌘R、予約リストに追加済み）とツールバーのカスタマイズ項目から行う。別ウインドウのプレビューは `NSWindow` に載せたビューでSwiftUIのシーンではないため、メニューの操作が届かない。そのウインドウには右上に一時停止ボタンを置く。

## シート・パネル・エラー表示（#29）

- 主操作のボタンに `.keyboardShortcut(.defaultAction)` を付ける（正規表現検索の「次を検索」など）。
- 名前変更・移動は1段階にした。「適用」でリンク更新の計画を作り、更新するリンク・確認から外れた書類・上限超過がなければそのまま適用する。確認すべき内容があるときだけ一覧を出して2回目の「適用」を待つ（`WorkspaceFileOperationSheet.appliesWithoutReview`）。
- ファイルパネルは `NSSavePanel.beginAttached` でウインドウのシートとして出す。ウインドウがなければモードレスのパネルにする。サービスメニューの保存（`MarkdownSelectionService`）だけは、エラーを返すポインタが処理の終了までしか有効でないため `runModal()` のままにした。
- ワークスペースのエラーは `WorkspacePresentedError` 1つと `.alert(_:isPresented:presenting:)` 1つで表示する。複数の `String?` を個別のアラートに結ぶと、同時に真になったときに片方が出ない。
- エラーは `WorkspaceErrorQueue.present` で出す（#61）。表示中に別のエラーが起きたら上書きせず待ち行列に入れ、OKで閉じた後に次を出す。同じエラーは1回だけ並べる。閉じてから `advance()` までの間は何も表示していないが、待っているエラーがあれば新しいエラーはその後ろに並べ、起きた順を保つ。上書きにすると、先に起きたエラーを読む前に消えてしまう。閉じた直後に次のエラーを同じ実行ループで設定すると新しいアラートとして出ないおそれがあるため、`advance()` は `DispatchQueue.main.async` で呼ぶ。閉じる処理は `isPresented` のバインディングの1経路だけにし、OKボタンのアクションは空にした。ボタンとバインディングの両方で閉じると、2回目の呼び出しが遅れたときに次のエラーを表示前に消してしまう。
- 「フォルダを記憶できません」（`WorkspaceStore.errorMessage`）も同じアラートで出す（#61）。ストアはすべての書類ウインドウで共有しているので、キーウインドウ（`controlActiveState == .key`）だけがメッセージを受け取り、`clearError()` で消してから待ち行列に入れる。キーウインドウがないときに起きたエラーは、書類ウインドウがキーになった時点で受け取る（`onChange(of: controlActiveState)`）。`controlActiveState` は `WorkspaceStoreErrorReceiver` だけで読み、ウインドウを切り替えるたびに `EditorWorkspace` 全体を再評価しないようにした。
- TSV・CSVの変換失敗のような回復可能な失敗は、`MarkdownEditorModel.showNotice` で数秒間のバナーとVoiceOverのアナウンスにする。

## 分割の仕切り（#25）

`HSplitView` は仕切り位置をバインディングで渡せず、書類ごと・名前付きレイアウトごとに保存した比率を復元できない。そのため比率はSwiftUIの状態のまま、仕切りだけをAppKitの `SplitDividerHandleView` にした。カーソル矩形によるリサイズカーソル、ドラッグ中の強調、ダブルクリックで0.5に戻す操作、`NSAccessibility.Role.splitter` と増減操作を持つ。比率の計算は `EditorSplitSizing.draggedRatio` にまとめ、編集領域が後ろにある配置では符号を反転する。

## 一覧の選択（#26）

サイドバーとパレット系シートの一覧は `List(selection:)` にした。 ファイル一覧は #163 で AppKit の `NSOutlineView` に移し、単一クリックと Return でファイルを開く操作を引き継いだ。[多数のファイルを含むフォルダの展開](folder-windows.md#多数のファイルを含むフォルダの展開)

- 矢印キーは選択を動かすだけ。アウトラインは選択した見出しへ本文を移動するが、フォーカスは一覧に残す（`navigate(to:focusesEditor: false)`）。連続したプレビューは「戻る」の履歴に1件だけ記録する（`NavigationHistory.recordPreview`）。見出しを10個送っても、「戻る」は送り始める前の位置へ1回で戻る。連続かどうかは、起点が直前のプレビュー先と同じかで判定する。途中でエディタのキャレットを動かすと、次のプレビューは新しい連続移動として起点を記録する。
- クリックは行の `activatesOnClick`（`simultaneousGesture` のタップ）で確定する。選択済みの行をもう一度クリックした場合も動く。選択のバインディングはクリックによる変更を無視し、二重に実行しない（`ListKeyboardSelection.isPointerEvent`）。
- Returnは `.contextMenu(forSelectionType:menu:primaryAction:)` の `primaryAction` で確定する。`primaryAction` はダブルクリックでも呼ばれ、タップジェスチャもクリックごとに発火する。このため `primaryAction` はキーボード操作のときだけ実行し（`ListKeyboardSelection.isKeyboardActivation`）、タップは1回目のクリックだけで実行する（`isSingleClick`）。これがないと、ダブルクリックで添付ファイルが2〜3回開く。閉じかけのシートに2回目のクリックが届くことに備えて、パレットには `didSubmit` のガードも置く。右クリックメニューも同じ修飾子に移した。行ごとの `.contextMenu` と併用しない。
- パレット系シートは検索欄にフォーカスを置いたまま `.movesListSelection` の↑↓で選択を動かし、Returnで選択中の候補を開く。候補がなくなったら先頭を選ぶ（`ListKeyboardSelection.resolved`）。
- サイドバーの切り替えは日本語名が省略されないようアイコンにし、名前はツールチップとVoiceOverのラベルにした。

### 結果系シートとインスペクタ（#60）

#26 で残った一覧も `List(selection:)` にした。行の役割で2つの形に分けた。

- 結果へ移動する一覧（プレビュー内検索、フォルダ全体の検索、バックリンク、タグの書類、リンクグラフの書類、タスク、名前付きレイアウト、リンク診断・Markdownの確認・用語の表記、インスペクタの項目）は、クリック（`activatesOnClick`）とReturnで確定する。Returnは共通の `.activatesSelectionOnReturn(_:perform:)` にまとめた。中身は #26 と同じく、`primaryAction` をキーボード操作のときだけ実行する。
- 選択した行を右側に表示する一覧（Gitの履歴・変更ファイル、明示スナップショット）は、選択そのものが操作になる。矢印キーで送るたびに右側が切り替わり、Returnでの確定は置かない。Gitの差分・過去の版とスナップショットの本文は、選択が変わると前の読み込みを取り消し、120ミリ秒待ってから読む。矢印キーを押し続けても行ごとにgitのプロセスやディスクの読み込みを始めず、離れた行の結果やエラーも表示しない。正規表現検索の一致も、選ぶとエディタの該当箇所を選択する。検索パターン欄の↑↓（`.movesListSelection`）でも送れる。この一覧は最初は何も選択しないので、`startsUnselected: true` で↓が1件目、↑が最後を選ぶようにした（パレットは未選択を先頭とみなすため、↓で2件目になる）。
- インスペクタはアウトラインと同じく、矢印キーでは本文を移動してもフォーカスを一覧に残し、クリックとReturnでエディタへ移る。「プロパティを編集…」などの操作はボタンのままにした。タスクの「完了にする」、レイアウトの削除、用語の「移動」「置換」も行内のボタンとして残す。
- 行を開くと閉じるシート（フォルダ全体の検索、バックリンク、タグ、リンクグラフ、タスク、名前付きレイアウト、リンク診断、Markdownの確認、用語の表記）は、パレットの `didSubmit` と同じく、閉じかけのシートに届いた2回目のクリックやReturnを無視する。タグの切り替えやリンクグラフの表示範囲の切り替えでは、一覧から消えた行の選択を外す。
- プレビュー内検索とフォルダ全体の検索の検索欄は改行を入力できる `TextEditor` なので、↑↓はキャレット移動に残し `.movesListSelection` を付けない。結果へはTabで移る。
- 一覧にフォーカスがあるときのReturnは、シートの既定ボタン（プレビュー内検索の「次へ」など）より一覧の `primaryAction` が先に受け取る。実機で、4件の一致の4件目を↓で選んでReturnを押すと4件目へ移動し、続けて「次へ」で1件目へ折り返すことで確かめた（既定ボタンが受け取っていれば、Returnで1件目か2件目へ移る）。

## ツールバー（#23）

ID・名前・シンボル・既定表示の有無を `WorkspaceToolbarItem` にまとめた。既定で表示するのは表示モード、書式（太字・斜体・リンク）、分割配置、別ウインドウのプレビュー、「書き出し・公開」「履歴」「文章ツール」メニューだけ。個別のボタンは「ツールバーをカスタマイズ」から追加できる。`WorkspaceToolbarTests` はシンボルの重複（書式コマンドと表示モードを含む）と、共有を意味する `square.and.arrow.up` の使用を検出する。

### Liquid Glass（2026-11-22）

macOS 26以降では、ツールバーのボタン・メニュー・表示モードのセグメントと帯の描き方を、システムの標準のLiquid Glassに任せる。HIGのとおり、ツールバーの項目に `.buttonStyle(.glass)` や `glassEffect` を自分で重ねない（システムが項目をガラスのカプセルにまとめるため、重ねると二重になる）。

- **ガラスにならなかった原因**：`./start.sh` のビルドは、実行ファイルがSDKの版として14.0を記録しており、AppKitが互換表示で描いていた。ツールバーの不透明な背景は原因ではなかった。`start.sh` でリンクに `-isysroot` を渡して直した（[SwiftPMのビルドがLiquid Glassで描かれない](swiftpm-sdk-version.md)）。SDK 27.2を記録した版では、不透明な背景を指定したままでも項目はガラスのカプセルで描かれた。
- **ツールバーの背景**：方針を `WorkspaceToolbarBackground`（`EditorWorkspace.swift`）に切り出した。macOS 14・15は従来どおり `windowBackgroundColor` の不透明な帯を `.visible` で敷き、紺のエディタと白いプレビューにまたがる1枚の帯にする。macOS 26以降（`.systemGlass`）は背景を指定しない。不透明な色を指定すると、システムが描く半透明の帯とスクロールエッジ効果を色で塗りつぶすと考えられるためである（外した版との見比べは実機では未確認）。適用は `WorkspaceToolbarBackgroundModifier` だけで行う。
- **採らなかった案**
  - 項目ごとの `.buttonStyle(.glass)`、`GlassEffectContainer`、`ToolbarSpacer`、`sharedBackgroundVisibility`：システムが標準で同じまとめ方をするため、重ねる理由がない。グループの分け方を変えたくなったときに `ToolbarSpacer` を検討する。
  - 本文をツールバーの下まで広げて透かす（`ignoresSafeArea` とスクロールビューの `contentInsets`）：エディタとプレビューは `NSScrollView` で、ツールバーにはみ出さないよう `clipsToBounds = true` にしている（`EditorScrollClippingTests`）。下へ広げると、行番号のルーラー、スクロール同期、タイプライタースクロール、ミニマップの座標がすべて上端の余白を考慮する必要があり、実機で確かめられないまま入れるには影響が大きい。紺と白の2色の内容が透けると、帯の左右で色が変わる問題も出る。今回は広げず、帯の下にはウインドウの背景が見える。
  - `scrollEdgeEffectStyle` / `backgroundExtensionEffect`：SwiftUIの `ScrollView` と内容がツールバーの下に入るときに効く。本文を広げない今の構成では効果がないため使っていない。
- **テスト**：`WorkspaceToolbarTests` が、Liquid Glassの有無と方針の対応、実行中のOSでの方針、`EditorWorkspace.swift` が方針を通さずに `toolbarBackground` を指定しないこと、ツールバーに独自のガラスを使わないことを確かめる。
- **実機での確認**：2026-11-22にmacOS 27.2のライト外観で、SDK 27.2を記録したReleaseビルド（バンドルIDを変えたコピー）を起動し、不透明な背景を指定したままの版でプレビュー表示のツールバーがガラスのカプセルで描かれることを見た。修正前（SDK 14.0）の版は従来の見た目だった。不透明な背景を外した版（`.systemGlass`）の見た目、本文のある書類の分割表示、ダーク外観は、画面操作が中断されたため確認していない。

## 設定ウインドウ（#52）

`Settings` を `TabView` のタブ（一般・エディタ・プレビュー・校正・スニペット・拡張・キーボード）に分けた。記録したキーのうち、AppKitが私用領域の文字（U+F700〜U+F8FF）で表す矢印・ファンクション・Home/End・Pageキーは割り当てない。⌘←などをメニューに取られると、エディタの標準のカーソル移動ができなくなる。以前の版で保存した割り当てが、後の版でメニューに固定したキー（⌥⌘Rなど）と重なる場合は、固定のメニュー項目を優先する。設定値はバインディングから直接 `EditorSettingsStore` に書き込み、保存ボタンはない。ショートカットは `ShortcutRecorderView` でキー入力を記録して適用する。保存形式は[キーボードショートカットの割り当て方針](keyboard-shortcuts.md#記録したキーの保存形式52)を参照。行番号は `AppEditorSettings.showsLineNumbers` から `EditorLayoutOptions` を通じて `rulersVisible` に反映する。

### ショートカットの記録（#62）

押した組み合わせは `pendingChord` に保留し、すべての修飾キーを離した時点（`flagsChanged`）で適用する。修飾キーのないキーは `keyUp` で適用する。AppKitは⌘を押している間のキーの `keyUp` を送らないため、`keyUp` だけに頼ると⌘の組み合わせが確定しない。修飾キーを押したまま別のキーを押すと保留中の組み合わせを置き換えるので、押し間違いを離す前に直せる。記録中は押している修飾キーを「⌥⌘…」のように表示し、VoiceOverには `accessibilityValue` で伝える。Esc・Delete・修飾キーなしのTabは押した時点で処理する。離す前に欄からフォーカスが外れたら、保留中の組み合わせは捨てる。修飾キーを押したまま別のウインドウやアプリへ移ると、離したときの `flagsChanged` が届かない。そのためウインドウがキーでなくなった時点（`NSWindow.didResignKeyNotification`）でも捨て、後で無関係なキーを離したときに古い組み合わせを適用しないようにした。記録を始めた時点で押している修飾キーは `NSEvent.modifierFlags` から読む。

## 書類を開いたときの表示

Finderでダブルクリックした書類は、読むために開くことが多い。設定の「一般」>「書類を開いたときの表示」（`AppEditorSettings.documentOpeningMode`）で、保存済みの書類の新しいウインドウをどの表示で始めるかを選ぶ。

| 選択肢 | 動き |
| --- | --- |
| 常にプレビュー（既定） | 開き方にかかわらずプレビューで始める。書類ごと・フォルダ既定・アプリ既定のモードが編集・分割でも同じ |
| 前回の表示 | 書類ごとの保存済みモード、フォルダ既定、アプリ既定（`.split`）の順で決める。この設定ができる前と同じ |

この設定を持たない以前の保存データは `nil` として読み込み、`effectiveDocumentOpeningMode` で既定の「常にプレビュー」として扱う。

### 判定の仕組み

開き方（Finder、`open -a`、ファイル > 開く、最近使った項目、アプリ内の `openDocument`、実行ファイルへの引数、`mktown-open`、状態復元）は見分けない。ウインドウ（`EditorWorkspace`）と設定だけで決める。

1. `EditorSessionMode` がウインドウごとの `@State` として、保存しない一時的な表示モード（上書き）を持つ。
2. 最初の `onAppear` で `open(opening:usesSavedMode:)` を一度だけ呼び、「常にプレビュー」ならプレビューを上書きにする。ウインドウが再び現れても（`onAppear` がもう一度呼ばれても）上書きし直さない。
3. `onAppear` より前のフレームでも、`resolve` は `open` と同じ結論を返す。編集ペインが一瞬作られることはない。
4. 表示モードを変更すると `select()` で上書きを外し、選んだモードを従来どおり書類ごとのモードとして保存する。

上書きの対象外：

- 名称未設定の書類（`fileURL` がない）。アプリ既定のモードで始める。保存してURLが付いても、名前の変更や移動でURLが変わっても、ウインドウはすでに開いているので切り替えない。
- すでに開いている書類を開き直した場合。ウインドウが前面に出るだけで、新しい `onAppear` は起きない。
- 開いた直後に編集表示へ切り替える要求がある場合：`mktown-open --line`（`DocumentLinkNavigation.pendingLines`）と、フォルダ全体の検索結果・バックリンク・タスク一覧・ブックマークから別の書類の位置へ移る操作（`pendingPosition`）。`hasPendingEditorPosition(for:)` が真なら上書きせず、保存済みモードで描画したあと、従来どおり `mode.wrappedValue = .editor` で編集表示にしてその行・位置へ移動する。プレビューは挟まない。
- 名前付きレイアウトの適用で開く書類。`WorkspaceLayoutActivation` が開く予定の書類を `isOpening(_:)` で答え、ウインドウは `applyWorkspaceLayout` が保存したレイアウトのモードで始める。ウインドウが現れた時点か、開いているウインドウにレイアウトを適用した時点で `finishOpening(_:)` を呼び、後の通常の開き方に影響させない。開けなかった書類の予定は、次のレイアウト適用で置き換わるまで残る。

書類内リンクの見出しへの移動やタスクの切り替えは、もともと表示モードを変えない。新しいウインドウでは、プレビューのまま見出しへスクロールする。

### 判断

- **プレビューは保存しない**：書類ごとの `DocumentDisplayState.mode` には書き込まない。「前回の表示」へ戻したとき、利用者が最後に選んだモードがそのまま使われる。
- **開き方を見分けない**：最初は、Launch Services経由で開いた書類だけをプレビューにする方式を試した。2026-11-21の実機での観察では、SwiftUIの `DocumentGroup` はFinderなどから渡されたファイルURLを自前のアプリケーションデリゲートで開き、`NSApplicationDelegateAdaptor` の `application(_:open:)` へ渡さなかった（Appleの公式ドキュメントには記載が見つからず、Developer Forumsに同種の報告がある）。`kAEOpenDocuments` のApple Eventハンドラを `AEGetEventHandler` と `AEInstallEventHandler` で包めば検出できた。ただし、AppKitがハンドラを登録するタイミングは文書化されていない。実行ファイルへの引数ではイベント自体が届かなかった。どちらもOSの文書化されていない動きに依存するため、ウインドウと設定だけで決める現在の方式に置き換えた。ファイル > 開くや最近使った項目から開いた書類もプレビューになることは、利用者に了承を得ている。
- **状態復元**：終了時に表示していたモードでウインドウを戻すため、`@SceneStorage`（旧形式の移行用 `editorMode` とは別のキー）に表示モードを保存する方法を試した。2026-11-21に `-NSQuitAlwaysKeepsWindows YES` で起動した実験用のコピーで確かめたところ、ウインドウは復元されたが、復元されたウインドウの `onAppear` の時点で値は空だった。そのため採用せず、復元されたウインドウも通常の開き方と同じに扱う（「常にプレビュー」ならプレビュー）。本文が空の名称未設定ウインドウは状態復元の対象から外している（[起動のたびに名称未設定ウインドウが増える問題](untitled-window-accumulation.md)）。

### 確認

- `EditorSettingsTests` で、既定値、保存と読み込み、この設定がない以前の保存データを既定値で読み込めることを確かめる。
- `DocumentOpeningModeTests` で、`EditorSessionMode` の判定（最初のフレームからプレビュー、選んだモードが戻らない、再表示で上書きし直さない、「前回の表示」と名称未設定は保存済みモード、行・位置の要求やレイアウトの書類は上書きしない）、`hasPendingEditorPosition(for:)`、`WorkspaceLayoutActivation` の開く予定の扱いを確かめる。
- `EditorWorkspacePersistenceTests` は `EditorWorkspace` を実際に表示して、次を確かめる。
  - 保存済みモードが編集の書類が「常にプレビュー」ではプレビューで開き、保存済みモードは変わらない。
  - 開いたウインドウで編集表示に切り替えると、編集のまま保存される。
  - 「前回の表示」では保存済みモードで開く。
  - 行の要求があると編集表示で開く。
  - 名前付きレイアウトの書類はレイアウトのモードで開く。
  - 名称未設定の書類は影響を受けない。

  `NSHostingController` では `onAppear` が最初のレイアウトの中で動くため、`onAppear` より前のフレームを返す処理だけを外しても、これらのテストは通る。
- 2026-11-21に、バンドルIDだけを変えたReleaseビルドで次を確認した。表示モードは `System Events` でツールバーの表示モードのラジオボタンの `value` を読んだ。
  - 「常にプレビュー」（既定）では、`open -a`、最近使った項目、ファイル > 開く、`line` のない `mktowneditor://open`、実行ファイルへの直接引数、状態復元のどれも、保存済みモードが編集・分割の書類をプレビューで開いた。
  - ツールバーで編集に切り替えると編集のまま保存され、開いたまま `open -a` で開き直しても編集のままだった。
  - `line` 付きの `mktowneditor://open` は編集表示で開き、フォーカスは `AXTextArea` にあった。
  - 新規書類は分割で開いた。
  - 設定画面の「書類を開いたときの表示」は既定で「常にプレビュー」を表示した。「前回の表示」を選ぶと保存され、保存済みモードが編集・分割の書類はそれぞれ編集・分割で開いた。
- Finderでのダブルクリックそのもの、Dockへのドロップ、アプリ内のクイックオープンやサイドバーからの `openDocument`、名前付きレイアウトの適用、名前を付けて保存・名前の変更は、実機では確認していない。

## 実機での確認方法

ユニットテストに加え、`./start.sh` で起動したアプリをAppleScriptとCGEventで操作して確認した。

- キー入力は `System Events` の `keystroke` / `key code` で送り、エディタのキャレット位置は `AXTextArea` の `AXSelectedTextRange` で読む。
- `System Events` の `click at` は実際のマウスイベントにならず、SwiftUIのタップジェスチャや一覧の選択が反応しない。クリックは `CGEvent(mouseEventSource:mouseType:mouseCursorPosition:mouseButton:)` を `cghidEventTap` へ送る小さなSwiftプログラムで行う。
- 画面の確認は `screencapture -x -R x,y,w,h` でウインドウの範囲だけを撮る。
- 入力ソースが日本語入力のとき、`keystroke "foo"` は未確定文字列になる。検索欄の文字は `set value of text area ... to "foo"` で設定すると、SwiftUIのバインディングにも反映される。一覧の行の選択状態は `selected of every row of outline 1 of ...` で読める。
- 同時に起きたエラーの待ち行列（#61）は、一時的に2件のエラーを起動時に出すコードを入れて確認した。1件目をReturnで閉じると2件目が新しいアラートとして表示され、2件目をOKボタンのクリックで閉じるとシートが残らないことを `count of sheets` で確かめた。
