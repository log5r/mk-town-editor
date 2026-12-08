# フォルダを独立したウインドウで開く

macOS版では、フォルダごとに専用のウインドウを開く（Issue #157）。この記録は、その構成、設計判断、前提にしたAppKit・SwiftUIの振る舞い、検証の方法と残る制約をまとめる。利用方法は [README](../README.md#基本操作) を参照。

## 以前の問題

- すべての書類ウインドウが1つの `WorkspaceStore` を共有していた。フォルダを選び直すと、すべてのウインドウのルートが変わった。2つのフォルダを同時に扱えなかった。
- 書類のウインドウが1つもないと、フォルダを開けなかった。メニューの項目が書類ウインドウの中のビューに依存していたためである。
- ターミナルからフォルダを指定すると、名称未設定の書類を作り、そのサイドバーにファイル一覧を表示していた。
- フォルダのツリーから開いた書類は、SwiftUIの `openDocument(at:)` で別のウインドウになった。

## 構成

| 型 | 役割 |
| --- | --- |
| `WorkspaceWindowCoordinator` | アプリに1つ。フォルダを開く操作（ファイルメニュー、ワークスペースメニュー、サイドバー、最近使ったフォルダ、CLI）と、ツリーなどから書類を開く操作がすべて通る。正規化したルートのパスごとに `WorkspaceFolderSession` を持つ。CLIの要求が書類ウインドウより先に届くことがあるため、`ExternalDocumentOpenAppDelegate` が保持する |
| `WorkspaceFolderSession` | 開いているフォルダ1つ分。専用の `WorkspaceStore`（ルート、索引、ファイル監視、セキュリティスコープ）、書類がないときに表示するホームウインドウ、フォルダの書類ウインドウ（弱参照）を持つ |
| `WorkspaceOpenDocumentRegistry` | すべてのストアで共有する。開いている書類、未保存のバッファー、読み取り専用の状態、操作中のロックを持つ |
| `WorkspaceFolderLibrary` | 最近使ったフォルダ（UserDefaultsのキー `workspaceRecentFolders`、最大10件）、フォルダごとの最後の書類の相対パス、旧版のブックマークの引き継ぎ |
| `WorkspaceFolderHomeView` | ホームウインドウの中身。ファイルツリーと「書類を選択」「新規Markdown書類…」を表示する |

ルートの正規化は `WorkspaceFolderLibrary.normalized`（シンボリックリンクの解決と標準化）で行う。同じフォルダをシンボリックリンク経由で指定しても、同じセッションを使う。

## 設計判断

### ルートごとのストアと共有の書類登録

ツリー、索引、ファイル監視、選択、セキュリティスコープはフォルダの寿命に合わせるため、セッションごとにストアを分けた。フォルダAのツリー、ファイル名で開く、フォルダ全体の検索・置換にはAのファイルだけが出る。

一方、1つのファイルの編集内容はアプリ全体で1つにする。単独のウインドウで編集中の書類を、そのファイルを含むフォルダから開いた場合や、親と子の両方のフォルダを開いている場合にも、内容が分岐しないようにするためである。このため、開いている書類と未保存のバッファー、読み取り専用の状態とロックは `WorkspaceOpenDocumentRegistry` に置き、すべてのストアが参照する。非表示のタブの書類も、閉じるまで登録を保つ。

### 書類はDocumentGroupの書類のまま、標準のウインドウタブにまとめる

書類は従来どおり `DocumentGroup` の `NSDocument` として開き、フォルダのウインドウはAppKitの標準のウインドウタブ（`addTabbedWindow(_:ordered:)`）でまとめる。自動保存、Undo、保存確認、バージョンの扱いはAppKitの書類管理に任せたままにできる。書類ごとに別のウインドウなので、タブを切り替えても未保存の本文、Undo履歴、カーソル位置はそれぞれのウインドウに残る。

- フォルダのウインドウからフォルダ内の書類を開くと、`openDocument(withContentsOf:display: false)` と `makeWindowControllers()` でウインドウを作り、セッションに加える（`attach`）。最初の書類はホームウインドウの位置と大きさを引き継ぎ、ホームウインドウを隠す。2つ目以降は前面のタブグループに加えて選択する。
- 単独のウインドウや別のフォルダで開いている書類を開いた場合は、そのウインドウをこのフォルダのタブに移す。元のフォルダに書類が残らなければ、元のフォルダはホームウインドウに戻る。移したウインドウが元のフォルダのタブだった場合は、元のタブグループからも外す。このフォルダに書類があれば `addTabbedWindow` がタブを移し、書類がなければ（最初の書類）`NSWindowTabGroup.removeWindow(_:)` で外してから単独で表示する。
- ⌘O、Finder、CLIでファイルとして開いた書類は、フォルダ内のファイルでも単独のウインドウで開く。開き方で所属が変わると、利用者が予測できないためである。
- 自動のタブ化と「すべてのウインドウを結合」で、同じフォルダのウインドウだけがまとまるよう、セッションごとに `tabbingIdentifier` を設定する。

### 所属はウインドウごとに決める

書類ウインドウの所属は、ウインドウがどのセッションのメンバーかで決める。ビューは `WorkspaceWindowResolver` でホストのウインドウを調べ、そのセッションのストアと `workspaceFolderSession` を環境に渡す。ウインドウがわかる前は、書類のURLを含むセッションで代用する。

タブバーの「+」で作った名称未設定の書類や、利用者がドラッグで加えたタブは、そのフォルダのタブグループに入った時点でメンバーにする。ウインドウがメインになったとき（`didBecomeMainNotification`）と、その直後の処理で `followTabGroup(of:)` を呼び、タブグループのメンバーを調べる。

### ホームウインドウ

書類がないときは、`NSHostingController` で作ったホームウインドウを表示する。フォルダを開くだけではディスクにファイルを作らない。空のフォルダでも「新規Markdown書類…」から最初のノートを作り、同じウインドウのタブとして開ける。

ホームウインドウの内容領域は1080×640ptにした（`WorkspaceFolderSession.homeContentSize`）。ファイルサイドバーを表示した書類ウインドウの幅は約1030ptなので、最初の書類がホームウインドウの枠を引き継いでも幅が変わらない。

### 閉じる操作の解釈

| 操作 | 結果 |
| --- | --- |
| ⌘W、タブの×、「閉じる」 | その書類だけを閉じる。最後の書類を閉じると、同じ位置にホームウインドウを表示する |
| 書類ウインドウのタイトルバーの赤いボタン | タブグループ全体が閉じる。最後のタブが閉じた時点でフォルダを終え、ホームウインドウを残さない |
| ホームウインドウの赤いボタン | フォルダを終える |
| ファイル > フォルダを閉じる | 変更のある書類の保存確認をすべて済ませてから、フォルダの書類を閉じてフォルダを終える。確認を1つでも取り消すと何も閉じない |

赤いボタンとそれ以外は `WorkspaceWindowCoordinator.isRedCloseButton(_:)` で区別する。`NSApp.currentEvent` が左ボタンのmouseUpで、位置がイベントのウインドウの閉じるボタンの枠内にあれば赤いボタンとみなす。選択していないタブが閉じるときも、イベントのウインドウは選択中のタブである。プログラムからの `close()` は無関係なイベントを伴うため、種類と位置の両方を確認する。

「フォルダを閉じる」は2段階で処理する。まず、確認が必要な書類（`isDocumentEdited` か `hasUnautosavedChanges`）ごとに、編集した書類のタブを選択してから `canClose(withDelegate:shouldClose:contextInfo:)` で標準の保存確認を出す。利用者がどれか1つを取り消すと、そこで止める。この時点ではどの書類も閉じていないため、フォルダは閉じる前と同じ状態で残る。確認が必要な書類がなくなったら、フォルダの書類をすべて閉じてフォルダを終える。変更のない書類には確認を求めない（下の「前提にしたAppKit・SwiftUIの振る舞い」を参照）。

確認の表示中も、利用者はほかの書類を編集でき、フォルダに書類が加わることもある。このため、答えが届くたびにフォルダの書類を読み直し、確認が必要な書類がなくなるまで繰り返す。確認中にフォルダに加わった書類、確認を省いた後で編集された書類、保存した後で再び編集された書類も確認する。ただし、同意した後も変更が残る書類（「保存しない」を選んだ書類）は、変更を捨てることに同意したものとして、その後に編集されても再び確認しない。確認が必要な書類がないことを確かめてから閉じ終えるまでの間は処理を中断しないため、閉じる時点の書類はすべて、変更がないか、変更を捨てることに同意済みである。以前は最初に読んだ一覧の書類だけを確認していたため、確認中に加わった書類や編集された書類を確認せずに閉じ、未保存の変更を失うおそれがあった（PR #159 のCodexのレビュー）。

「フォルダを閉じる」は1つのフォルダで同時に1つだけ実行する。保存確認の表示中にもう一度選ぶと、何もせずに `false` を返し、実行中の処理が結果を決める。AppKitは `canClose` のデリゲートを保持しないため、確認を受け取るオブジェクト（`CloseConfirmation`）は自分の答えが届くまで自身を保持する。以前は1つの変数に入れていたため、2回目の操作がその変数を置き換えると最初のデリゲートが解放され、最初の処理が終わらなくなっていた（PR #159 のCodexのレビュー）。確認の表示中に赤いボタンやホームウインドウでフォルダが終わった場合は、待っている処理をその時点で終える。後から届く答えは無視する。

フォルダを終える（`WorkspaceFolderSession.end()`）と、ファイル監視とセキュリティスコープのアクセスを手放し、ホームウインドウを閉じ、`--wait` で待っているCLIに知らせる。

### メニューは操作中のウインドウのフォルダに向ける

メニューのコマンドは `@FocusedObject` でキーウインドウのストアを受け取る。ホームウインドウと書類ウインドウの両方が `focusedSceneObject(store)` と `focusedSceneValue(\.closeFolderAction, …)` を設定する。フォルダに属さないウインドウがキーのときは、ファイル名で開く、フォルダ全体の検索・置換、フォルダを閉じるを使えない。

「フォルダを開く…」のパネルは1つだけ表示する。パネルの表示中にもう一度選ぶと、新しいパネルを作らずに表示中のパネルを前面に出す（`WorkspaceWindowCoordinator.chooseFolder()`）。

⌥⌘Oはファイルメニューの「フォルダを開く…」に割り当てた。ワークスペースメニューの同じ項目にはショートカットを付けない。1つのショートカットは1つのメニュー項目にしか割り当てられないためである。

### 最近使ったフォルダと最後の書類

- フォルダを開くと、ストアがアクセスを開始した後に `WorkspaceFolderLibrary.record` でブックマークを作る。セキュリティスコープ付きのURLからブックマークを作るためである。
- 「最近使ったフォルダ」（`openRecent`）は、ブックマークが古ければ移動先を開き、ブックマークを作り直す。最後の書類の記録は残す。解決できなければ記録されたパスを利用不可として開き、ブックマークは書き換えない。理由は [ワークスペースのルートが読めないときの記録](workspace-root-unavailable.md#古いブックマーク) を参照。
- 書類ウインドウがメインになるたびに、その書類のルートからの相対パスを記録する。フォルダを開き直すと、その書類がまだあれば開き、なければホームウインドウを表示する。
- 同じ名前のフォルダは、区別できるまで親フォルダの名前を加えてメニューに表示する（例: 「Notes — p2」と「Notes — p1」）。
- 「フォルダを選び直す…」（`reselectFolder`）は、選んだフォルダをこのセッションのルートにする。同じフォルダを選ぶとアクセスを取り直す。選んだフォルダのセッションが既にあれば、そのウインドウを前面に出す。

旧版のブックマーク `workspaceFolderBookmark` は、最近使ったフォルダが空のときに1度だけ先頭の項目として引き継ぐ。旧版のキーは削除しない。旧版のアプリに戻したときに、そのフォルダを開けるようにするためである。`WorkspaceStore` は起動時にこのブックマークを開かなくなった。

### ターミナルからの要求

`mktown-open <フォルダ>` は、メニューと同じ `openFolder(at:activates:)` を通る。同じフォルダが開いていれば、そのウインドウを使う。`--background` では `activates: false` を渡し、アプリを前面に出さず、キーウインドウも変えない。フォルダの要求はCLIの応答用ディレクトリを伴う場合だけ受け付ける。

CLIへの「opened」は、フォルダの最初のウインドウを表示した後に書き込む（`WorkspaceFolderSession.openingTask`）。`--wait` はフォルダの書類ではなく、フォルダの終わりを待つ（`onEnd`）。最後の書類を閉じてもホームウインドウが開いたままなので、待機を続ける。詳細は [ターミナルから書類を開く処理](terminal-document-open.md) を参照。

## 前提にしたAppKit・SwiftUIの振る舞い

macOS 27.0.1、Xcode 27.2で、アプリ内の試作と実機の操作で確認した（2026-12-08）。仕様として文書化されたものではなく、観察結果である。

- `NSWindowTabGroup.removeWindow(_:)` は、選択していないタブも選択中のタブも外す。外したウインドウは単独で表示され、残ったタブの枠は変わらない。`tabbingIdentifier` が同じままでも、表示し直したときに元のグループへ自動では戻らなかった（システムの「タブで開く」設定が既定の場合）。グループのタブに `setFrame` しても、そのウインドウの枠だけが変わり、ほかのタブは動かなかった。
- `addTabbedWindow` は、`openDocument(withContentsOf:display: false)` と `makeWindowControllers()` で開いたDocumentGroupのウインドウをタブにまとめる。`tabbingIdentifier` が異なるウインドウもまとめ、別のグループのウインドウは移動する。独自に設定した `tabbingIdentifier` は保たれる。
- タブの切り替え、`orderOut`、最小化では `onAppear`・`onDisappear` が呼ばれない。非表示のタブも登録が残り、本文、Undo、カーソル位置を保つ。実際に閉じた場合は、`willCloseNotification` が `onDisappear` より先に届く。
- タイトルバーの赤いボタンは、グループのすべてのタブを閉じる（選択していないタブが先）。⌘W、`performClose`、タブの×は1つのタブを閉じる。
- 通常の `NSHostingController` のウインドウで設定した `.focusedSceneValue` はメニューのコマンドに届く。`.focusedValue` は届かないことがある。このウインドウでは `.navigationTitle` がタイトルに反映されない。
- 書類ウインドウのサブタイトルは、`NSWindow.subtitle` に設定しても表示されない。`.navigationSubtitle` で設定すると表示される。
- 最後に表示していたウインドウを閉じてもアプリは終了しない。`orderOut` したウインドウは残るが、ウインドウメニューには出ない。
- `canClose(withDelegate:shouldClose:contextInfo:)` はSwiftUIの書類でも使える。保存済みで編集した書類は確認なしで自動保存し、名称未設定の書類は保存パネルを出して、取り消すと `false` を返す。
- 編集していない書類の `canClose` は、別のウインドウに自動修正の候補（`NSCorrectionPanel`）が出ている間、次のクリックかキー入力まで応答しない。メニューからでも、マウスでメニューを選んでも同じだった。
- タブバーの「+」で作ったウインドウは、タブグループに入る前にメインになる。`didBecomeMainNotification` の時点では、まだ元のタブグループに入っていない。
- ウインドウが表示された後でフォルダに加わると、同じ更新で設定した `NavigationSplitView` の列の表示状態が元に戻る。次のメインキューの処理で設定し直すと残る。
- ファイルサイドバーを表示した書類ウインドウの既定の幅は約1030ptである。

## つまずいた点

- **閉じたウインドウを強参照するとクラッシュする。** ビューの状態が `NSWindow` を強参照すると、閉じたウインドウがビューのグラフを通して残る。同じファイルを開き直すと `NSToolbar` の `_insertNewItemWithItemIdentifier` で `NSInternalInconsistencyException` になった。ツールバーの識別子が書類のURLから作られるためである。`WorkspaceWindowResolver` は `HostWindowReference`（弱参照）を通してウインドウを読み、セッションも書類ウインドウを弱参照で持つ。
- `orderOut` はウインドウをタブグループから外す。このため、書類のないときの表示をタブにせず、タブグループに入らない別のホームウインドウにした。
- 選択していないタブの `isVisible` は `false` を返す。`--background` の要求で書類を背面に表示するかどうかは、`isVisible` に加えてタブグループのウインドウ数で判断する（`attach`）。
- 閉じたウインドウの `tabGroup` は `nil` である。閉じる処理の中ではタブグループを使わず、赤いボタンかどうかはイベントから判断する。
- SwiftUIは `showWindows()` の後で書類ウインドウの枠を調整する。フォルダの書類は `showWindows()` を呼ばず、`attach` で枠を設定してから `makeKeyAndOrderFront` で表示する。
- **ツリーの選択が開いた書類に残る。** ツリーから書類を開くと、新しいタブが開いた後も元のタブのツリーがその書類を選んだままだった。開いた後に選択を解除し、元のタブに戻ったときにはそのタブの書類を示すようにした。
- **重なり合うフォルダの最初の書類が元のフォルダに戻る。** フォルダAのウインドウでタブになっている書類を、Aの下位フォルダBの最初の書類として開くと、以前はセッションの所属だけを移し、ウインドウはAのタブグループに残っていた。ホームウインドウが表示されていない場合（前回の書類を開くとき）も同じだった。そのウインドウがメインになると、タブグループに従ってAに戻り、Bには書類がなくなった（PR #159 のCodexのレビュー）。所属を移すときは、AppKitのタブグループも合わせて移す。
- **「+」のタブがフォルダに加わらない。** `didBecomeMainNotification` の時点ではタブグループに入っていないため、次にメインになるまでフォルダのメンバーにならなかった。同じ処理を現在の処理の後にもう一度行う。サイドバーの表示も同じ理由で設定し直す。
- **「フォルダを閉じる」が止まる。** 別のウインドウに自動修正の候補が出ていると、編集していない書類の `canClose` が応答せず、次のクリックまで閉じなかった。編集していない書類は確認せずに閉じる。
- Foundationの `resolvingSymlinksInPath` は、存在するパスに限り先頭の `/private` を取り除く。`/tmp` や `/var` の下のフォルダでは、正規化したルートとファイルのパスが一致しない場合がある（残る制約を参照）。

## 検証

### 単体テスト

`WorkspaceWindowCoordinatorTests` は `Dependencies` を差し替え、実際の `NSWindow` と `NSDocument` で次を確認する。

- 同じフォルダを開き直すとセッションとウインドウを再利用する（`testOpeningTheSameFolderAgainReusesItsSessionAndWindow`）。2つのフォルダのファイルが分かれ、片方を閉じても他方の監視が続く（`testTwoFoldersKeepSeparateFilesAndEndingOneLeavesTheOtherMonitoring`）。フォルダを開くだけではファイルを作らない（`testOpeningAFolderWritesNothingIntoIt`）。
- フォルダの書類はタブになり、それ以外は単独のまま（`testDocumentsOfTheFolderBecomeTabsAndOthersStayStandalone`）。別のフォルダの書類は移動し、元のフォルダはホームウインドウに戻る（`testDocumentFromAnotherFolderMovesAndLeavesItsHomeWindow`）。別のフォルダのタブだった書類は、移動先の最初の書類になる場合も、前回の書類として開く場合も、移動先にタブがある場合も、元のタブグループから外れ、メインになっても元のフォルダに戻らない（`testFirstDocumentTakenFromAnotherFoldersTabsLeavesItsTabGroup`、`testLastDocumentTakenFromAnotherFoldersTabsLeavesItsTabGroup`、`testDocumentTakenFromAnotherFoldersTabsJoinsTheFolderTabs`）。タブグループに加わったウインドウをメンバーにする（`testWindowJoiningAFolderTabGroupIsAdopted`、`testTabThatBecomesMainBeforeJoiningTheGroupIsAdopted`）。
- 閉じたウインドウを生かし続けない（`testFolderResolverDoesNotKeepAClosedWindowAlive`）。
- 最後の書類を閉じると同じ枠でホームウインドウに戻る（`testClosingTheLastDocumentReturnsToTheHomeWindowAtItsFrame`）。赤いボタンでフォルダを終える（`testRedCloseButtonClosingTheTabGroupEndsTheFolder`）。フォルダを閉じる操作（`testCloseFolderClosesItsDocumentsAndEndsTheSession`、`testCloseFolderAsksOnlyEditedDocumentsAndShowsThemFirst`、`testCancellingAnyConfirmationClosesNothingAndAgreeingClosesEverything`、`testClosingTheFolderEndsASheetLeftOnItsHomeWindow`）。確認の表示中に重ねて閉じても1回しか確認せず、取り消した後は閉じ直せること、確認の表示中にフォルダが終わると待っている処理も終わること（`testCloseFolderWhileAConfirmationIsUpAsksOnceAndCanBeRetriedAfterCancelling`、`testEndingTheFolderWhileAConfirmationIsUpFinishesTheWaitingClose`）。確認中に加わった書類、確認を省いた後で編集された書類、保存した後で再び編集された書類も確認し、「保存しない」に同意した書類は1回だけ確認すること（`testDocumentJoiningWhileAnotherIsAskedIsAskedToo`、`testUnchangedDocumentEditedWhileAnotherIsAskedIsAskedToo`、`testDocumentEditedAgainAfterSavingIsAskedAgain`、`testDocumentThatAgreedToDiscardItsChangesIsAskedOnce`）。表示中のパネルがあるときに2つ目を開かない（`testChoosingAFolderWhileItsPanelIsUpOpensNoSecondPanel`）。
- 最後の書類の再表示と削除時のホームウインドウ（`testLastDocumentIsReopenedAndADeletedOneFallsBackToTheHomeWindow`）、最近使ったフォルダの順序・選び直し・移動・削除・メニュー名（`testRecentFoldersFollowTheOrderOfOpening`、`testReselectingAFolderRekeysTheSession`、`testReselectingTheSameFolderRestartsAccess`、`testStaleRecentFolderOpensTheMovedFolderAndRefreshesItsBookmark`、`testRecentFolderThatWasDeletedOpensUnavailableAndKeepsItsBookmark`、`testRecentFolderMenuTitlesTellSameNamedFoldersApart`）。
- CLIの要求がメニューと同じセッションを使い、終わりまで待つこと、`--background` で前面に出ないこと、応答先のない要求を拒否すること（`testTerminalFolderRequestSharesTheMenuSessionAndWaitsForItsEnd`、`testBackgroundFolderRequestDoesNotActivateOrTakeTheKeyWindow`、`testFolderRequestWithoutATerminalReplyIsRejected`）。

ウインドウの枠を比べるテストは、画面の可視領域に収まる枠を使う。はみ出した枠のウインドウは前面に出すときにAppKitが可視領域の内側へ移すため、CIの画面（1024×768）では値が変わる。2026-12-08に、固定の枠（x: 240、幅: 820）を使ったテストがCIだけで失敗した。

`WorkspaceFolderLibraryTests` は記録の重複除去と上限、最後の書類がルートの外を指さないこと、古いブックマークの作り直し、読めない項目の読み飛ばし、旧版のブックマークの引き継ぎ（移動・削除の場合を含む）を確認する。`WorkspaceMultipleRootsTests` は、共有の登録を通した未保存バッファー・読み取り専用・ロックの共有、ストアごとのファイル一覧、閉じたストアが更新を公開しないこと、`WorkspaceStore` が旧版のブックマークを開かないことを確認する。`WorkspaceFileSidebarTests` は、ツリーの展開の共有、単独のウインドウのサイドバーが最近使ったフォルダを示すこと、ホームウインドウからの最初のノートの作成を確認する。

### アプリでの確認（2026-12-08、macOS 27.0.1）

別のバンドルIDのDebugビルドを、同梱の `mktown-open` とともに実行して確認した。

- ウインドウがない状態から⌥⌘Oで空のフォルダを開き、ディスクにファイルを作らずに「書類を選択」を表示した。「新規Markdown書類…」で作った書類を同じウインドウで編集・保存できた。
- フォルダAとBが別のウインドウで開き、Aのホームウインドウからのファイル名で開く・検索にはAのファイルだけが出た。Aをメニュー、最近使ったフォルダ、CLIで開き直してもウインドウは増えなかった。Bを閉じた後も、シェルで追加したファイルがAのツリーに出た。
- クリックと矢印キー＋Returnで書類がタブとして開き、タブを切り替えても未保存の本文、Undo、カーソル位置が残った。単独のウインドウで編集中の書類をツリーから開くと、編集内容ごとフォルダのタブに移った。添付ファイルは既定のアプリで開いた。
- ⌘Wで最後の書類を閉じると同じ枠のホームウインドウに戻った。2つのタブのウインドウの赤いボタンでフォルダが終わり、ホームウインドウは残らなかった。「+」で作った編集中の名称未設定のタブがあるフォルダを閉じると保存パネルが出て、キャンセルでフォルダが開いたまま残った（この確認は書類を1つずつ閉じていた時点のもの。確認を先にすべて行う2段階の処理に変えた後は、単体テストで確認した）。シートの表示中に閉じても問題なかった。
- 単独のウインドウがキーのときはフォルダのコマンドとフォルダを閉じるが使えず、フォルダのホームウインドウ・書類ウインドウがキーのときはそのフォルダに対して動いた。
- 再起動後に最近使ったフォルダから開くと前回の書類が開き、その書類を削除するとホームウインドウを表示した。閉じている間に移動したフォルダは移動先で開き、削除したフォルダはアクセスできない理由を表示して、作り直した後の「再試行」で同じウインドウに戻った。旧版のブックマークだけを設定した状態で、そのフォルダが最近使ったフォルダと単独のウインドウのサイドバーに出た。
- CLIの `--background` は前面のアプリとキーウインドウを変えず、`--wait` は書類を閉じてホームウインドウに戻っても待ち続け、フォルダを閉じると終了した。
- ファイル > 名称変更…やシェルでの移動の後も、書類はフォルダのタブに残り、ツリーで選択された。最初の書類はホームウインドウと同じ大きさで開き、サブタイトルにフォルダ名が出た。

## 残る制約

- 「すべてを閉じる」（⌥⌘W）では、フォルダが1回で閉じない場合がある。書類を開いていたフォルダは、書類のウインドウが閉じてホームウインドウに戻る。その時点で表示していたホームウインドウは閉じ、そのフォルダは終わる。利用者には、書類を開いていたフォルダのホームウインドウが残って見える。もう一度⌥⌘Wを押すと、残ったホームウインドウも閉じてフォルダが終わる。
- 最後の書類の記録は、書類の名前変更・移動にすぐには追従しない。記録は書類ウインドウがメインになったときに更新するため、名前を変えた後にそのウインドウがもう一度メインになるまでは古いパスのままになる。その間にフォルダを閉じて開き直すと、前回の書類ではなくホームウインドウが表示される。
- 起動時にフォルダのウインドウを復元しない。AppKitは書類ウインドウとそのタブグループを復元するが、フォルダへの所属は復元しない。利用者には、前回の書類ウインドウがタブのまとまりごと戻るが、どのフォルダにも属さない単独のウインドウとして扱われ、サイドバーにフォルダのツリーが出ないように見える。フォルダは「最近使ったフォルダ」から開き直す。
- ホームウインドウには、タスク、タグ、添付ファイルの確認のボタンがない。利用者は、フォルダの書類を1つ開いてから、そのウインドウのサイドバーで使う。
- ⌘O、Finder、CLIでファイルとして開いた書類は、開いているフォルダ内のファイルでも単独のウインドウで開く。利用者には、フォルダのタブではなく別のウインドウとして表示される。フォルダのタブにするには、そのフォルダのツリーから開く。
- `/tmp` や `/var` の下のフォルダでは、ファイル名で開くの候補に相対パスではなく「ws/Alpha/a.md」のようにルートの上の階層を含むパスが表示される。サイドバーの名前変更・移動は、確定しても何も変わらず、エラーも表示されない。Foundationの `resolvingSymlinksInPath` が、存在するパスに限って先頭の `/private` を取り除くため、ルートとファイルのパスの正規化が一致しないことが原因である。この問題はIssue #157の変更より前からあり、この変更では直していない。
