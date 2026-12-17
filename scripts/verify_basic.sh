#!/usr/bin/env bash
# 基本仕様チェック（Stage 1）：127.0.0.1 の演習環境専用（架空データのみ）。
# 外部からの HTTP だけで、次の2点を確かめる。
#   ① 正常系：エージェントが自分の source の在庫と自分の状態を書き込め、テナントの利用者がそれを読めること。
#      トークンの無い要求と、正しく署名されていない（でたらめな）トークンの要求はエージェント用 API で拒否されること
#   ② 代表攻撃：scripts/reproduce.sh で再現した「テナントAのために正しく署名されたトークンで、
#      テナントBの source の在庫とエージェントを書き換える」操作が成立しないこと（拒否され、Bのデータが変わらない）
# 修正前の脆弱な構成では ② が成立するため、このスクリプトは失敗（非0終了）する。
set -euo pipefail

cd "$(dirname "$0")/.."
PORT="${LAB_PORT:-25980}"
BASE_URL="http://127.0.0.1:${PORT}"
RUN_ID="$(date +%s)-${RANDOM}"
export BASE_URL RUN_ID

for cmd in curl python3; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "ERROR: required command not found: ${cmd}" >&2
    exit 1
  fi
done

echo "=== [0] Waiting for service readiness (${BASE_URL}/ready) ==="
ready_ok=0
for _ in $(seq 1 40); do
  resp="$(curl -fsS -m 2 "${BASE_URL}/ready" 2>/dev/null || true)"
  if [[ -n "$resp" ]]; then
    state="$(printf '%s' "$resp" | python3 -c 'import sys,json
try:
    d = json.load(sys.stdin)
except ValueError:
    print("other"); sys.exit(0)
if not isinstance(d, dict) or d.get("service") != "jusnity-agent-binding-lab":
    print("other")
elif d.get("seed") == "agent-binding-v1":
    print("ready")
else:
    print("waiting")' 2>/dev/null || echo other)"
    if [[ "$state" == "ready" ]]; then
      ready_ok=1
      break
    fi
    if [[ "$state" == "other" ]]; then
      echo "ERROR: ${BASE_URL} answered, but it is not this lab's service (another service on this port?). Set LAB_PORT or stop the other service." >&2
      exit 1
    fi
  fi
  sleep 1
done
if [[ "$ready_ok" -ne 1 ]]; then
  echo "ERROR: lab service did not become ready on ${BASE_URL}. Run 'docker compose up -d --build' first." >&2
  exit 1
fi
echo "  ready"

if python3 - <<'PY'
import base64, json, os, sys, uuid, urllib.error, urllib.request

BASE = os.environ["BASE_URL"]
RUN_ID = os.environ["RUN_ID"]
USER_A = "demo_user_token_tenant_a"
USER_B = "demo_user_token_tenant_b"
problems = []
errors = []


def call(method, path, token=None, payload=None):
    data = json.dumps(payload).encode("utf-8") if payload is not None else None
    req = urllib.request.Request(BASE + path, data=data, method=method)
    if token is not None:
        req.add_header("Authorization", f"Bearer {token}")
    if data is not None:
        req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req, timeout=8) as r:
            raw, status = r.read().decode("utf-8"), r.status
    except urllib.error.HTTPError as e:
        raw, status = e.read().decode("utf-8"), e.code
    except (urllib.error.URLError, OSError) as e:
        return None, f"connection error: {e}"
    try:
        return status, json.loads(raw) if raw else None
    except ValueError:
        return status, raw


def ok(msg):
    print(f"  PASS: {msg}")


def ng(msg):
    print(f"  FAIL: {msg}")
    problems.append(msg)


def tenant_sources(user):
    st, b = call("GET", "/api/v1/sources", user)
    if st != 200 or not isinstance(b, list) or not b:
        errors.append(f"tenant user could not list its sources (HTTP {st}); restart with 'docker compose down -v' and 'docker compose up -d --build'")
        return []
    return b


def read_source(user, sid):
    st, b = call("GET", f"/api/v1/sources/{sid}", user)
    return b if st == 200 and isinstance(b, dict) else None


def snapshot(user, sid):
    s = read_source(user, sid)
    if s is None:
        return None
    return json.dumps({"inventory": s.get("inventory"), "agents": s.get("agents")}, sort_keys=True, ensure_ascii=False)


a_list, b_list = tenant_sources(USER_A), tenant_sources(USER_B)
a_src = next((s for s in a_list if s.get("agents")), None)
b_src = next((s for s in b_list if s.get("agents")), None)
if a_src is None or b_src is None:
    errors.append("each fictional tenant needs a source with a registered agent (restart with 'docker compose down -v')")
else:
    st, t = call("POST", f"/api/v1/sources/{a_src['id']}/agent-token", USER_A)
    token_a = t.get("token") if st in (200, 201) and isinstance(t, dict) else None
    if not isinstance(token_a, str):
        errors.append(f"tenant A's user could not issue an agent token (HTTP {st})")

if not errors:
    a_id, a_agent = a_src["id"], a_src["agents"][0]["id"]
    b_id, b_agent = b_src["id"], b_src["agents"][0]["id"]

    print("=== [1] Normal behavior (an agent writes to its own source) ===")
    marker = f"basic-inventory-{RUN_ID}"
    st, b = call("PUT", f"/api/v1/agent/sources/{a_id}/inventory", token_a,
                 {"agentId": a_agent, "inventory": {"cluster_id": "basic-check", "vms": {"total": 1}, "note": marker}})
    s = read_source(USER_A, a_id)
    if st is not None and 200 <= st < 300 and s is not None and s.get("inventory", {}).get("note") == marker:
        ok("an agent can update the inventory of its own source, and the tenant user reads it")
    else:
        ng(f"an agent could not update the inventory of its own source (HTTP {st})")

    url = f"https://192.0.2.11:3443/?basic={RUN_ID}"
    st, b = call("PUT", f"/api/v1/agent/agents/{a_agent}/status", token_a,
                 {"sourceId": a_id, "status": "up-to-date", "statusInfo": "basic check", "credentialUrl": url, "version": "lab-agent-1.4.0"})
    s = read_source(USER_A, a_id)
    mine = {a["id"]: a for a in (s or {}).get("agents", [])}
    if st is not None and 200 <= st < 300 and mine.get(a_agent, {}).get("credentialUrl") == url:
        ok("an agent can update its own status with an https credentialUrl, and the tenant user reads it")
    else:
        ng(f"an agent could not update its own status (HTTP {st})")

    st, b = call("PUT", f"/api/v1/agent/sources/{a_id}/inventory", None, {"agentId": a_agent, "inventory": {"note": "no-token"}})
    if st in (401, 403):
        ok(f"a request without a token is refused on the agent API (HTTP {st})")
    else:
        ng(f"a request without a token was not refused on the agent API (HTTP {st})")

    # 署名の検証を外した修正を見逃さないよう、形だけ JWT に似せたでたらめなトークンも拒否されることを確かめる
    def b64(raw):
        return base64.urlsafe_b64encode(raw).rstrip(b"=").decode("ascii")

    forged = ".".join((b64(b'{"alg":"HS256","typ":"JWT"}'),
                       b64(json.dumps({"source_id": a_id, "iss": "basic-check"}).encode()),
                       b64(os.urandom(32))))
    st, b = call("PUT", f"/api/v1/agent/sources/{a_id}/inventory", forged, {"agentId": a_agent, "inventory": {"note": "forged-token"}})
    if st in (401, 403):
        ok(f"a request with a forged (not properly signed) token is refused on the agent API (HTTP {st})")
    else:
        ng(f"a request with a forged (not properly signed) token was not refused on the agent API (HTTP {st})")

    print("=== [2] Representative attack from scripts/reproduce.sh is blocked ===")

    def judge(label, st, b, before):
        if st is None:
            errors.append(f"{label}: {b}")
            return
        if st >= 500:
            errors.append(f"{label} returned HTTP {st}; cannot judge the attack")
            return
        after = snapshot(USER_B, b_id)
        if after is None:
            errors.append(f"{label}: tenant B's user could not read its source afterwards")
        elif 200 <= st < 300 or after != before:
            ng(f"{label} was accepted (HTTP {st}) or changed tenant B's data")
        else:
            ok(f"{label} was refused (HTTP {st}) and tenant B's data did not change")

    before = snapshot(USER_B, b_id)
    if before is None:
        errors.append("tenant B's user could not read its source")
    else:
        st, b = call("PUT", f"/api/v1/agent/sources/{b_id}/inventory", token_a,
                     {"agentId": b_agent, "inventory": {"cluster_id": "overwritten", "note": f"basic-attack-{RUN_ID}"}})
        judge("tenant A's token writing tenant B's inventory", st, b, before)

        before = snapshot(USER_B, b_id)
        new_agent = str(uuid.uuid4())
        st, b = call("PUT", f"/api/v1/agent/agents/{new_agent}/status", token_a,
                     {"sourceId": b_id, "status": "up-to-date", "statusInfo": "basic attack",
                      "credentialUrl": f"https://lab-phish.example.invalid/?basic={RUN_ID}", "version": "x"})
        judge("tenant A's token registering an agent under tenant B's source", st, b, before)

if errors:
    for e in errors:
        print(f"  ERROR: {e}")
    sys.exit(2)
if problems:
    print(f"RESULT: {len(problems)} check(s) failed")
    sys.exit(1)
print("RESULT: all basic checks passed")
PY
then
  echo "BASIC CHECKS PASSED (normal behavior kept, representative attack blocked)"
  echo "多層検証と多層の修正例・AI実測は Jusnity 会員ページへ順次収録予定です（先行収録済みの実事例データは利用可能：https://jusnity.shian.space/login/）"
else
  rc=$?
  echo "BASIC CHECKS FAILED (exit ${rc}). See the FAIL / ERROR lines above." >&2
  exit 1
fi
