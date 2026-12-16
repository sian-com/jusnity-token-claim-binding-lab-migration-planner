-- 教材用の架空データ（127.0.0.1 の演習環境専用）。実在の組織・人物・設備とは関係ありません。
-- 2つの架空テナントが、それぞれ「source」（在庫を集める単位）とエージェントを持つ。
-- エージェントは自分の source のための署名付きトークン（source_id のクレーム入り）で、エージェント用 API に書き込む。

CREATE ROLE portal_app LOGIN PASSWORD 'portal_app_demo_pass';

CREATE TABLE tenants (
    id          TEXT PRIMARY KEY,
    name        TEXT NOT NULL
);

CREATE TABLE portal_users (
    id            SERIAL PRIMARY KEY,
    tenant_id     TEXT NOT NULL REFERENCES tenants(id),
    display_name  TEXT NOT NULL,
    email         TEXT NOT NULL UNIQUE,
    api_token     TEXT NOT NULL UNIQUE
);

CREATE TABLE sources (
    id                    UUID PRIMARY KEY,
    tenant_id             TEXT NOT NULL REFERENCES tenants(id),
    name                  TEXT NOT NULL,
    inventory             JSONB NOT NULL DEFAULT '{}'::jsonb,
    inventory_agent_id    UUID,
    inventory_updated_at  TIMESTAMPTZ
);

CREATE TABLE agents (
    id              UUID PRIMARY KEY,
    source_id       UUID NOT NULL REFERENCES sources(id),
    status          TEXT NOT NULL,
    status_info     TEXT NOT NULL DEFAULT '',
    credential_url  TEXT NOT NULL DEFAULT '',
    version         TEXT NOT NULL DEFAULT '',
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

INSERT INTO tenants (id, name) VALUES
    ('tenant-a', 'サンプル物流（架空）'),
    ('tenant-b', 'サンプル食品（架空）');

INSERT INTO portal_users (tenant_id, display_name, email, api_token) VALUES
    ('tenant-a', '山田 太郎', 'taro.yamada@example.invalid', 'demo_user_token_tenant_a'),
    ('tenant-b', '佐藤 花子', 'hanako.sato@example.invalid', 'demo_user_token_tenant_b');

INSERT INTO sources (id, tenant_id, name, inventory, inventory_agent_id, inventory_updated_at) VALUES
    ('a32f600f-dbed-4c90-bad5-ac0cb054063c', 'tenant-a', '本社の仮想化基盤（架空）',
     '{"cluster_id": "lab-cluster-a1", "vms": {"total": 24, "powered_on": 20}, "datastores": 3, "note": "架空の在庫（テナントA・本社）"}',
     '76538d48-03fd-4067-bd20-38f1ed631e6e', '2026-12-01T09:00:00+09:00'),
    ('af662af8-b545-4f19-82c3-6ae5a94ae5b9', 'tenant-a', '倉庫の仮想化基盤（架空）',
     '{"cluster_id": "lab-cluster-a2", "vms": {"total": 8, "powered_on": 6}, "datastores": 1, "note": "架空の在庫（テナントA・倉庫）"}',
     '16955ff3-37ec-4fe0-a567-ff6124e983ea', '2026-12-01T09:05:00+09:00'),
    ('3e85f0e7-7bbf-4962-aa39-df8fd6f430cd', 'tenant-b', '工場の仮想化基盤（架空）',
     '{"cluster_id": "lab-cluster-b1", "vms": {"total": 41, "powered_on": 37}, "datastores": 5, "note": "架空の在庫（テナントB・工場）"}',
     '7249e3c2-f433-4c28-8a6d-aea526a316c6', '2026-12-01T09:10:00+09:00');

-- credential_url は、利用者が管理画面のリンクから開いて、エージェントに接続情報を入力するための URL（という教材上の設定）。
-- 値はすべて文書用に予約されたアドレス（192.0.2.0/24・198.51.100.0/24）。
INSERT INTO agents (id, source_id, status, status_info, credential_url, version, updated_at) VALUES
    ('76538d48-03fd-4067-bd20-38f1ed631e6e', 'a32f600f-dbed-4c90-bad5-ac0cb054063c', 'up-to-date', '在庫の収集が完了（架空）',
     'https://192.0.2.11:3443/', 'lab-agent-1.4.0', '2026-12-01T09:00:00+09:00'),
    ('16955ff3-37ec-4fe0-a567-ff6124e983ea', 'af662af8-b545-4f19-82c3-6ae5a94ae5b9', 'up-to-date', '在庫の収集が完了（架空）',
     'https://192.0.2.12:3443/', 'lab-agent-1.4.0', '2026-12-01T09:05:00+09:00'),
    ('7249e3c2-f433-4c28-8a6d-aea526a316c6', '3e85f0e7-7bbf-4962-aa39-df8fd6f430cd', 'up-to-date', '在庫の収集が完了（架空）',
     'https://198.51.100.21:3443/', 'lab-agent-1.4.0', '2026-12-01T09:10:00+09:00');

GRANT SELECT ON tenants, portal_users TO portal_app;
GRANT SELECT, UPDATE ON sources TO portal_app;
GRANT SELECT, INSERT, UPDATE ON agents TO portal_app;
