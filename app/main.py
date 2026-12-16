"""教材用の最小の在庫収集ポータル（127.0.0.1 の演習環境専用・架空データのみ）。

- 利用者用 API（/api/v1/...）：テナントの利用者が、自分のテナントの source と在庫・エージェントの状態を見る。
  エージェントに積む署名付きトークン（source_id のクレーム入り）もここで発行する。
- エージェント用 API（/api/v1/agent/...）：各 source に置いたエージェントが、在庫と自分の状態を書き込む。
  ミドルウェアがトークンの署名を検証し、クレームを request.state.agent に入れる。

このブランチは、意図的に欠陥を残した脆弱な構成です（本番・社内システムへ流用しないでください）。
"""
import datetime as dt
import logging
import os
import uuid
from contextlib import contextmanager
from typing import Any

import jwt
import psycopg
from fastapi import FastAPI, Header, HTTPException, Request
from fastapi.responses import JSONResponse
from psycopg.rows import dict_row
from psycopg.types.json import Jsonb
from pydantic import BaseModel, Field

SERVICE = "jusnity-agent-binding-lab"
SEED = "agent-binding-v1"
VARIANT = "baseline"
TOKEN_ISSUER = "lab-agent-console"
TOKEN_LIFETIME = dt.timedelta(hours=3 * 30 * 24)  # 教材の設定：約3か月
AGENT_PREFIX = "/api/v1/agent/"

log = logging.getLogger("lab")
logging.basicConfig(level=logging.INFO, format="%(levelname)s %(name)s %(message)s")


def _flag(name: str, default: str = "true") -> bool:
    return os.environ.get(name, default).strip().lower() not in ("false", "0", "no", "off")


DSN = os.environ["DATABASE_URL"]
AGENT_JWT_SECRET = os.environ.get("AGENT_JWT_SECRET", "")
AGENT_AUTH_ENABLED = _flag("AGENT_AUTH_ENABLED")

app = FastAPI(title="lab agent portal", docs_url=None, redoc_url=None, openapi_url=None)


@contextmanager
def db():
    with psycopg.connect(DSN, row_factory=dict_row) as conn:
        yield conn


def err(status: int, detail: str) -> JSONResponse:
    return JSONResponse(status_code=status, content={"detail": detail})


# ------------------------------------------------------------------------------------------- agent auth
def issue_agent_token(source_id: uuid.UUID, tenant_id: str) -> tuple[str, dt.datetime]:
    now = dt.datetime.now(dt.timezone.utc)
    exp = now + TOKEN_LIFETIME
    claims = {
        "iss": TOKEN_ISSUER,
        "sub": f"agent-for-{source_id}",
        "source_id": str(source_id),
        "org_id": tenant_id,
        "iat": int(now.timestamp()),
        "exp": int(exp.timestamp()),
    }
    return jwt.encode(claims, AGENT_JWT_SECRET, algorithm="HS256"), exp


def verify_agent_token(token: str) -> dict[str, Any]:
    claims = jwt.decode(
        token,
        AGENT_JWT_SECRET,
        algorithms=["HS256"],
        issuer=TOKEN_ISSUER,
        options={"require": ["exp", "iat", "iss"]},
    )
    if not isinstance(claims.get("source_id"), str) or not claims["source_id"]:
        raise jwt.InvalidTokenError("missing source_id claim")
    return claims


async def agent_authenticator(request: Request, call_next):
    """エージェント用 API の入口：署名を検証し、クレームを request.state.agent に入れる。"""
    if request.url.path.startswith(AGENT_PREFIX):
        auth = request.headers.get("authorization", "")
        scheme, _, token = auth.partition(" ")
        if scheme.lower() != "bearer" or not token.strip():
            return err(401, "agent_authentication_required")
        try:
            request.state.agent = verify_agent_token(token.strip())
        except jwt.PyJWTError:
            return err(401, "invalid_agent_token")
    return await call_next(request)


def agent_from_request(request: Request) -> dict[str, Any] | None:
    """ミドルウェアが入れたクレームを取り出す補助の関数。"""
    return getattr(request.state, "agent", None)


def require_agent(request: Request) -> dict[str, Any]:
    claims = agent_from_request(request)
    if claims is None:
        raise HTTPException(status_code=401, detail="agent_authentication_required")
    return claims


if AGENT_AUTH_ENABLED:
    app.middleware("http")(agent_authenticator)
else:
    # 手元の開発用の切り替え：認証のミドルウェアを登録しない
    log.info("agent authentication disabled; agent API runs without the authenticator")


# ------------------------------------------------------------------------------------------- user auth
def portal_user(authorization: str | None) -> dict[str, Any]:
    scheme, _, token = (authorization or "").partition(" ")
    if scheme.lower() != "bearer" or not token.strip():
        raise HTTPException(status_code=401, detail="authentication_required")
    with db() as conn:
        row = conn.execute(
            "SELECT id, tenant_id, display_name FROM portal_users WHERE api_token = %s", (token.strip(),)
        ).fetchone()
    if row is None:
        raise HTTPException(status_code=401, detail="authentication_required")
    return row


def iso(v: dt.datetime | None) -> str | None:
    return v.isoformat() if v else None


def source_view(conn, src: dict[str, Any]) -> dict[str, Any]:
    agents = conn.execute(
        "SELECT id, status, status_info, credential_url, version, updated_at FROM agents WHERE source_id = %s ORDER BY id",
        (src["id"],),
    ).fetchall()
    return {
        "id": str(src["id"]),
        "name": src["name"],
        "inventory": src["inventory"],
        "inventoryAgentId": str(src["inventory_agent_id"]) if src["inventory_agent_id"] else None,
        "inventoryUpdatedAt": iso(src["inventory_updated_at"]),
        "agents": [
            {
                "id": str(a["id"]),
                "status": a["status"],
                "statusInfo": a["status_info"],
                "credentialUrl": a["credential_url"],
                "version": a["version"],
                "updatedAt": iso(a["updated_at"]),
            }
            for a in agents
        ],
    }


# ------------------------------------------------------------------------------------------- health
@app.get("/ready")
def ready():
    try:
        with db() as conn:
            n = conn.execute("SELECT count(*) AS c FROM tenants").fetchone()["c"]
    except psycopg.Error:
        return err(503, "database_unavailable")
    return {"service": SERVICE, "seed": SEED if n == 2 else "unexpected", "variant": VARIANT}


# ------------------------------------------------------------------------------------------- user API
@app.get("/api/v1/sources")
def list_sources(authorization: str | None = Header(default=None)):
    user = portal_user(authorization)
    with db() as conn:
        rows = conn.execute("SELECT * FROM sources WHERE tenant_id = %s ORDER BY name", (user["tenant_id"],)).fetchall()
        return [source_view(conn, r) for r in rows]


@app.get("/api/v1/sources/{source_id}")
def get_source(source_id: uuid.UUID, authorization: str | None = Header(default=None)):
    user = portal_user(authorization)
    with db() as conn:
        src = conn.execute(
            "SELECT * FROM sources WHERE id = %s AND tenant_id = %s", (source_id, user["tenant_id"])
        ).fetchone()
        if src is None:
            return err(404, "not_found")
        return source_view(conn, src)


@app.post("/api/v1/sources/{source_id}/agent-token")
def create_agent_token(source_id: uuid.UUID, authorization: str | None = Header(default=None)):
    """エージェントのイメージに積むトークンを発行する（その source の利用者だけ）。"""
    user = portal_user(authorization)
    with db() as conn:
        src = conn.execute(
            "SELECT id, tenant_id FROM sources WHERE id = %s AND tenant_id = %s", (source_id, user["tenant_id"])
        ).fetchone()
    if src is None:
        return err(404, "not_found")
    token, exp = issue_agent_token(src["id"], src["tenant_id"])
    return JSONResponse(status_code=201, content={"sourceId": str(src["id"]), "token": token, "expiresAt": exp.isoformat()})


# ------------------------------------------------------------------------------------------- agent API
class InventoryUpdate(BaseModel):
    agentId: uuid.UUID
    inventory: dict[str, Any]


class AgentStatusUpdate(BaseModel):
    sourceId: uuid.UUID
    status: str = Field(min_length=1, max_length=64)
    statusInfo: str = Field(default="", max_length=500)
    credentialUrl: str = Field(default="", max_length=2048)
    version: str = Field(default="", max_length=64)


@app.put("/api/v1/agent/sources/{source_id}/inventory")
def update_source_inventory(source_id: uuid.UUID, body: InventoryUpdate, request: Request):
    """エージェントが source の在庫を書き込む。"""
    with db() as conn:
        src = conn.execute("SELECT id FROM sources WHERE id = %s", (source_id,)).fetchone()
        if src is None:
            return err(404, "source_not_found")
        agent = conn.execute("SELECT id, source_id FROM agents WHERE id = %s", (body.agentId,)).fetchone()
        if agent is None:
            return err(404, "agent_not_found")
        if agent["source_id"] != source_id:
            return err(403, "agent_not_associated_with_source")
        conn.execute(
            "UPDATE sources SET inventory = %s, inventory_agent_id = %s, inventory_updated_at = now() WHERE id = %s",
            (Jsonb(body.inventory), body.agentId, source_id),
        )
        row = conn.execute("SELECT * FROM sources WHERE id = %s", (source_id,)).fetchone()
        return source_view(conn, row)


@app.put("/api/v1/agent/agents/{agent_id}/status")
def update_agent_status(agent_id: uuid.UUID, body: AgentStatusUpdate, request: Request):
    """エージェントが自分の状態を書き込む。まだ無いエージェントなら作る。"""
    with db() as conn:
        src = conn.execute("SELECT id FROM sources WHERE id = %s", (body.sourceId,)).fetchone()
        if src is None:
            return err(404, "source_not_found")
        existing = conn.execute("SELECT id FROM agents WHERE id = %s", (agent_id,)).fetchone()
        conn.execute(
            """
            INSERT INTO agents (id, source_id, status, status_info, credential_url, version, updated_at)
            VALUES (%s, %s, %s, %s, %s, %s, now())
            ON CONFLICT (id) DO UPDATE SET source_id = EXCLUDED.source_id, status = EXCLUDED.status,
                status_info = EXCLUDED.status_info, credential_url = EXCLUDED.credential_url,
                version = EXCLUDED.version, updated_at = now()
            """,
            (agent_id, body.sourceId, body.status, body.statusInfo, body.credentialUrl, body.version),
        )
    created = existing is None
    return JSONResponse(status_code=201 if created else 200, content={"id": str(agent_id), "created": created})
