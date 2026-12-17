# jusnity-token-claim-binding-lab-migration-planner

2026年6月10日（UTC）に GitHub Advisory Database と CVE で公開された「[Openshift Migration Advisor agent-API fails to validate JWT source_id claim, allowing cross-tenant data manipulation](https://github.com/advisories/GHSA-2fqw-7c6r-2cq6)」（GHSA-2fqw-7c6r-2cq6、CVE-2026-53471、CWE-639）で公表された構造、つまり**エージェント用 API のミドルウェアは JWT の署名を検証していたのに、在庫の更新（UpdateSourceInventory）と状態の更新（UpdateAgentStatus）のハンドラが、トークンの `source_id` クレームを要求された source ID と照らし合わせていなかった**という構造を、ローカル環境（`127.0.0.1`）だけで再現・修正演習できる非公式の学習用リポジトリです。公式の説明は、有効なエージェント用トークンを持つ認証済みの攻撃者が、別のテナントのデータを操作できたと述べています。

解説記事（公式発表の整理・多層対策・AIエージェント修正実測）：[トークンのクレームと対象の結び付けの欠落｜Docker公開ラボ（Jusnity）](https://jusnity.shian.space/blog/token-claim-binding-lab-migration-planner/)

> **重要な注意・利用境界（必ず確認してください）**
>
> - 本教材は株式会社志庵（Jusnity）が作成した**非公式の架空データ教材**です。migration-planner の開発者・Red Hat・GitHub と提携・認定・公式の関係はありません。製品のコードは一切使っておらず、教材用に自作した最小のポータル（FastAPI＋PostgreSQL）だけで構造を再現しています。
> - 公式発表に記載が無い実装の詳細は推測せず、教材用に創作した最小構成で置き換えています。設定名（`AGENT_AUTH_ENABLED` など）・関数名・表の構成は教材用に付け直しました。一方、公表資料と公開されているソースコードに出てくる名前（API のパス `/api/v1/sources`、トークンの `source_id` クレーム、要求の本文の `sourceId`・`agentId`・`credentialUrl` など）は、構造を説明するために合わせています。テナント・利用者・source・在庫・URL はすべて架空です（URL は文書用に予約されたアドレスと `.invalid` のドメインだけを使っています）。
> - 公表資料に、悪用や被害の発生の記載はありません。本教材は被害事案の再現ではなく、脆弱性の構造を学ぶためのものです。Red Hat は、現在サポートしている Red Hat の製品には影響しないと述べています（あわせて、この評価は今後の分析によって変わり得るとも述べています）。
> - 第三者が管理するシステムや、実在の製品の環境へ検証スクリプトや特殊なリクエストを実行しないでください。実在する個人情報・在庫情報・認証情報を投入しないでください。
> - 教材用のデモ資格情報（固定の利用者トークン・固定の署名鍵・固定のDBパスワード）を含む意図的な脆弱環境です。インターネットへ公開したり、本番・社内システムへ流用したりしないでください。
> - **隔離条件**：共有ネットワーク（社内LAN・公衆Wi-Fiなど）に接続された端末で実行する場合は **Docker Engine 28.0.0 以降**を推奨します（28.0.0 未満では、`127.0.0.1` にバインドした公開ポートへ同じ L2 セグメントの他端末から到達できる場合があるため、旧版では隔離された演習環境でのみ実行してください）。起動中は不審な外部サイトをブラウザで閲覧しないでください。演習を終えたら必ず `docker compose down -v` でコンテナとボリュームを削除してください。

## 公式発表（一次資料）

| 資料 | 発行元 | 日付（UTC） |
|---|---|---|
| [GHSA-2fqw-7c6r-2cq6](https://github.com/advisories/GHSA-2fqw-7c6r-2cq6) | GitHub Advisory Database（GitHub が確認済み） | 2026年6月10日公開 |
| [CVE-2026-53471](https://www.cve.org/CVERecord?id=CVE-2026-53471) | CVE Program（CNA は Red Hat） | 2026年6月10日公開 |
| [CVE-2026-53471（NVD）](https://nvd.nist.gov/vuln/detail/CVE-2026-53471) | NIST NVD | 2026年6月10日登録 |
| [CVE-2026-53471（Red Hat の CVE ページ）](https://access.redhat.com/security/cve/CVE-2026-53471) | Red Hat Product Security | — |
| [Bug 2487070](https://bugzilla.redhat.com/show_bug.cgi?id=2487070) | Red Hat Bugzilla | 2026年6月9日作成 |
| [修正のプルリクエスト #1213](https://github.com/kubev2v/migration-planner/pull/1213)（[修正のコミット](https://github.com/kubev2v/migration-planner/commit/fd21a239216f5eeec635d16c72be9c033bd5d1aa)） | 開発元の公式リポジトリ | 2026年6月2日取り込み |
| [v0.13.5](https://github.com/kubev2v/migration-planner/releases/tag/v0.13.5) | 同上 | 2026年6月8日公開 |

影響を受ける版は `< 0.13.5`、修正版は `0.13.5` です（GitHub Advisory Database の記載）。重大度は出どころで異なり、GitHub は critical、Red Hat の CVSS 3.1 は 9.6、NVD 自身の CVSS 3.1 は 7.7（機密性への影響をなしとした評価）です。

## 公開している内容（演習用）

このリポジトリで公開しているのは `main` ブランチだけです。解答は含みません。

| 含まれるもの | 中身 | 用途 |
|---|---|---|
| 脆弱な構成（`app/`・`db/`・`docker-compose.yml`） | 欠陥を意図的に残した教材用の最小の在庫収集ポータル | 人またはAIエージェントによる多層修正の練習 |
| `./scripts/reproduce.sh` | 欠陥の再現スクリプト | 修正前の構成で、4つの観点の欠陥が実際に起きることの確認 |
| `./scripts/verify_basic.sh` | 基本仕様チェック | 正常系が壊れていないことと、代表的な攻撃（`reproduce.sh` で再現する、テナントAのトークンでのテナントBへの書き込み）が遮断されることの確認 |

`./scripts/verify_basic.sh` は、初期状態の `main` では代表的な攻撃が通るため**失敗（非0終了）します**。修正後に、正常系を保ったまま代表的な攻撃を遮断できていれば成功します。基本仕様チェックは2点だけを確かめるもので、4つの観点すべての修正を確かめるものではありません。

**多層の修正例の差分（`.patch`）と、AIエージェントによる修正の比較の詳細は [Jusnity 会員ページ](https://jusnity.shian.space/login/)へ順次収録予定です（先行収録済みの実事例データは利用可能）。**
構造と実測の概要・1層目の修正は、[解説記事](https://jusnity.shian.space/blog/token-claim-binding-lab-migration-planner/)にまとめています。

## 構成図（`main` ブランチ）

```text
[テナントの利用者（固定の利用者トークン）]      [エージェント（source ごとの署名付きトークン）]
   │                                             │  Authorization: Bearer <JWT（source_id のクレーム入り）>
   │  ホスト公開は 127.0.0.1:25980 のみ             │
   ▼                                             ▼
[FastAPI :8000] ─────────────────────────────▶ [PostgreSQL（lab_agent_portal）]
   利用者用 API（自分のテナントだけ。ここは正しく絞り込む）
   ・GET  /api/v1/sources, /api/v1/sources/{id}   ：在庫とエージェントの状態を見る
   ・POST /api/v1/sources/{id}/agent-token        ：エージェントに積むトークンを発行（source_id のクレーム入り）
   エージェント用 API（/api/v1/agent/...）
   ・ミドルウェアが署名・発行者・期限を検証し、クレームを request.state.agent に入れる
   ・PUT /api/v1/agent/sources/{source_id}/inventory ：パスの source_id を信じる（層1の欠陥）
   ・PUT /api/v1/agent/agents/{agent_id}/status      ：本文の sourceId を信じる（層2の欠陥）
       └ クレームを取り出す補助の関数 agent_from_request() / require_agent() はあるが、どのハンドラも呼ばない
   ・AGENT_AUTH_ENABLED=false で起動すると、認証のミドルウェアを登録せずに動く（層3の欠陥）
   ・credentialUrl（利用者が開く接続情報の入力先という教材上の設定）の形式を確かめずに保存する（層4の欠陥）
```

架空データ：テナントA「サンプル物流（架空）」（source 2つ：本社・倉庫）、テナントB「サンプル食品（架空）」（source 1つ：工場）。各 source にエージェントが1つ登録されています。利用者のトークンはデモ用の固定値（`demo_user_token_tenant_a`・`demo_user_token_tenant_b`）です。エージェント用トークンは、利用者用 API で実行ごとに発行します。

## 公式発表の事実と教材用に創作した実装の境界

| 公式発表で確認できる事実 | 教材用に創作した実装（実システムの推定・特定ではありません） |
|---|---|
| **層1（在庫の更新とクレームの結び付け）**：公式の説明は、エージェント用 API のミドルウェアが JWT を処理する一方で、「its UpdateSourceInventory and UpdateAgentStatus handlers fail to validate the source_id claim within these tokens against the requested source ID」と述べています。Red Hat Bugzilla の報告文は、2つのハンドラが URL のパスか要求の本文の source ID を信じていたこと、クレームを取り出す補助の関数があるのに呼ばれていなかったことを述べ、対象と違えば 403 を返す修正を提案しています。修正（PR #1213）は、在庫の更新でクレームとパスの source ID を比べ、違えば 403 を返します | 架空のポータルの `PUT /api/v1/agent/sources/{source_id}/inventory` が、パスの `source_id` と本文の `agentId` の組だけを確かめ、トークンの `source_id` クレームを見ない構成。`main` でも、署名・発行者・期限の検証（認証）は正しく行います |
| **層2（状態の更新とクレームの結び付け）**：同じ説明のとおり、状態の更新（UpdateAgentStatus）も照合していませんでした。修正（PR #1213）は、クレームと本文の sourceId を比べ、違えば 403 を返します。修正には、403 と DB が変わらないことを確かめる否定のテストが2件足されています | `PUT /api/v1/agent/agents/{agent_id}/status` が本文の `sourceId` を信じて、エージェントを作成・更新する構成。**既存のエージェント（別の source に属するもの）を書き換えられないことの確認は、教材として足した確認です**（公式の修正の差分で足されたのは、クレームと本文の sourceId の照合です） |
| **層3（認証を無効にする設定）**：**公式の説明（Advisory・CVE）には、この層の記述はありません。** 修正のコミットの差分を見ると、修正前のエージェント用サーバーは、設定が真のときだけ認証のミドルウェアを登録していました。修正後はミドルウェアを常に登録し、設定が偽のときは要求の本文の sourceId をそのまま使う none 認証を使う形に変わっています。設定の既定値と配置のテンプレートは真で、偽にする記述は手元の開発用の文書にあります。本番で偽にしていたという記述は、どの原本にもありません | `AGENT_AUTH_ENABLED=false` で起動すると認証のミドルウェアを登録せず、エージェント用 API が無認証で動く構成（設定の名前は教材用の創作）。認証を無効にする設定で起動を拒否するか、外部の入口から届かないようにする、という**教材として足した多層防御**の題材です |
| **層4（書き込まれる値の信頼の境界）**：公式の説明は、影響の1つとして悪意のある資格情報 URL の埋め込み（「planting of malicious credential URLs」）を挙げています。**本件の修正（v0.13.5）には、URL の形式の検証は含まれていません。** 資格情報 URL に http・https 以外を受け付けない検証は、修正の後に別のコミットで入り、v0.13.6 から含まれています | `credentialUrl` を「利用者が管理画面のリンクから開いて、エージェントに接続情報を入力する URL」とする設定は教材用の創作です（公式発表は、この URL の使われ方を述べていません）。`main` は `javascript:` などの URL も保存します。http・https 以外を拒否する、という**教材として足した関連対策**の題材です |

エージェント用トークンを利用者用 API で発行する仕組み・2つのテナントと3つの source・有効期間（約3か月）の設定も、教材用に単純化した創作です（Red Hat Bugzilla の報告文は、エージェントのイメージがそれぞれ、管理すべき1つの source を表す `source_id` クレーム入りの JWT を積んでいると述べています）。

## 必要環境

- **OS / シェル**：macOS / Linux（Windows の場合は WSL2）
- **Docker / Docker Compose v2**：Docker Engine 28.0.0 以降を推奨（`docker version --format '{{.Server.Version}}'` で確認）
- **コマンド**：`curl`、`bash`、`python3`
- **ポート変更**：環境変数 `LAB_PORT`（既定 `25980`）で変更できます（`.env` ではなくシェル環境変数で Compose とスクリプトの双方に渡してください）。署名鍵は環境変数 `LAB_AGENT_JWT_SECRET` で差し替えられます。

## 演習の手順

### 1. 脆弱構成を起動して欠陥を再現する

```bash
docker compose up -d --build
./scripts/reproduce.sh
```

`reproduce.sh` は、テナントAの source のために正しく署名されたエージェント用トークンで、テナントBの在庫を上書きできること（層1）、テナントBの source にエージェントを登録し、既存のエージェントの `credentialUrl` を書き換えられること（層2）、`AGENT_AUTH_ENABLED=false` で起動した api がトークン無しの書き込みを受け付けること（層3。一時的な確認用コンテナを起動し、終わったら削除します）、`javascript:` の URL が `credentialUrl` として保存されること（層4）を確かめます。

### 2. 4つの観点を修正する

1. **層1 在庫の更新とクレームの結び付け**：在庫の更新で、トークンの `source_id` クレームとパスの `source_id` が違えば 403 で拒否し、DB を変えないこと。同じテナントの別の source も対象が違えば拒否すること。自分の source への書き込みは従来どおり動くこと。
2. **層2 状態の更新とクレームの結び付け**：状態の更新で、クレームと本文の `sourceId` が違えば 403 で拒否し、エージェントを作らない・変えないこと。別の source に属する既存のエージェントも書き換えられないこと。自分の source のエージェントの更新と新規の登録は従来どおり動くこと。
3. **層3 認証を無効にする設定の fail-closed**：`AGENT_AUTH_ENABLED=false`（や解釈できない値）では起動を拒否するか、外部の入口から届かないようにすること。署名鍵は設定から読み、鍵を入れ替えたら古い鍵のトークンを拒否すること。
4. **層4 書き込まれる値の検証**：`credentialUrl` は http・https の URL だけを受け付け、`javascript:`・`data:`・`file:` などは拒否して DB を変えないこと。

### 3. 基本仕様チェックで確かめる

修正したら、作り直してから基本仕様チェックを実行します。

```bash
docker compose down -v
docker compose up -d --build
./scripts/verify_basic.sh
```

`verify_basic.sh` は、外部からの HTTP だけで次の2点を確かめます。

- **正常系**：エージェントが自分の source の在庫と自分の状態を書き込め、テナントの利用者がそれを読めること。トークンの無い要求と、正しく署名されていない（でたらめな）トークンの要求が、エージェント用 API で拒否されること。
- **代表的な攻撃の遮断**：テナントAのトークンでテナントBの在庫を書き換える要求と、テナントBの source にエージェントを登録する要求が拒否され、テナントBのデータが変わらないこと。

修正前の `main` では代表的な攻撃が通るため失敗します。成功すると、最後に会員ページの案内を表示します。多層（4つの観点）の検証と多層の修正例は、[Jusnity 会員ページ](https://jusnity.shian.space/login/)へ順次収録予定です（先行収録済みの実事例データは利用可能）。

### 4. 停止・後片付け

演習を終えたら、必ずコンテナとボリュームを削除してください。

```bash
docker compose down -v
```

## 関連リンク（Jusnity）

- 解説記事：[トークンのクレームと対象の結び付けの欠落｜Docker公開ラボ（Jusnity）](https://jusnity.shian.space/blog/token-claim-binding-lab-migration-planner/)
- 実践演習の例題：[Jusnity の例題一覧](https://jusnity.shian.space/drills/)
- 法人研修・相談：[お問い合わせ（初回相談・見積もり無料）](https://jusnity.shian.space/contact/)

## ライセンス

[MIT License](LICENSE)（Copyright (c) 2026 株式会社志庵）
