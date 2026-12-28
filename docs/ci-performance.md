# CIの実行時間と短縮策

## 現在の実行条件

[CIワークフロー](../.github/workflows/ci.yml)は通常のPRで次の3ジョブを並列に開始する。いずれも `xcode-27` を使う。

| ジョブ | 検証内容 | ログ |
|---|---|---|
| Script tests and iOS build | Pythonテスト、iOSアプリとテストのコンパイル | `script-tests.log`、`mobile-build.log` |
| Unit tests | Swift Packageのテスト | `unit-tests.log` |
| Release build | Swift PackageのReleaseビルド | `release-build.log` |

Live Text の要否は Script tests and iOS build の冒頭で判定する。PR は仮マージの取り込み先と仮マージ結果、push は更新前後のコミットを比較する。関連変更がある場合、差分を確認できない場合、手動実行時には、このジョブの後に macOS 26 で Live Text を実行する。

### main での重複検証を省く条件

`main` への push 時だけ Linux の Check for verified PR で [Tools/ci_reuse.py](../Tools/ci_reuse.py) を実行する。次の条件をすべて確認できた場合だけ、macOS ジョブを省く。

- GitHub が記録した PR のマージ結果が push 後の `main` と一致し、第1親は push 直前の `main`。第2親がある場合は PR 先端と照合する。squash マージでは GitHub の PR 情報から先端を取得する。
- その PR の `ci.yml` がマージ前に成功した。実行名の `PR #番号 merge SHA` から検証した仮マージを特定し、その両親が push 直前の `main` と PR 先端に一致する。仮マージと実際のマージで Git ツリーの ID も一致する。
- `ci.yml`、`Tools/ci.sh`、`Tools/ci_reuse.py`、`Tools/test-live-text.sh` と SwiftPM・Xcode の両方の `Package.resolved` が変更されていない。

直接 push、複数コミットをまとめた rebase マージ、旧形式の実行名、API エラーなどでは通常の検証を行う。再検証したいときは Actions の CI から **Run workflow** を選ぶ。手動実行は照合を省き、Live Text を含む全検証を実行する。タグで起動する [Release](../.github/workflows/release.yml) は独立している。

## 2026-11-21の並列化とキャッシュ

### 変更前の内訳

変更前は1つのジョブですべてを直列に実行しており、成功した実行は8.7〜14.9分かかっていた。`main`の実行44888904668（592秒）の内訳は次のとおり。

| フェーズ | 時間 |
|---|---|
| SwiftPM依存の取得 | 約164秒 |
| Releaseビルド（`swift build -c release`） | 約119秒 |
| Debugビルド（`swift test`の前段） | 約98秒 |
| Swiftテスト（1177件） | 約85秒 |
| Pythonテスト（94件） | 約59秒 |
| iOSの`build-for-testing` | 約53秒 |

依存の取得が最も長い。tree-sitter本体（約7.7万オブジェクト）と各言語の文法リポジトリを、実行のたびに全履歴ごとクローンしていた。

### 入れた対策

- **ジョブの並列化**: Pythonテスト、Swiftテスト、Releaseビルド、iOSのコンパイルを別々のジョブにした。互いに`needs`を持たせないので、待ち時間は最も長いジョブで決まる。[`Tools/ci.sh`](../Tools/ci.sh)は`python`・`test`・`release`の引数で1段階だけ実行でき、引数なしでは従来どおり全段階を順に実行する。
- **SwiftPM依存のキャッシュ**: `~/Library/Caches/org.swift.swiftpm`を`actions/cache`で保存する。`swift`コマンドと`xcodebuild`はどちらもこのディレクトリのリポジトリを使うので、3つのジョブで同じキーを共有できる。キーは2つの`Package.resolved`のハッシュで、依存を更新したときだけ取得し直す。

`.build`のビルド成果物はキャッシュしていない。チェックアウトのたびにソースの更新時刻が変わり、再利用できる範囲が安定しないためである。

### 注意点

- Pull Requestで作られたキャッシュはそのブランチでしか使えない。`Package.resolved`を変更した直後は、`main`での実行が終わるまで各Pull Requestが一度ずつ取得し直す。
- ジョブを分けたので、ログのアーティファクトは`ci-results-<ジョブ名>`に分かれる。
- ジョブを分けるとランナーの合計利用時間は増える。このリポジトリは公開リポジトリなので課金には影響しない。
- `main`のルールセットは調査時点で必須ステータスチェックを指定していない。指定する場合は現在のジョブ名を確認する。

## 見送った案

- **`swift test --parallel`**: ウィンドウやワークスペースの状態を扱うテストが多く、不安定になるおそれがある。
- **遅いテストの見直し**: `MarkdownRulerWorkspaceTests.testWorkspaceRulerPositionsWhileAppendingAndRemovingBlankLines`（約15秒）と`EditorWorkspacePersistenceTests`（9件で約14秒）が突出している。未着手。

## 実行速度とタスクの開始順に依存して失敗したテスト

PR #162 の CI では、共同編集中に1万8,000文字の文書へ500回入力するテストが9.49秒かかり、8秒の上限を超えた。この時間には差分の計算や文字列の組み立ても含まれるため、全体を計時するだけでは、各入力で文字の木を辿り直したかを判別できない。現在のテストでは、文書の中央に繰り返し入力して表示順を取得するまでの全走査が0回であることを確かめる。最後に明示的に全走査して、記録が1回に増え、キャッシュと同じ順序になることも確認する。[失敗した Unit tests のログ](https://github.com/log5r/mk-town-editor/actions/runs/48596548591/job/149330672955)

同じ実行で、文書統計のテストは5文字の選択範囲を集計するタスクを作り、呼び出し側から直後にキャンセルした。集計が先に終わると、テストが期待する `CancellationError` は発生しない。現在は子タスクが自身をキャンセルしてから全文と選択範囲の集計を呼び出す。走査途中の中断は別に検証し、走査中の3回目のキャンセルチェックでタスクをキャンセルすると、その場でエラーが返ることを確認する。

## 実行時間の調べ方

実行ごとの所要時間は次のコマンドで一覧できる。

```sh
gh run list --limit 20 --json databaseId,conclusion,startedAt,updatedAt
```

ステップ別の時間は`gh run view <実行ID> --json jobs`で得られる。ステップ内の内訳は`gh run view <実行ID> --log`のタイムスタンプから、`Fetching`・`Building for`・`Build complete`・`Test Suite 'All tests'`の各行の時刻差で求める。

## macOSランナーの割り当て失敗と対策案

2026-12-27 17:32（日本時間）までの30日間に作成され、集計時に終了していた [CI](https://github.com/log5r/mk-town-editor/actions/workflows/ci.yml) の実行番号214〜354を調べた。`pull_request` による実行85件と `main` への push による実行56件で、再実行は同じ実行番号にまとめた。集計時に進行中の355は除いた。

### 初回の結果

| 作成時刻（日本時間、各日17:32区切り） | 実行数 | 成功 | ランナー割り当て失敗 | テスト・ビルド失敗 | 同じ参照への後続実行によるキャンセル |
|---|---:|---:|---:|---:|---:|
| 11/27〜12/12 | 73 | 60 | 2（2.7%） | 4 | 7 |
| 12/12〜12/27 | 68 | 38 | 17（25.0%） | 1 | 12 |
| 合計 | 141 | 98 | 19 | 5 | 19 |

初回の失敗24件中19件で、少なくとも1ジョブに GitHub の注釈 `The job was not acquired by Runner of type hosted even after multiple attempts` が付いた。再実行を含めると167試行中33試行、該当ジョブは `xcode-27` 66件と `macos-26` 9件。いずれもランナー名がなく、ステップは0件で、ジョブ作成から900〜903秒で終了した。

[PR #219 の例](https://github.com/log5r/mk-town-editor/actions/runs/52080218215/attempts/1)では iOS と Live Text は成功し、残る3ジョブにこの注釈が付いた。実行中の制限時間を延ばしたり、ステップ内で再試行したりしても、開始前の失敗には効かない。

[PR #218 の初回](https://github.com/log5r/mk-town-editor/actions/runs/51637955846/attempts/1)では5ジョブとも未開始で、[Live Text](https://github.com/log5r/mk-town-editor/actions/runs/51637955846/job/159613234988) には macOS arm64 の容量制約の通知もあった。[GitHub の説明](https://docs.github.com/en/actions/reference/limits#job-concurrency-limits-for-github-hosted-runners)でも混雑時の開始遅延が案内されている。割り当て失敗19件のうち15件は Live Text の追加前から発生していた。GitHub 全体の障害やアカウントの同時実行上限が原因とまでは特定できない。

初回失敗の残り5件は [Release での Swift コンパイラのクラッシュ](https://github.com/log5r/mk-town-editor/actions/runs/46109382555/job/140869274276)1件と、Unit tests の失敗4件（[ページガイド](https://github.com/log5r/mk-town-editor/actions/runs/46167469242/job/141048086202)、[ウインドウ位置](https://github.com/log5r/mk-town-editor/actions/runs/47993490830/job/147231105101)、[処理時間とキャンセル](https://github.com/log5r/mk-town-editor/actions/runs/48596548591/job/149330672955)、[画像認識](continuity-camera.md)）。表はワークフロー全体の結果で分類した。キャンセルされた実行にも[途中で失敗したジョブ](https://github.com/log5r/mk-town-editor/actions/runs/50461583831/job/155702161670)があり、再試行中には[実行開始後の30分制限](https://github.com/log5r/mk-town-editor/actions/runs/50349484078/job/155343533796)にも達していた。

### 待ち時間と再実行

初回成功98件の所要時間の中央値は約7分29秒。割り当て失敗19件のうち10件は同じコミットで再実行して成功し、初回作成から成功までの中央値は約51分、各試行の所要時間だけを合計した中央値は約48分だった。集計時の最終結果だけを見ると成功109件、失敗14件、キャンセル18件になり、再実行で解消した失敗を見落とす。

[PR #216](https://github.com/log5r/mk-town-editor/actions/runs/51384765078) は6回目で成功した。作成から成功まで17時間4分のうち、ランナー待ちと処理を合わせた6試行の合計は1時間23分。5回目には Live Text だけが未開始で、6回目にこれが成功した。次の再実行までの空白をキュー待ちに含めない。

失敗時は最新の PR 先端か確認し、未開始のジョブだけが原因なら [Re-run failed jobs](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/re-run-workflows-and-jobs) を使う。古いコミットの再実行も同じ PR の `concurrency` グループに入る。[PR #218 の新しいコミット](https://github.com/log5r/mk-town-editor/actions/runs/51703402494/attempts/1)では、古いコミットを再実行した際に進行中の Unit tests が取り消された。

### 検証範囲を保って必要なランナーを減らした方法

PR の初回割り当て失敗12件で、このリポジトリの `main` の CI と実行時間が重なった例はなかった。PR の待ち時間とマージ後の重複は分けて評価する。

**Script tests と iOS build を同じ Mac で順に実行する。** 初回成功98件で最後に終わったのは Unit tests が79件、Release build が19件。各実行で Script tests と iOS build のランナー開始から終了までを足すと、中央値は3分52秒で、98件すべてで Unit tests と Release build の長い方を下回った。両ステップの失敗とログを独立して残し、先のステップが失敗しても後を検証する。再実行時は両方をやり直すことになる。iOS は現状どおり `build-for-testing` で、シミュレータでのテスト実行は含まない。

**Live Text を関連変更時と手動実行時に絞る。** [専用スクリプト](../Tools/test-live-text.sh)がコピーする `ImageTextRecognizer.swift` と `ImageTextRecognizerTests.swift`、スクリプト自身、CI 設定の変更時は実行する。macOS 27 でスキップされ得る実画像の認識を macOS 26 で検証する役割は維持する。PR の初回割り当て失敗12件はすべて Unit tests・Release build・Script tests のいずれかでも発生しており、Live Text と iOS の省略だけでは初回の失敗は解消しない。

**成功済みの内容を `main` で再検証する回数を減らす。** push 56件のうち53件が PR マージで、すべてマージ前に PR の CI が成功していた。チェックアウトログから[検証した仮マージコミット](https://docs.github.com/en/actions/reference/workflows-and-actions/events-that-trigger-workflows#how-the-merge-branch-affects-your-workflow)を特定し、GitHub API で取得した Git ツリーの ID を実際のマージ結果と照合した。52件で一致し、[PR #153](https://github.com/log5r/mk-town-editor/pull/153) では途中で `main` に入った [起動スクリプトなどの変更](https://github.com/log5r/mk-town-editor/commit/5090fd8fae717c73b0a94fc32285ee1ccdd857b0)が仮マージに含まれていなかった。

調査時点で `main` に必須ステータスチェックはなかった。直接 push、PR の成功やツリーの一致を確認できない場合、CI 設定変更時、[キャッシュ](https://docs.github.com/en/actions/reference/workflows-and-actions/dependency-caching)更新が必要な依存変更時は検証を残す。一致した52件から CI 設定変更の1件を除くと、重複候補は51件で、`main` の割り当て失敗7件をすべて含む。

| 初回の macOS ジョブを減らす試算 | 削減数 | 残り |
|---|---:|---:|
| 調査時の構成（実行番号344まで4ジョブ、345から5ジョブ） | — | 574 |
| `main` での重複候補51件を除く | 206 | 368 |
| 残る90件で Script tests と iOS build を統合 | 90 | 278 |
| Live Text を関連変更時に限定 | 5 | 273 |

過去の push 56件で、当時のチェックアウトログから新形式の実行名を補って判定を再現した。51件が省略対象になり、残り5件では検証を行う結果になった。表は当時の履歴を使った試算で、照合用の Linux ジョブと再実行は含めない。約52%は macOS ジョブ数の削減率であり、待ち時間や失敗率は変更後に再測定する。

[Tools/test_ci.py](../Tools/test_ci.py) でジョブ構成と Live Text の差分判定、[Tools/test_ci_reuse.py](../Tools/test_ci_reuse.py) でマージ結果の照合と API エラー時の動作を検査する。文書は[相対リンク](ci-configuration-failures.md)と[テーマのコード例](../Tests/MKTownEditorTests/PreviewThemePresetTests.swift)のテスト入力にもなるため、一律には除外しない。

### 割り当て失敗の再調査

実行の最終結果に加え、試行ごとの結論、ジョブのステップ、チェックの注釈を確認する。未開始でも `started_at` に作成時刻が入ることがある。失敗分だけを再実行すると、前回までの成功ジョブが同じ開始時刻のまま次の試行にも載るため、重複して数えない。

```sh
repo=log5r/mk-town-editor
run=52080218215
attempt=1
gh api "repos/$repo/actions/runs/$run/attempts/$attempt" \
  --jq '{conclusion,run_started_at,updated_at}'
gh api "repos/$repo/actions/runs/$run/attempts/$attempt/jobs" \
  --jq '.jobs[] | {id,name,conclusion,runner_name,created_at,started_at,completed_at,steps:(.steps|length)}'
job=161034937136
gh api "repos/$repo/check-runs/$job/annotations" --jq '.[].message'
```
