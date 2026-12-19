# 多言語対応

この文書はTaboraのアプリ内localizationの対象、初期言語決定、適用境界、resource構成、Release監査手順を定義します。README、CHANGELOG、`Documentation/`などの開発文書は日本語を正本とし、多言語化の対象外です。

## 対応言語

| 言語 | resource identifier | 初回判定の代表例 |
| --- | --- | --- |
| 日本語 | `ja` | `ja`, `ja-JP` |
| English | `en` | `en`, `en-US` |
| 한국어 | `ko` | `ko`, `ko-KR` |
| 简体中文 | `zh-Hans` | `zh`, `zh-Hans`, `zh-CN`, `zh-SG` |
| 繁體中文 | `zh-Hant` | `zh-Hant`, `zh-TW`, `zh-HK`, `zh-MO` |

初回起動時は`Locale.preferredLanguages`の先頭要素だけを評価します。未対応言語、値を取得できない場合、不正な保存値は日本語へfallbackします。決定した値は`UserDefaults`の`appLanguage`と`AppleLanguages`へ保存し、以後はmacOSの言語順やアプリ更新によって自動変更しません。

## インストーラーと署名移行

- 本体とインストーラーは `TaboraInstallKit.DistributionLanguage` で言語を解決します。公式インストーラーは公式版の保存値を読み取り、未設定ならシステムの先頭言語を参照します。プレビュー版は公式版の設定を参照しません。
- インストーラーで明示的に選んだ言語だけを、新規配置または更新直後の起動引数で渡します。これは選択の初期値です。初回設定の保存済み進捗や再開中の移行手順、通常起動の言語は上書きしません。
- 署名移行の開始画面で「次へ」を押すと選択した言語を保存します。以降の権限案内と本体に反映し、言語のために再起動しません。macOS自身が表示する許可ダイアログやシステム設定の言語はOS側が決めます。

## Resourceとsource of truth

- `Sources/Tabora/Resources/<language>.lproj/Localizable.strings`がアプリ内表示の正本です。
- `Sources/Tabora/Resources/<language>.lproj/InfoPlist.strings`がAccessibilityと画面収録の権限説明を提供します。
- key集合とformat placeholderは5言語で完全一致させます。選択言語の翻訳が解決できない場合は日本語resourceへfallbackし、日本語resource自体の欠落はtestとOfficial package検証で防ぎます。
- 文脈に合うmacOS標準の表現を優先し、単語単位の直訳より操作結果と安全上の意味を一致させます。format placeholder、改行、単位、ショートカット記号は原文の意味を維持します。
- Swift sourceへ新しい利用者向け表示literalを直接追加せず、`L10n.text`または`L10n.format`を使用します。

対象には設定、メニューバー、Alert、sheet、非modal panel、Snap / Assist / Resize overlay、App Constraint、Mission Control Proxy / reservation shadow、権限説明を含みます。debug-only log、symbol、永続key、URL、Bundle ID、開発文書は翻訳しません。

設定ボタンは `guide.open`（システム設定を開く）、初回の見出しは `guide.control`（ウィンドウの操作を許可）で共通です。手順の設定名は `WindowControlPermissionText.nameKey(for:)` が選びます。macOS 26以前は「アクセシビリティ」、27.0〜27.2は「デバイスの制御」、27.3以降は「システムとアプリの保護の上書き」です。各言語の訳は `guide.access`、`guide.device`、`guide.override` にあります。表示名を変更するときも、ウィンドウ操作の権限と設定URLは別に検証してください。

## 言語選択と再起動境界

言語選択は設定の「一般」に置き、各項目をその言語自身の名称で表示します。選択を変えた時点ではアプリ全体を書き換えず、適用ボタンだけを選択先の翻訳へ即時更新します。これにより現在の言語を読めない利用者も適用操作を識別できます。

適用時は次の境界を守ります。

1. 現在と同じ言語なら何もしない。
2. App Constraintの明示計測中ならlocalized alertを表示し、計測もprocessも中断しない。
3. 実行元が`.app` bundleでない場合、またはrelaunch helperを起動できない場合は保存せず終了しない。
4. helperを起動できた後だけ選択を保存して同期し、現在processを正常終了する。
5. helperは親processの終了を最大15秒確認し、終了後に同じbundle pathを`/usr/bin/open -g`で一度だけ開く。期限内に終了しなければ再起動しない。
6. 次回起動で保存済み言語を一度だけ読み、全UIを同じ言語resourceから構築する。

この経路はwindow placement、group、resize、Recovery、Mission Control migration stateを移行・再生しません。通常のアプリ終了と新規起動の境界を使用します。

## 追加・変更時の監査

- 「ガイド」の項目追加時は `GuideSection` の分類、`GuideTopic`、5言語の `operations.<項目>`、`operations.<項目>.detail` を対応させます。関連リンクには既存の設定名や操作名を使います。実演内のメニューでは項目名を線で表すため、描画用の翻訳は不要です。初回完了ボタン、アプリ別の `apps.disable.*` と無効数表示も明暗両方で幅を確認します。
- すべての利用者向け文字列の生成点を`rg`で再走査し、menu、Alert、panel、overlay、accessibility label、権限説明を確認する。
- `LocalizationTests`で初回mapping、初回だけの保存、不正値の日本語修復、5言語のkey集合、placeholder、InfoPlist key、Swift sourceの日本語literal不在を確認する。
- `Package.swift`、Community / Official build、Official verificationが5つの`.lproj`と両`.strings`をbundleへ含めることを確認する。
- 各言語でcold launch、設定全カテゴリ、メニュー、Snap / Assist / Resize、App Constraint、Mission Controlのpopup / overlayを実機確認する。
- 言語選択時に適用ボタンだけが即時翻訳され、適用後に同じappが一度だけ再起動し、全表示と権限説明が選択言語になることを確認する。
- 計測中の拒否、helper起動失敗、未対応言語、不正な保存値が既存処理を中断せず日本語または現在processへ安全に収束することを確認する。

新しい言語や文字列を追加するReleaseでは、翻訳だけでなく同じkey / placeholder / packaging / runtime surface監査をRelease条件とします。

## 初回案内とお知らせ

「ウィンドウの重なりを防ぐ」の説明は、最小サイズの役割（`guide.minimum`）と、候補以外のアプリの追加方法（`guide.presets`）に分けています。追加先の表記はサイドバーの `settings.category.constraints` に合わせます。表示候補は環境によって変わるので件数を固定しません。権限の選択と手動追加の説明（`guide.allow`、`guide.add`）には `%@` で実行中のアプリ名を渡します。

macOS 26以降の初回セットアップでは、選んだ言語ですぐにガイドを再描画します。中断時は選択言語を進捗に保存し、任意機能とサイズ制約を確定した時点でアプリ全体に適用します。画面収録のために再起動しても選択言語を引き継ぎます。この段階ではウィンドウ操作controllerを開始していないため、通常設定からの言語変更と異なり再起動しません。重要な案内の改訂通知と設定からの読み返しでは、現在の表示言語を使い、言語設定や権限を保存し直しません。

「Taboraのご案内」は、利用規約や契約への同意ではなく、お礼と機能・プライバシー・権限・ライセンス・特許に関する開発方針の説明です。5言語ともこの位置づけを維持し、更新案内を閉じることを拒否や同意と表現しません。削除失敗の説明もアプリの表示言語に合わせ、対象とOSのエラーコードを表示します。

案内の改訂番号はアプリの版番号と独立しています。署名移行ガイドの表示は導入履歴から判定し、重要な案内の表示履歴とは分けて管理します。

重要な案内の内容を変更した場合は `AppInformationNotice.currentRevision` を更新します。アプリのversion/build、改行、レイアウト、意味を変えない翻訳修正では更新しません。翻訳の意味が変わる修正は再案内が必要か判断します。表示履歴は全言語共通の `viewedAppInformationRevision` で、言語変更だけを再表示の条件にしません。
