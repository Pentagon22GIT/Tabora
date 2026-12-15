# セキュリティ

ウィンドウの誤操作、プレビュー画像の漏えい、削除範囲、署名、配布物に関する脆弱性は、公式リポジトリの「Security → Report a vulnerability」から非公開で報告してください。対象の版とエディション、必要な権限、最小限の再現手順、影響を記載してください。窓のタイトルや画像、鍵、個人の連絡先は公開Issueに掲載しないでください。

## 配布物の確認

公式配布では、Tabora本体、Tabora Installer、DMGを同じDeveloper ID Application証明書で署名します。Appleの公証結果が `Accepted` となったDMGにチケットを添付し、検証してから配布します。署名には開発者名とチームIDが含まれます。

### ダウンロードしたファイルの確認

[公式リリース](https://github.com/Pentagon22GIT/Tabora/releases/latest)から同じ版のDMGと `.sha256` を取得します。両方を保存したフォルダで、以下の `X.Y.Z` を版番号に置き換えて実行してください。

```zsh
shasum -a 256 -c Tabora-X.Y.Z.sha256
codesign --verify --strict Tabora-X.Y.Z.dmg
spctl -a -t open --context context:primary-signature Tabora-X.Y.Z.dmg
```

最初のコマンドはDMGが公開されたチェックサムと一致するかを確認します。続くコマンドは署名を検証し、Gatekeeperの判定を表示します。検証に失敗した場合は起動せず、ダウンロード元とファイル名を確認してください。対応するソースのコミットは同じリリースの `release-manifest.json` に記載しています。

### 更新対象の確認

公式版のBundle IDは `dev.pent.Tabora`、インストーラーは `dev.pent.Tabora.installer` です。インストーラーは更新前に対象の場所と識別子、署名を確認します。Developer ID署名ではAppleの信頼チェーン、証明書の種類、チームIDを照合します。以前の自己署名版には `Config/OfficialSigning.plist` に記録した証明書の照合値を使います。

Community版は別のBundle IDでアドホック署名され、公式版の更新対象には含まれません。署名を確認できても、ウィンドウ操作や画面収録の許可はmacOSで別途確認します。

[脅威モデル](Documentation/THREAT_MODEL.md)・[安全上の不変条件](Documentation/SECURITY_INVARIANTS.md)・[プライバシー](PRIVACY.md)
