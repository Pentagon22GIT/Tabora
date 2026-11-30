# セキュリティ

ウィンドウの誤操作、プレビュー画像の漏えい、削除範囲、署名、配布物に関する脆弱性は、公式リポジトリの「Security → Report a vulnerability」から非公開で報告してください。対象の版とエディション、必要な権限、最小限の再現手順、影響を記載してください。窓のタイトルや画像、鍵、個人の連絡先は公開Issueに掲載しないでください。

## 配布物の確認

公式版のBundle IDは `dev.pent.Tabora` です。公式版はTabora専用の自己署名証明書を使います。ZIPのSHA-256を同じリリースのチェックサムと照合し、展開後は対応するソースのルートで次を実行してください。

```zsh
./Scripts/verify-official.sh '/Applications/Tabora.app'
```

インストール前は引数に展開先を指定できます。このスクリプトは構成済みの証明書、Bundle ID、版、ビルド番号、アーキテクチャ、署名、同梱リソースを検査します。照合に使う設定は信頼できるソースから取得してください。Community版は別のBundle IDでアドホック署名されます。

[脅威モデル](Documentation/THREAT_MODEL.md)・[安全上の不変条件](Documentation/SECURITY_INVARIANTS.md)・[プライバシー](PRIVACY.md)
