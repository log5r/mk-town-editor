# macOS 版でスクリプトを使う

## 選択範囲の英小文字を大文字に変える

1. 「スクリプト」→「スクリプトフォルダを開く」を選びます。初回は `~/Library/Application Support/MKTownEditor/Scripts` が作成されます。
2. その中に `01) 整形` フォルダを作り、次の内容を UTF-8 のテキストファイル `02) 大文字 [ctrl+opt+u].sh` に保存します。

   ```sh
   #!/bin/sh
   # @input selection
   # @output replace
   LC_ALL=C tr 'a-z' 'A-Z'
   ```

3. ターミナルでファイルに実行権限を付けます。

   ```sh
   chmod u+x "$HOME/Library/Application Support/MKTownEditor/Scripts/01) 整形/02) 大文字 [ctrl+opt+u].sh"
   ```

4. エディタで `hello` を選択し、「スクリプト」→「整形」→「大文字」を選びます。項目が見つからない場合は「スクリプトを再読み込み」を選びます。
5. 初回はファイルの場所と内容を確認して「実行」を選びます。選択した文字が `HELLO` に変わります。⌘Z で元に戻せます。

ファイルとフォルダは Finder と同じ自然順で並びます。先頭の数字と `)` はメニューには表示しません。ファイル名の末尾で拡張子の前に半角スペースと `[ctrl+opt+u]` を付けると、⌃⌥U で実行できます。修飾キーは `cmd`、`ctrl`、`opt`、`shift` で、`cmd` または `ctrl` が必要です。最後のキーは半角英数字 1 文字です。アプリの予約キー、設定済みの編集コマンド、先に登録したスクリプトと重なる場合は、メニューから実行してください。

## 入力と出力

先頭のコメントに `@input` と `@output` をそれぞれ 1 回まで書けます。実行ファイルは 1 行目に使うインタープリタを指定します。Python や Ruby も、Mac にインストールしたインタープリタのパスを指定して利用できます。入力は UTF-8 の標準入力、出力は UTF-8 の標準出力です。

| 指定 | 動作 |
| --- | --- |
| `@input selection`（既定） | 選択した原文を渡す。選択が空なら空文字列を渡す |
| `@input document` | 未保存の変更を含む原文全体を渡す |
| `@input none` | 入力を空にする |
| `@output replace`（既定） | 選択範囲を置き換える。選択が空ならカーソル位置に挿入する |
| `@output insert` | 選択範囲の先頭またはカーソル位置に挿入する |
| `@output append` | 本文の末尾に追加する |
| `@output newDocument` | 出力を新規書類で開く |
| `@output discard` | 出力を破棄する |

入力と出力は独立に指定できます。たとえば、文書全体の変換結果を元の書類と見比べるには `@input document` と `@output newDocument` を使います。末尾の改行も出力に含まれます。選択範囲を使う操作では、選択箇所を 1 つにしてください。プレビュー表示では原文側に記録した選択範囲を使います。

AppleScript の場合は、テキスト形式の `.applescript` または `.scpt` ファイルに保存します。実行権限は不要です。次の例は入力を `on run` の引数リストの先頭から取り出し、かぎ括弧で囲んで返します。

```applescript
-- @input selection
-- @output replace
on run argv
    return "「" & (item 1 of argv) & "」"
end run
```

## 実行の中止とエラーの確認

「スクリプト」→「スクリプトを中止」で実行を止められます。「実行ログを表示」で直近の実行結果、終了コード（シグナル終了時はその番号）、標準エラー出力を確認できます。ログはアプリ内のメモリに保持します。

実行時間は 30 秒、標準出力は 32 MiB、標準エラー出力は 1 MiB が上限です。上限超過、中止、終了コードが 0 以外の場合、標準出力を UTF-8 として読めない場合は、途中までの出力も反映しません。実行中に書類を閉じたり、本文や選択範囲を変えたり、読み取り専用にしたりすると、元の書類への反映を中止します。スクリプト自身が行ったファイル操作や外部への送信は、中止や「取り消す」では元に戻せません。

## 書類を開いたときや保存したときに実行する

先頭のコメントに `@event open` または `@event save` を追加し、`@output discard` を指定します。たとえば、保存時にエディタの原文を UTF-8 で数えたバイト数をログに出すには次のスクリプトを使います。

```sh
#!/bin/sh
# @input document
# @output discard
# @event save
wc -c >&2
```

まずメニューから手動で実行し、確認画面で自動実行のチェックボックスをオンにします。自動実行の対象はファイルに対応する書類です。保存には自動保存も含まれます。アプリでは一度に 1 本ずつ実行します。同じ書類とスクリプトの保存処理が複数回待機した場合は、最新の入力だけを使います。「スクリプトを中止」で待機中の処理も取り消します。

自動実行を止めるには「スクリプト」→「自動実行の許可をすべて取り消す」を選びます。ファイルの場所や内容が変わった場合も、改めて許可するまで自動実行しません。

## AppleScript と JXA から書類を操作する

Xcode または `./start.sh` で作成したアプリを起動します。スクリプトエディタの「ファイル」→「用語説明を開く」で MKTownEditor を選ぶと、利用できるコマンドとプロパティを確認できます。Swift Package の実行ファイルを直接起動する `swift run` では用語辞書を利用できません。

次の例は、手前の書類で最初の「下書き」を選択し、「原稿」に置き換えます。

```applescript
tell application "MKTownEditor"
    set d to front document
    if find text d matching "下書き" then
        set selection of d to "原稿"
    end if
    get line number of d
end tell
```

JavaScript for Automation（JXA）では、次のように全件を置き換えてから 1 行目に移動できます。

```javascript
const d = Application("MKTownEditor").documents[0]
const count = d.replaceText({matching: "下書き", using: "原稿"})
d.goToLine({at: 1})
count
```

| AppleScript の表記 | 値や動作 |
| --- | --- |
| `text of d` | 書類の原文全体。代入すると全文を置換 |
| `selection of d` | 選択文字列。代入すると選択範囲を置換 |
| `selection range of d` | 0 から数えた UTF-16 の開始位置と長さのリスト。例は `{0, 5}` |
| `line number of d`、`line text of d` | 選択開始位置の行番号（1 から）と改行を除いた行の内容。どちらも設定可能 |
| `path of d` | 未保存なら空文字列。新規の `.md` ファイルの絶対パスを設定すると別名で保存し、元のファイルは残る |
| `find text d matching "abc"` | 最初の一致箇所を選択し、一致の有無を返す |
| `replace text d matching "abc" using "xyz"` | すべての一致箇所を置換し、件数を返す |
| `go to line d at 3` | 3 行目の先頭へ移動 |
| `export d to "/tmp/result.html"` | 新規ファイルに Markdown、プレーンテキスト、HTML を書き出す。元の書類のパスは変わらない |

検索・置換では大文字と小文字を区別し、検索語を文字通りに扱います。読み取り専用の書類でも検索、移動、新規ファイルへの書き出しができます。

## 実行権限と App Sandbox の制約

現在の macOS 版は App Sandbox を有効にしていません。メニューに登録できるのは、専用フォルダ内に利用者が置いた本人所有の UTF-8 ソース（最大 1 MiB）です。隠しファイル、シンボリックリンク、バイナリの実行ファイルやコンパイル済みの AppleScript は対象外です。開いた書類やワークスペースからスクリプトを自動登録することはありません。

初回と変更後の実行時には、画面で確認した内容を実行ごとの非公開の一時フォルダへコピーして実行します。作業ディレクトリもこの一時フォルダです。許可は元ファイルのパスと内容の SHA-256 に対応し、スクリプトが別途呼び出すプログラムや読み込むファイルは確認の対象外です。ファイルの変更やネットワーク通信も可能なので、呼び出し先を含めて信頼できるスクリプトだけを実行してください。ほかのアプリとの自動化では macOS が別途許可を求める場合があります。

配布版の Hardened Runtime では、[Apple Events の権限](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.automation.apple-events)と[使用目的の説明](https://developer.apple.com/documentation/bundleresources/information-property-list/nsappleeventsusagedescription)を設定しています。スクリプトがほかのアプリを操作する際、macOS は対象のアプリごとに確認します。許可した内容は「システム設定」→「プライバシーとセキュリティ」→「オートメーション」で変更できます。

App Sandbox を有効にする場合は、[子プロセスの権限](https://developer.apple.com/library/archive/documentation/Miscellaneous/Reference/EntitlementKeyReference/Chapters/EnablingAppSandbox.html)に制限があるため、現在の一時コピーと `Process` による実行方式をそのまま利用できるとは限りません。Apple が用意する [NSUserUnixTask](https://developer.apple.com/documentation/foundation/nsuserunixtask) と [NSUserAppleScriptTask](https://developer.apple.com/documentation/foundation/nsuserapplescripttask) は、サンドボックスの外で利用者のスクリプトを実行します。この方式ではスクリプトを [Application Scripts フォルダ](https://developer.apple.com/documentation/foundation/filemanager/searchpathdirectory/applicationscriptsdirectory)に置く必要があり、サンドボックス内のアプリはそのフォルダに書き込めません。移行する場合は、実行前の内容確認と中止・時間制限の方法も再検討が必要です。
