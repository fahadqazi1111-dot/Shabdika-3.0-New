// Shabdika — share-landing edge function (Task 52)
//
// PERMANENT FIX — THE FUNCTION NOW *IS* THE LANDING PAGE.
//
// History:
//   • Task 47-50: served text/html — believed broken (Supabase was thought to
//     rewrite every text/html response to text/plain), users saw raw source.
//   • Task 51a: moved to GitHub Pages — repo is PRIVATE, Pages needs a paid
//     plan, the deploy workflow was also corrupted (`branches: ain]`) → 404.
//   • Task 51b/c: 302-redirects to the raw mp4/jpg/txt artifact — rendered,
//     but with ZERO post UI (no header, no logo, no download button, no
//     author, no app CTA) → "link kholo to sirf file dikhti hai".
//   • Task 52 (NOW): RE-PROBED the gateway live with a dedicated html-test
//     function → `content-type: text/html; charset=utf-8` arrives at the
//     browser UNTOUCHED. The old rewrite claim was wrong (or the platform
//     changed). So the function again serves a complete server-rendered page.
//
// Why server-rendered (not client-fetch):
//   • OG/Twitter meta tags carry the REAL post title, description and image
//     → WhatsApp/Facebook/X link previews show the actual post, not generic
//     branding.
//   • Works without JS, instant first paint, no CORS concerns.
//
// Same endpoint as before (`/functions/v1/share-landing?id=<uuid>`) — the app,
// already-shared links and the shared_post_bubble regex all keep working with
// ZERO app update. verify_jwt = false (shared links open for logged-out users).

import { createClient } from "npm:@supabase/supabase-js@2";

const admin = createClient(
  Deno.env.get("SUPABASE_URL")!,
  Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
);

const PLAY_STORE =
  "https://play.google.com/store/apps/details?id=com.shabdika.app";
const OG_LOGO =
  "https://bgfkcspiofokvgkriptv.supabase.co/storage/v1/object/public/post_media/branding/shabdika-og-logo.png";

interface PostRow {
  id: string;
  type: string;
  title: string | null;
  content: string | null;
  caption: string | null;
  video_url: string | null;
  audio_url: string | null;
  cover_image_url: string | null;
  author_uid: string;
  author_name: string;
  author_username: string | null;
  author_image: string | null;
  is_public: boolean | null;
  likes_count: number | null;
  reposts_count: number | null;
  comments_count: number | null;
  created_at: string;
}

// ───────────────────────────── escaping helpers ─────────────────────────────
function esc(v: unknown): string {
  return String(v ?? "")
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&#39;");
}

function fmtCount(n: number | null | undefined): string {
  const v = n ?? 0;
  if (v >= 1000000) return (v / 1000000).toFixed(1).replace(/\.0$/, "") + "M";
  if (v >= 1000) return (v / 1000).toFixed(1).replace(/\.0$/, "") + "K";
  return String(v);
}

function fmtDate(iso: string): string {
  try {
    return new Date(iso).toLocaleDateString("en-IN", {
      day: "numeric",
      month: "short",
      year: "numeric",
    });
  } catch (_) {
    return "";
  }
}

function snippet(post: PostRow): string {
  return post.title?.trim() || post.content?.trim() ||
    post.caption?.trim() || "";
}

// ───────────────────────────── page shell ───────────────────────────────────
function headerBar(showDownload = true): string {
  return `
  <header class="topbar">
    <a class="brand" href="shabdika://open" aria-label="Shabdika">
      <span class="brand-mark">श</span>
      <span class="brand-text">
        <span class="brand-name">Shabdika</span>
        <span class="brand-tag">Where words become feelings</span>
      </span>
    </a>
    ${showDownload
      ? `<a class="dl-btn" href="${PLAY_STORE}" rel="noopener">
          <svg viewBox="0 0 24 24" width="16" height="16" fill="currentColor" aria-hidden="true"><path d="M12 3v10.6l-3.8-3.8-1.4 1.4L13 17.4l6.2-6.2-1.4-1.4-3.8 3.8V3h-2zM5 19v2h16v-2H5z"/></svg>
          <span>Get App</span>
        </a>`
      : ""}
  </header>`;
}

function page(opts: {
  ogTitle: string;
  ogDesc: string;
  ogImage: string;
  canonicalId?: string;
  body: string;
}): string {
  const shareUrl = opts.canonicalId
    ? `https://bgfkcspiofokvgkriptv.supabase.co/functions/v1/share-landing?id=${encodeURIComponent(opts.canonicalId)}`
    : "https://bgfkcspiofokvgkriptv.supabase.co/functions/v1/share-landing";
  return `<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8"/>
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover"/>
<title>${esc(opts.ogTitle)} — Shabdika</title>
<meta name="description" content="${esc(opts.ogDesc)}"/>
<meta property="og:title" content="${esc(opts.ogTitle)}"/>
<meta property="og:description" content="${esc(opts.ogDesc)}"/>
<meta property="og:site_name" content="Shabdika"/>
<meta property="og:type" content="article"/>
<meta property="og:url" content="${shareUrl}"/>
<meta property="og:image" content="${esc(opts.ogImage)}"/>
<meta name="twitter:card" content="summary_large_image"/>
<meta name="twitter:title" content="${esc(opts.ogTitle)}"/>
<meta name="twitter:description" content="${esc(opts.ogDesc)}"/>
<meta name="twitter:image" content="${esc(opts.ogImage)}"/>
<meta name="theme-color" content="#17091f"/>
<link rel="icon" href="${OG_LOGO}"/>
<style>
  :root { color-scheme: dark; }
  * { margin: 0; padding: 0; box-sizing: border-box; }
  html { -webkit-text-size-adjust: 100%; }
  body {
    font-family: -apple-system, "Segoe UI", Roboto, "Noto Sans Devanagari", sans-serif;
    background: radial-gradient(1200px 600px at 50% -10%, #3d1146 0%, #17091f 45%, #0d0713 100%);
    color: #f3eef9; min-height: 100vh;
  }
  /* FIXED HEADER BAR — stays on top while the post scrolls under it */
  .topbar {
    position: fixed; top: 0; left: 0; right: 0; z-index: 50;
    display: flex; align-items: center; justify-content: space-between;
    padding: 10px max(14px, env(safe-area-inset-left)) 10px max(14px, env(safe-area-inset-right));
    background: rgba(23, 9, 31, .82);
    -webkit-backdrop-filter: blur(14px); backdrop-filter: blur(14px);
    border-bottom: 1px solid rgba(255,255,255,.08);
    padding-top: max(10px, env(safe-area-inset-top));
  }
  .brand { display: flex; align-items: center; gap: 10px; text-decoration: none; color: inherit; }
  .brand-mark {
    width: 40px; height: 40px; border-radius: 12px; display: grid; place-items: center;
    background: linear-gradient(135deg, #4a145c, #9b30d0); color: #fff;
    font-size: 21px; font-weight: 700; box-shadow: 0 6px 22px rgba(155,48,208,.45);
    flex: 0 0 auto;
  }
  .brand-text { display: flex; flex-direction: column; line-height: 1.15; }
  .brand-name { font-size: 18px; font-weight: 700; letter-spacing: .3px; }
  .brand-tag { font-size: 10.5px; color: #b9a8d4; }
  .dl-btn {
    display: inline-flex; align-items: center; gap: 7px;
    padding: 9px 16px; border-radius: 999px; text-decoration: none;
    background: linear-gradient(135deg, #ffd76a, #f0a832); color: #2b1601;
    font-weight: 700; font-size: 13.5px; letter-spacing: .2px;
    box-shadow: 0 6px 18px rgba(240,168,50,.35);
  }
  .dl-btn:active { transform: scale(.97); }
  main { width: 100%; max-width: 540px; margin: 0 auto; padding: 86px 16px 44px; }
  .card {
    background: rgba(255,255,255,.045); border: 1px solid rgba(255,255,255,.09);
    border-radius: 22px; padding: 20px; -webkit-backdrop-filter: blur(6px); backdrop-filter: blur(6px);
  }
  .author { display: flex; align-items: center; gap: 12px; margin-bottom: 16px; }
  .avatar, .avatar-ph {
    width: 46px; height: 46px; border-radius: 50%; object-fit: cover; flex: 0 0 auto;
    background: #4a145c;
  }
  .avatar-ph {
    background: linear-gradient(135deg, #4a145c, #9b30d0);
    display: grid; place-items: center; font-weight: 700; font-size: 19px; color: #fff;
  }
  .a-name { font-weight: 700; font-size: 15.5px; }
  .a-sub { font-size: 12.5px; color: #b9a8d4; }
  .title { font-size: 21px; font-weight: 700; line-height: 1.35; margin-bottom: 10px; }
  .poem {
    font-size: 16.5px; line-height: 1.75; white-space: pre-wrap; word-break: break-word;
    color: #ece4f6; padding: 4px 2px;
  }
  .divider { width: 46px; height: 2px; border-radius: 2px; margin: 14px auto;
    background: linear-gradient(90deg, transparent, #ffd76a, transparent); }
  video { width: 100%; max-height: 72vh; border-radius: 16px; background: #000; margin-bottom: 14px; display: block; }
  .photo-frame { background: rgba(0,0,0,.35); border-radius: 16px; margin-bottom: 14px; overflow: hidden; }
  .photo-frame img { width: 100%; max-height: 72vh; object-fit: contain; display: block; }
  audio { width: 100%; margin-bottom: 14px; }
  .audio-art {
    height: 190px; border-radius: 16px; margin-bottom: 14px; display: grid; place-items: center;
    background: linear-gradient(135deg, #3d1146, #6a0dAD);
  }
  .audio-art img { width: 100%; height: 100%; object-fit: cover; border-radius: 16px; }
  .audio-art span { font-size: 58px; }
  .caption { font-size: 15px; line-height: 1.65; white-space: pre-wrap; word-break: break-word; color: #ece4f6; margin-bottom: 14px; }
  .counts { display: flex; gap: 18px; padding-top: 14px; border-top: 1px solid rgba(255,255,255,.09); font-size: 13.5px; color: #cbbfe0; }
  .counts b { color: #ffd76a; font-weight: 700; }
  .cta {
    display: flex; align-items: center; justify-content: center; gap: 9px; width: 100%;
    margin-top: 18px; padding: 15px; border-radius: 14px; text-decoration: none;
    font-weight: 700; font-size: 15.5px; color: #fff;
    background: linear-gradient(135deg, #4a145c, #9b30d0); box-shadow: 0 8px 26px rgba(155,48,208,.4);
  }
  .cta.secondary {
    background: transparent; color: #ffd76a; border: 1.5px solid rgba(255,215,106,.55);
    box-shadow: none; margin-top: 10px; font-size: 14px; padding: 13px;
  }
  .foot { margin-top: 24px; text-align: center; font-size: 12.5px; color: #8d7cab; line-height: 1.6; }
  .state { text-align: center; padding: 60px 18px 30px; }
  .state .logo-big {
    width: 84px; height: 84px; border-radius: 24px; margin: 0 auto 18px; display: grid; place-items: center;
    background: linear-gradient(135deg, #4a145c, #9b30d0); font-size: 42px; font-weight: 700;
    box-shadow: 0 10px 34px rgba(155,48,208,.5);
  }
  .state h1 { font-size: 20px; margin-bottom: 8px; }
  .state p { font-size: 14px; color: #b9a8d4; line-height: 1.6; margin-bottom: 20px; }
</style>
</head>
<body>
${headerBar()}
<main>
${opts.body}
</main>
</body>
</html>`;
}

function authorRow(post: PostRow): string {
  const username = post.author_username ? `@${post.author_username}` : "Writer";
  const initial = (post.author_name || "W").trim().charAt(0).toUpperCase();
  return `
    <div class="author">
      ${post.author_image
        ? `<img class="avatar" src="${esc(post.author_image)}" alt="${esc(post.author_name)}" referrerpolicy="no-referrer"/>`
        : `<div class="avatar-ph">${esc(initial)}</div>`}
      <div>
        <div class="a-name">${esc(post.author_name || "Writer")}</div>
        <div class="a-sub">${esc(username)} · ${esc(fmtDate(post.created_at))}</div>
      </div>
    </div>`;
}

function countsRow(post: PostRow): string {
  return `
    <div class="counts">
      <span>♥ <b>${esc(fmtCount(post.likes_count))}</b></span>
      <span>💬 <b>${esc(fmtCount(post.comments_count))}</b></span>
      <span>↻ <b>${esc(fmtCount(post.reposts_count))}</b></span>
    </div>`;
}

function appCtas(post: PostRow): string {
  return `
    <a class="cta" href="shabdika://post/${encodeURIComponent(post.id)}">Open in the Shabdika app</a>
    <a class="cta secondary" href="${PLAY_STORE}" rel="noopener">Get it on Google Play — it's free</a>`;
}

// ───────────────────────────── state pages ──────────────────────────────────
function unavailablePage(reason: string): string {
  return page({
    ogTitle: "Shabdika — Poetry, Ghazals & Stories",
    ogDesc: "Where words become feelings. Read and share poetry on Shabdika.",
    ogImage: OG_LOGO,
    body: `
    <div class="state">
      <div class="logo-big">श</div>
      <h1>This post isn't available</h1>
      <p>${esc(reason)} It may have been deleted or made private by its author.</p>
      <a class="cta" href="${PLAY_STORE}" rel="noopener">Get the Shabdika app</a>
    </div>
    <div class="foot">Shabdika · Where words become feelings</div>`,
  });
}

function defaultLandingPage(): string {
  return page({
    ogTitle: "Shabdika — Poetry, Ghazals & Stories",
    ogDesc: "Where words become feelings. Read and share poetry on Shabdika.",
    ogImage: OG_LOGO,
    body: `
    <div class="state">
      <div class="logo-big">श</div>
      <h1>Welcome to Shabdika</h1>
      <p>A home for poetry, ghazals, stories and voice.<br/>Open a shared post link to read it right here.</p>
      <a class="cta" href="${PLAY_STORE}" rel="noopener">Get the Shabdika app</a>
    </div>
    <div class="foot">Shabdika · Where words become feelings</div>`,
  });
}

function redirect(location: string): Response {
  return new Response(null, {
    status: 302,
    headers: { location, "cache-control": "no-store" },
  });
}

// ───────────────────────────────── handler ─────────────────────────────────
// Task 52b — hard lesson verified live: the Supabase *.supabase.co gateway
// SANDBOXES text/html responses from edge functions (rewrites content-type to
// text/plain + nosniff) as an anti-phishing measure. It is ALSO intermittent —
// a tiny probe page slipped through once, the real page got clobbered minutes
// later, which is exactly why users kept seeing raw source code.
//
// FINAL ARCHITECTURE (permanent):
//   • The real landing page lives on GitHub Pages (public repo
//     shabdika-landing → fahadqazi1111-dot.github.io/shabdika-landing) —
//     GitHub serves text/html reliably.
//   • This function stays the CANONICAL share URL (app + old links unchanged)
//     and acts as a privacy-aware redirector: with service-role data it decides
//     between the post view (?id=…) and the unavailable view (?status=…).
//     Private/missing ids never reach the static page with their uuid.
//   • Without LANDING_BASE set it still serves the server-rendered page below
//     as a best-effort fallback (sandboxed rendering is better than a dead
//     link).
Deno.serve(async (req: Request) => {
  const url = new URL(req.url);
  const id = (url.searchParams.get("id") ?? "").trim();
  const uuidOk = /^[0-9a-fA-F-]{8,40}$/.test(id);

  const landingBase = Deno.env.get("LANDING_BASE")?.replace(/\/+$/, "");

  // Resolve post availability once (service role) — used by BOTH paths.
  let post: PostRow | null = null;
  if (uuidOk) {
    try {
      const { data } = await admin
        .from("posts")
        .select(
          "id,type,title,content,caption,video_url,audio_url,cover_image_url,author_uid,author_name,author_username,author_image,is_public,likes_count,reposts_count,comments_count,created_at",
        )
        .eq("id", id)
        .eq("is_deleted", false)
        .eq("status", "published")
        .maybeSingle();
      post = data as PostRow | null;
    } catch (e) {
      console.error("share-landing: post fetch failed", e);
    }
    // Drafts / private posts are never publicly viewable.
    if (post && post.is_public === false) post = null;
    if (post) {
      try {
        const { data: author } = await admin
          .from("users")
          .select("is_private")
          .eq("uid", post.author_uid)
          .maybeSingle();
        if (author?.is_private === true) post = null;
      } catch (_) {
        /* users table hiccup → stay permissive, post data itself is public */
      }
    }
  }

  // Preferred path: 302 to the GitHub Pages landing (real text/html host).
  if (landingBase) {
    if (!uuidOk) return redirect(landingBase); // welcome view
    if (!post) return redirect(`${landingBase}?status=unavailable`);
    return redirect(`${landingBase}?id=${encodeURIComponent(post.id)}`);
  }

  // Fallback: serve the server-rendered page right here (may be sandboxed).
  if (!uuidOk || !post) {
    return new Response(
      uuidOk
        ? unavailablePage("We couldn't find this post.")
        : defaultLandingPage(),
      {
        status: 200,
        headers: {
          "content-type": "text/html; charset=utf-8",
          "cache-control": "public, max-age=60",
        },
      },
    );
  }

  const shareDesc = snippet(post) ||
    "Read this post on Shabdika — where words become feelings.";
  const ogImage = post.cover_image_url || OG_LOGO;

  // ── media block by post type ──
  let media = "";
  if (post.type === "reel" && post.video_url) {
    media = `
    <video controls playsinline preload="metadata"
      poster="${esc(post.cover_image_url ?? "")}">
      <source src="${esc(post.video_url)}" type="video/mp4"/>
      Your browser doesn't support embedded videos.
    </video>`;
  } else if (post.type === "photo" && post.cover_image_url) {
    media = `
    <div class="photo-frame">
      <img src="${esc(post.cover_image_url)}" alt="${esc(post.title || "Photo by " + (post.author_name || "a writer"))}"/>
    </div>`;
  } else if (post.type === "audio" && post.audio_url) {
    media = `
    <div class="audio-art">${
      post.cover_image_url
        ? `<img src="${esc(post.cover_image_url)}" alt="cover"/>`
        : "<span>🎵</span>"
    }</div>
    <audio controls preload="metadata" src="${esc(post.audio_url)}"></audio>`;
  }

  // Caption for photo/reel/audio posts; full body for text posts.
  const textBlock = media
    ? (post.caption?.trim() || post.title?.trim()
        ? `<div class="caption">${esc(post.caption?.trim() || post.title?.trim() || "")}</div>`
        : "")
    : `
    ${post.title?.trim() ? `<div class="title">${esc(post.title.trim())}</div>` : ""}
    ${post.content?.trim() ? `<div class="divider"></div><div class="poem">${esc(post.content.trim())}</div>`
        : (post.caption?.trim() ? `<div class="poem">${esc(post.caption.trim())}</div>` : "")}`;

  const body = `
    <div class="card">
      ${authorRow(post)}
      ${media}
      ${textBlock}
      ${countsRow(post)}
    </div>
    ${appCtas(post)}
    <div class="foot">Shabdika · Where words become feelings<br/>Poetry · Ghazals · Stories · Voice</div>`;

  return new Response(page({
    ogTitle: post.title?.trim() || `${post.author_name || "A writer"} on Shabdika`,
    ogDesc: shareDesc.length > 160 ? shareDesc.slice(0, 157) + "…" : shareDesc,
    ogImage,
    canonicalId: post.id,
    body,
  }), {
    status: 200,
    headers: { "content-type": "text/html; charset=utf-8", "cache-control": "public, max-age=120" },
  });
});
