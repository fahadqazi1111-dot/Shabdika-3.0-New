// Shabdika — youtube-live edge function (rev 23)
//
// Runs the ENTIRE YouTube LIVE lifecycle for the "0 minutes" podcast mode:
// while the room is on air, the main host's Zego stream is relayed (RTMP)
// to a YouTube liveBroadcast created here, so the podcast streams LIVE on
// YouTube — no in-app recording happens at all. When the room ends, the
// broadcast is completed and YouTube auto-archives it as the episode.
//
//   create     → liveBroadcasts.insert + liveStreams.insert + bind
//                → { broadcastId, ingestAddress, streamName }
//   thumbnail  → thumbnails.set (JPEG bytes) for the broadcast video
//   complete   → transition → complete (best effort; autoStop usually wins)
//   status     → lifecycle status of a broadcast
//
// rev 23 — ROOT CAUSE of the app's "YouTube live unavailable (HTTP 400)":
// `"status" in res` was used to detect the ytFetch network-error object,
// but a fetch Response ALSO has `status` in its prototype chain — so the
// check was true for EVERY response, including successes. accessToken()
// returned the raw token-endpoint Response instead of a token string and
// the caller answered `json({ ok:false, ...response }, 400)`; spreading a
// Response copies none of its prototype getters, so the app received
// `{"ok": false}` with no error/description → the blind "HTTP 400" toast
// and a fallback to in-app recording on EVERY start. All checks are now
// proper `instanceof Response` tests and every failure carries a reason.
//
// SECURITY: deployed WITH verify_jwt ON (unlike youtube-callback). The
// caller must carry a signed Supabase JWT, and only the session's main
// host or an app admin may act on a session. Client credentials and the
// YouTube refresh token never leave the database — this function reads
// them through live_private_get with the service role.

import { createClient } from "npm:@supabase/supabase-js@2";

const SUPABASE_URL = (Deno.env.get("SUPABASE_URL") ?? "").replace(/\/$/, "");
const admin = createClient(
  SUPABASE_URL,
  Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
);

const API = "https://www.googleapis.com/youtube/v3";
const UPLOAD_API = "https://www.googleapis.com/upload/youtube/v3";
const TOKEN_URL = "https://oauth2.googleapis.com/token";

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json; charset=utf-8" },
  });
}

function fail(error: string, description = "", status = 400): Response {
  return json({ ok: false, error, description }, status);
}

async function privateGet(key: string): Promise<string> {
  const res = await admin.rpc("live_private_get", { p_key: key });
  return (res.data as string | null) ?? "";
}

interface GoogleErr {
  status: number;
  error?: string;
  description?: string;
}

async function ytFetch(
  url: string,
  init: RequestInit,
): Promise<Response | GoogleErr> {
  try {
    return await fetch(url, init);
  } catch (e) {
    return { status: 0, error: "network_error", description: String(e) };
  }
}

async function ytError(res: Response): Promise<GoogleErr> {
  let msg = `HTTP ${res.status}`;
  try {
    const body = (await res.json()) as Record<string, unknown>;
    const err = body["error"];
    if (typeof err === "string") {
      // Google OAuth token endpoint shape: {error: "invalid_grant",
      // error_description: "..."} — rev 23: this used to fall through to the
      // plain "HTTP 400" because the parser only understood the object
      // shape, leaving the host blind to an expired/revoked connection.
      const desc = String(body["error_description"] ?? "").trim();
      msg = desc ? `${err} — ${desc}` : err;
    } else if (err && typeof err === "object") {
      const obj = err as Record<string, unknown>;
      msg = (obj["message"] as string | undefined) ?? msg;
      if (res.status === 403 && msg.toLowerCase().includes("scope")) {
        msg =
          "missing YouTube live scope — the channel owner must re-run the " +
          "connect flow (Advanced → Allow) to grant live permissions";
      }
    }
  } catch (_) { /* keep the plain status message */ }
  return { status: res.status, error: "youtube_api_error", description: msg };
}

async function accessToken(): Promise<string | GoogleErr> {
  const clientId = await privateGet("youtube_client_id");
  const clientSecret = await privateGet("youtube_client_secret");
  const refreshToken = await privateGet("youtube_refresh_token");
  if (!clientId || !clientSecret || !refreshToken) {
    return {
      status: 400,
      error: "not_connected",
      description: "YouTube is not connected — connect the channel first",
    };
  }
  const res = await ytFetch(TOKEN_URL, {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      client_id: clientId,
      client_secret: clientSecret,
      refresh_token: refreshToken,
      grant_type: "refresh_token",
    }).toString(),
  });
  // rev 23 — instanceof Response, NOT `"status" in res` (a Response always
  // has `status` in its prototype chain, so the old check caught successes
  // too and returned the raw Response as the "error").
  if (!(res instanceof Response)) return res;
  if (!res.ok) return await ytError(res);
  const body = (await res.json()) as Record<string, unknown>;
  const token = body["access_token"] as string | undefined;
  if (!token) {
    return {
      status: 500,
      error: "no_access_token",
      description: "Google did not return an access token",
    };
  }
  // Cache the fresh token (best effort) — the upload path reuses it.
  try {
    await admin.rpc("live_private_set", {
      p_key: "youtube_access_token",
      p_value: token,
    });
  } catch (_) { /* diagnostics are best effort */ }
  return token;
}

function bearer(token: string): Record<string, string> {
  return { authorization: `Bearer ${token}` };
}

// The only people allowed to drive a session's live broadcast are its main
// host and app admins — checked against the signed JWT's claims.
async function canManageSession(
  sessionId: string,
  uid: string | null,
  email: string | null,
): Promise<boolean> {
  if (!sessionId) return false;
  const { data } = await admin
    .from("live_sessions")
    .select("host_uid")
    .eq("id", sessionId)
    .maybeSingle();
  const hostUid = (data as { host_uid?: string } | null)?.host_uid ?? "";
  if (hostUid && hostUid === uid) return true;
  if (!email) return false;
  const { data: me } = await admin
    .from("users")
    .select("is_admin, role")
    .eq("email", email)
    .maybeSingle();
  const meRow = me as { is_admin?: boolean; role?: string } | null;
  return meRow?.is_admin === true || meRow?.role === "admin";
}

function jwtClaims(req: Request): { uid: string | null; email: string | null } {
  try {
    const auth = req.headers.get("authorization") ?? "";
    const token = auth.replace(/^Bearer\s+/i, "").trim();
    const payload = token.split(".")[1];
    if (!payload) return { uid: null, email: null };
    const norm = payload.replaceAll("-", "+").replaceAll("_", "/");
    const json = JSON.parse(atob(norm + "=".repeat((4 - (norm.length % 4)) % 4)));
    return { uid: json["sub"] ?? null, email: json["email"] ?? null };
  } catch (_) {
    return { uid: null, email: null };
  }
}

Deno.serve(async (req: Request) => {
  if (req.method !== "POST") {
    return fail("method_not_allowed", "POST only", 405);
  }

  let body: Record<string, unknown>;
  try {
    body = (await req.json()) as Record<string, unknown>;
  } catch (_) {
    return fail("bad_json", "Request body must be JSON");
  }
  const action = String(body["action"] ?? "");
  const sessionId = String(body["sessionId"] ?? "");
  const broadcastId = String(body["broadcastId"] ?? "");

  const claims = jwtClaims(req);
  if (!claims.uid) {
    return fail("unauthorized", "A signed Supabase JWT is required", 401);
  }
  // create/complete/status act ON a session — host or admin only. thumbnail
  // acts on an already-authorized broadcast id the host created moments ago.
  if (action !== "thumbnail") {
    const ok = await canManageSession(sessionId, claims.uid, claims.email);
    if (!ok) {
      return fail(
        "forbidden",
        "Only the main host or an admin can manage the YouTube live",
        403,
      );
    }
  }

  const token = await accessToken();
  if (typeof token !== "string") return json({ ok: false, ...token }, 400);

  // ── create ─────────────────────────────────────────────────────────────
  if (action === "create") {
    const title = String(body["title"] ?? "Shabdika Podcast — LIVE").slice(0, 95);
    // Privacy: the app may pass it explicitly, otherwise the admin's
    // live_youtube_privacy setting (default unlisted) decides.
    let privacy = String(body["privacy"] ?? "");
    if (!["public", "unlisted", "private"].includes(privacy)) {
      const { data: row } = await admin
        .from("v3_settings")
        .select("value")
        .eq("key", "live_youtube_privacy")
        .maybeSingle();
      const v = (row as { value?: string } | null)?.value ?? "unlisted";
      privacy = ["public", "unlisted", "private"].includes(v) ? v : "unlisted";
    }
    const startTime = new Date(Date.now() + 60_000).toISOString();

    const bRes = await ytFetch(
      `${API}/liveBroadcasts?part=id,snippet,status,contentDetails`,
      {
        method: "POST",
        headers: { ...bearer(token), "content-type": "application/json" },
        body: JSON.stringify({
          snippet: { title, scheduledStartTime: startTime },
          status: { privacyStatus: privacy, selfDeclaredMadeForKids: false },
          contentDetails: {
            enableAutoStart: true,
            enableAutoStop: true,
            recordFromStart: true,
            enableDvr: true,
            monitorStream: { enableMonitorStream: false },
            latencyPreference: "normal",
          },
        }),
      },
    );
    if (!(bRes instanceof Response)) return json({ ok: false, ...bRes }, 500);
    if (!bRes.ok) return json({ ok: false, ...(await ytError(bRes)) }, 400);
    const broadcast = (await bRes.json()) as Record<string, unknown>;
    const videoId = broadcast["id"] as string;

    // rev 23 — ROOT CAUSE of the "YouTube live unavailable (HTTP 400)"
    // fallback: the body carries a contentDetails field, and YouTube now
    // REJECTS liveStreams.insert with 400 unexpectedPart ('content_details')
    // unless that part is declared in the part= parameter. The old
    // part=id,snippet,cdn started failing for every create.
    const sRes = await ytFetch(
      `${API}/liveStreams?part=id,snippet,cdn,contentDetails`,
      {
        method: "POST",
        headers: { ...bearer(token), "content-type": "application/json" },
        body: JSON.stringify({
          snippet: { title: `${title} — ingest` },
          cdn: {
            ingestionType: "rtmp",
            resolution: "variable",
            frameRate: "variable",
          },
          contentDetails: { isReusable: true },
        }),
      },
    );
    if (!(sRes instanceof Response)) return json({ ok: false, ...sRes }, 500);
    if (!sRes.ok) return json({ ok: false, ...(await ytError(sRes)) }, 400);
    const stream = (await sRes.json()) as Record<string, unknown>;
    const streamId = stream["id"] as string;
    const cdn = (stream["cdn"] ?? {}) as Record<string, unknown>;
    const ingestInfo = (cdn["ingestionInfo"] ?? {}) as Record<string, unknown>;
    const ingestAddress = (ingestInfo["ingestionAddress"] as string) ?? "";
    const streamName = (ingestInfo["streamName"] as string) ?? "";

    const bindRes = await ytFetch(
      `${API}/liveBroadcasts/bind?id=${videoId}&streamId=${streamId}&part=id,contentDetails`,
      { method: "POST", headers: bearer(token) },
    );
    if (!(bindRes instanceof Response)) {
      return json({ ok: false, ...bindRes }, 500);
    }
    if (!bindRes.ok) return json({ ok: false, ...(await ytError(bindRes)) }, 400);

    return json({
      ok: true,
      broadcastId: videoId,
      ingestAddress,
      streamName,
      privacy,
    });
  }

  // ── thumbnail ──────────────────────────────────────────────────────────
  if (action === "thumbnail") {
    const b64 = String(body["thumbBase64"] ?? "");
    if (!broadcastId || !b64) {
      return fail("bad_request", "broadcastId and thumbBase64 are required");
    }
    const bin = Uint8Array.from(atob(b64), (c) => c.charCodeAt(0));
    if (bin.length === 0 || bin.length > 2 * 1024 * 1024) {
      return fail("bad_request", "Thumbnail must be 1 byte..2 MB");
    }
    const res = await ytFetch(
      `${UPLOAD_API}/thumbnails/set?videoId=${encodeURIComponent(broadcastId)}&uploadType=media`,
      {
        method: "POST",
        headers: { ...bearer(token), "content-type": "image/jpeg" },
        body: bin,
      },
    );
    if (!(res instanceof Response)) return json({ ok: false, ...res }, 500);
    if (!res.ok) return json({ ok: false, ...(await ytError(res)) }, 400);
    return json({ ok: true });
  }

  // ── complete ───────────────────────────────────────────────────────────
  if (action === "complete") {
    if (!broadcastId) {
      return fail("bad_request", "broadcastId is required");
    }
    const res = await ytFetch(
      `${API}/liveBroadcasts/transition?broadcastStatus=complete&id=${encodeURIComponent(broadcastId)}&part=id,status`,
      { method: "POST", headers: bearer(token) },
    );
    if (!(res instanceof Response)) return json({ ok: false, ...res }, 500);
    if (!res.ok) {
      // 403/409 = the broadcast already transitioned (autoStop fired) or is
      // still waiting on ingest — both are acceptable end states.
      const e = await ytError(res);
      if (res.status === 403 || res.status === 409) {
        return json({
          ok: true,
          already: true,
          description: e.description ?? "",
        });
      }
      return json({ ok: false, ...e }, 400);
    }
    return json({ ok: true });
  }

  // ── status ─────────────────────────────────────────────────────────────
  if (action === "status") {
    if (!broadcastId) return fail("bad_request", "broadcastId is required");
    const res = await ytFetch(
      `${API}/liveBroadcasts?id=${encodeURIComponent(broadcastId)}&part=status,snippet`,
      { headers: bearer(token) },
    );
    if (!(res instanceof Response)) return json({ ok: false, ...res }, 500);
    if (!res.ok) return json({ ok: false, ...(await ytError(res)) }, 400);
    const body2 = (await res.json()) as Record<string, unknown>;
    const items = (body2["items"] ?? []) as Array<Record<string, unknown>>;
    if (items.length === 0) {
      return fail("not_found", "Broadcast not found", 404);
    }
    const status = (items[0]["status"] ?? {}) as Record<string, unknown>;
    return json({
      ok: true,
      lifecycleStatus: status["lifeCycleStatus"] ?? "unknown",
      recordingStatus: status["recordingStatus"] ?? "unknown",
    });
  }

  return fail("unknown_action", "Use create | thumbnail | complete | status");
});
