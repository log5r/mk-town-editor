# MKTownEditor 開発ガイド

## 実装とレビュー

- UI は Apple の [Human Interface Guidelines](https://developer.apple.com/design/human-interface-guidelines) に従う。表示文言を変えたら対象 OS の[文字列カタログ](docs/localization.md)も更新する。
- `Sources/` や `Tests/` でファイルを追加・移動・削除したら、[Swift Package](Package.swift) と [Xcode](docs/xcode-project-structure.md) で対象ターゲットのファイル構成を確認する。
- 不具合の調査では症状や型名で [docs/](docs/) を検索し、関連する記録を参照する。修正後は他の呼び出し元・状態遷移・処理経路にも同じ原因が残っていないか検索して確認する。
- 新機能には動作を検証するテストを、不具合修正には回帰テストを追加する。実装後は差分をレビューする。

## ユニットテスト

作業中は関連テストに絞ってよい。完了前にリポジトリ直下で全ユニットテストを実行する。対象は[開発スクリプト、Swift Package](README.md#テスト)、[iOS 専用テスト](docs/iphone-duo-support.md#検証)の3系統。UI テストは必要な場合に限る。

```bash
bash Tools/run-logged.sh test bash Tools/ci.sh python
bash Tools/run-logged.sh test swift test --force-resolved-versions
bash Tools/run-logged.sh test xcodebuild -project MKTownEditor.xcodeproj \
  -scheme MKTownEditorMobile -destination 'platform=iOS Simulator,name=iPhone Duo' \
  test CODE_SIGNING_ALLOWED=NO
```

1つが失敗しても残りのコマンドを実行する。今回の変更による失敗は修正して再検証し、未解決の失敗や未実施の検証は理由とともに報告する。

## AIエージェントのビルド・テストログ

- `xcodebuild`、`swift build`、`swift test`、ビルドを伴うスクリプトやツールには `bash Tools/run-logged.sh build`（テストは `test`）を前置する。
- [run-logged.sh](Tools/run-logged.sh) は実行ごとに全ログを `.build-logs/` に保存し、`xcsift` の整形結果、終了コード、保存先を表示する。未整形の全ログは出力もコミットもしない。
- 詳細を調べるときは `Full log` のパスを `log` に設定し、`xcsift -f toon -w < "$log"` で再解析する。情報が足りない場合や `xcsift` がない場合は `rg` などで必要箇所だけを読む。
- Python テストで `xcsift` が `incomplete` と表示したら、終了コードとログ末尾の `unittest` の結果を確認する。

## ドキュメント

- [README.md](README.md) に概要、起動方法、基本操作、開発・テスト手順をまとめる。詳細は `docs/` に分けて相対リンクで参照できる。
- 再利用できる調査結果、設計判断、不具合の原因と検証方法は `docs/` の Markdown または HTML に記録する。公開資料は Git で管理し、`docs-local/` はローカルの比較・参照用に使う。
