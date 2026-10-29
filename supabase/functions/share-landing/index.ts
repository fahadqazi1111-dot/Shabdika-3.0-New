// Shabdika — share-landing edge function (Task 47)
// Serves a branded OG-tagged HTML page for any shared post so links opened
// from WhatsApp / X / Facebook / Instagram / browser NEVER hit a 404 again.
//
//   GET /functions/v1/share-landing?id=<post-uuid>
//
// Replaces the old https://shabkda-4a767.web.app/post/<id> Firebase link.
// deploy: verify_jwt = false  (shared links must open for logged-out users)
import { createClient } from "npm:@supabase/supabase-js@2";

const admin = createClient(
  Deno.env.get("SUPABASE_URL")!,
  Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
);

function esc(v: unknown): string {
  return String(v ?? "")
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&#39;");
}

interface PostRow {
  id: string;
  type: string;
  title: string | null;
  content: string | null;
  caption: string | null;
  video_url: string | null;
  audio_url: string | null;
  cover_image_url: string | null;
  author_name: string;
  author_username: string | null;
  author_image: string | null;
  background_color: string | null;
  text_color: string | null;
  likes_count: number | null;
  reposts_count: number | null;
  comments_count: number | null;
  created_at: string;
}

function fmtCount(n: number | null | undefined): string {
  const v = n ?? 0;
  if (v >= 1000000) return (v / 1000000).toFixed(1).replace(/\.0$/, "") + "M";
  if (v >= 1000) return (v / 1000).toFixed(1).replace(/\.0$/, "") + "K";
  return String(v);
}

// Task 48 — store links come from admin_config (admin dashboard → Store
// Links). Returns per-platform href + label; null when the admin hasn't set
// the link for that platform yet.
async function storeLinkFor(ua: string): Promise<{ href: string; label: string } | null> {
  try {
    const { data } = await admin
      .from("admin_config")
      .select("key,value")
      .in("key", ["playstore_url", "appstore_url"]);
    const links: Record<string, string> = {};
    for (const r of (data ?? []) as Array<{ key: string; value: string }>) {
      if (r.value && r.value.trim()) links[r.key] = r.value.trim();
    }
    if (/android/i.test(ua) && links["playstore_url"]) {
      return { href: links["playstore_url"], label: "Get the Android app" };
    }
    if (/iphone|ipad|ipod/i.test(ua) && links["appstore_url"]) {
      return { href: links["appstore_url"], label: "Get the iOS app" };
    }
    if (links["playstore_url"] || links["appstore_url"]) {
      return {
        href: links["playstore_url"] ?? links["appstore_url"],
        label: "Get the Shabdika app",
      };
    }
  } catch (_) {
    // admin_config missing / RLS block → no download button, page still works
  }
  return null;
}

function downloadButtonCta(link: { href: string; label: string } | null): string {
  if (!link) return "";
  return `<a class="cta secondary" href="${esc(link.href)}">${esc(link.label)}</a>`;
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

function snippet(post: PostRow, max = 140): string {
  const raw = post.title?.trim() || post.content?.trim() ||
    post.caption?.trim() || "A moment from the world of words";
  return raw.length > max ? raw.slice(0, max).trim() + "…" : raw;
}

// Build marker — lets us verify EXACTLY which bundle is live in production
// (guards against stale/failed deployments serving old code silently).
const BUILD_MARKER = `sl-v7-build-20261029T1046Z`;

function baseShell(title: string, desc: string, image: string | null, body: string): string {
  return `<!DOCTYPE html>
<!-- ${BUILD_MARKER} -->
<html lang="en">
<head>
<meta charset="utf-8"/>
<meta name="viewport" content="width=device-width, initial-scale=1"/>
<title>${esc(title)} · शब्दिका</title>
<meta name="description" content="${esc(desc)}"/>
${image ? `<meta property="og:image" content="${esc(image)}"/>` : ""}
<meta property="og:title" content="${esc(title)}"/>
<meta property="og:description" content="${esc(desc)}"/>
<meta property="og:site_name" content="Shabdika"/>
<meta property="og:type" content="article"/>
<meta name="twitter:card" content="${image ? "summary_large_image" : "summary"}"/>
<style>
  :root { color-scheme: dark; }
  * { margin: 0; padding: 0; box-sizing: border-box; }
  body {
    font-family: -apple-system, "Segoe UI", Roboto, "Noto Sans Devanagari", sans-serif;
    background: radial-gradient(1200px 600px at 50% -10%, #3d1146 0%, #17091f 45%, #0d0713 100%);
    color: #f3eef9; min-height: 100vh; display: flex; flex-direction: column; align-items: center;
    padding: 28px 16px 40px;
  }
  .wrap { width: 100%; max-width: 520px; }
  .brand { display: flex; align-items: center; gap: 10px; margin-bottom: 18px; }
  .brand-mark {
    width: 40px; height: 40px; border-radius: 12px; display: grid; place-items: center;
    background: linear-gradient(135deg, #4a145c, #9b30d0); color: #fff;
    font-size: 20px; font-weight: 700; box-shadow: 0 6px 22px rgba(155,48,208,.45);
  }
  .brand-name { font-size: 19px; font-weight: 700; letter-spacing: .3px; }
  .brand-tag { font-size: 11.5px; color: #b9a8d4; }
  .card {
    background: rgba(255,255,255,.045); border: 1px solid rgba(255,255,255,.09);
    border-radius: 22px; padding: 22px 20px; backdrop-filter: blur(6px);
  }
  .author { display: flex; align-items: center; gap: 12px; margin-bottom: 16px; }
  .avatar { width: 46px; height: 46px; border-radius: 50%; object-fit: cover; background: #4a145c; }
  .avatar-ph { width: 46px; height: 46px; border-radius: 50%; background: linear-gradient(135deg,#4a145c,#9b30d0); display: grid; place-items: center; font-weight: 700; font-size: 18px; }
  .a-name { font-weight: 700; font-size: 15.5px; }
  .a-sub { font-size: 12.5px; color: #b9a8d4; }
  .title { font-size: 21px; font-weight: 700; line-height: 1.35; margin-bottom: 10px; }
  .content { font-size: 16px; line-height: 1.7; white-space: pre-wrap; color: #ece4f6; margin-bottom: 14px; }
  video { width: 100%; max-height: 68vh; border-radius: 16px; background: #000; margin-bottom: 14px; }
  .counts { display: flex; gap: 18px; padding-top: 14px; border-top: 1px solid rgba(255,255,255,.09); font-size: 13.5px; color: #cbbfe0; }
  .counts b { color: #ffd76a; font-weight: 700; }
  .cta {
    display: block; width: 100%; margin-top: 18px; padding: 15px; text-align: center;
    border-radius: 14px; text-decoration: none; font-weight: 700; font-size: 15.5px; color: #fff;
    background: linear-gradient(135deg, #4a145c, #9b30d0); box-shadow: 0 8px 26px rgba(155,48,208,.4);
  }
  .hint { text-align: center; font-size: 12px; color: #9c8bb8; margin-top: 10px; display: none; }
  .cta.secondary {
    background: transparent; color: #ffd76a; border: 1.5px solid rgba(255, 215, 106, .55);
    box-shadow: none; margin-top: 10px; font-size: 14px; padding: 13px;
  }
  .foot { margin-top: 22px; text-align: center; font-size: 12.5px; color: #8d7cab; }
  .err-title { font-size: 44px; margin-bottom: 8px; }
</style>
</head>
<body>
  <div class="wrap">
    <div class="brand">
      <div class="brand-mark">श</div>
      <div>
        <div class="brand-name">Shabdika</div>
        <div class="brand-tag">Where words become feelings</div>
      </div>
    </div>
    ${body}
  </div>
</body>
</html>`;
}

async function render(id: string, ua: string): Promise<string> {
  const uuidOk = /^[0-9a-fA-F-]{8,40}$/.test(id);
  let post: PostRow | null = null;

  if (uuidOk) {
    const { data } = await admin
      .from("posts")
      .select("id,type,title,content,caption,video_url,audio_url,cover_image_url,author_name,author_username,author_image,background_color,text_color,likes_count,reposts_count,comments_count,created_at")
      .eq("id", id)
      .eq("is_deleted", false)
      .maybeSingle();
    post = data as PostRow | null;
  }
  const storeCta = await storeLinkFor(ua);

  if (!post) {
    return baseShell(
      "Post not found",
      "This post is no longer available — explore more beautiful writing on Shabdika",
      null,
      `<div class="card" style="text-align:center; padding:36px 20px;">
        <div class="err-title">🪶</div>
        <div class="title">This post isn't available</div>
        <div class="content" style="margin-bottom:0;">It may have been deleted, or the link is incomplete.<br/>Open the Shabdika app — amazing new writing is waiting for you.</div>
        <a class="cta" href="shabdika://home">Open Shabdika</a>
        ${downloadButtonCta(storeCta)}
      </div>`,
    );
  }

  const deepLink = `shabdika://post/${esc(post.id)}`;
  const authorInitial = (post.author_name || "W").trim().charAt(0).toUpperCase();
  const isReel = post.type === "reel" && post.video_url;
  const mediaBlock = isReel
    ? `<video controls preload="metadata" playsinline poster="${esc(post.cover_image_url)}"><source src="${esc(post.video_url)}"/></video>`
    : (post.cover_image_url
      ? `<img src="${esc(post.cover_image_url)}" style="width:100%; border-radius:16px; margin-bottom:14px; object-fit:cover; max-height:60vh;"/>`
      : "");
  const audioBlock = !isReel && post.audio_url
    ? `<audio controls preload="metadata" style="width:100%; margin-bottom:14px;"><source src="${esc(post.audio_url)}"/></audio>`
    : "";

  const title = post.title?.trim() || snippet(post, 60);
  const desc = `${post.author_name} · ${snippet(post, 100)}`;

  const body = `
    <div class="card">
      <div class="author">
        ${post.author_image
          ? `<img class="avatar" src="${esc(post.author_image)}" alt="${esc(post.author_name)}"/>`
          : `<div class="avatar-ph">${esc(authorInitial)}</div>`}
        <div>
          <div class="a-name">${esc(post.author_name || "Writer")}</div>
          <div class="a-sub">${post.author_username ? "@" + esc(post.author_username) + " · " : ""}${esc(fmtDate(post.created_at))}</div>
        </div>
      </div>
      ${mediaBlock}
      ${audioBlock}
      ${post.title ? `<div class="title">${esc(post.title)}</div>` : ""}
      ${post.content ? `<div class="content">${esc(post.content)}</div>` : ""}
      ${post.caption && !post.content ? `<div class="content">${esc(post.caption)}</div>` : ""}
      <div class="counts">
        <span>❤️ <b>${fmtCount(post.likes_count)}</b></span>
        <span>🔁 <b>${fmtCount(post.reposts_count)}</b></span>
        <span>💬 <b>${fmtCount(post.comments_count)}</b></span>
      </div>
      <a class="cta" id="open" href="${deepLink}">Open in the Shabdika app</a>
      ${downloadButtonCta(storeCta)}
      <div class="hint" id="hint">App didn't open? Install Shabdika from the Play Store.</div>
    </div>
    <div class="foot">Shabdika · Where words become feelings</div>
    <script>
      document.getElementById("open").addEventListener("click", function () {
        setTimeout(function () {
          var h = document.getElementById("hint");
          if (h && document.visibilityState !== "hidden") h.style.display = "block";
        }, 1600);
      });
    </script>`;

  return baseShell(title, desc, post.cover_image_url ?? (isReel ? post.video_url : null), body);
}

Deno.serve(async (req: Request) => {
  const url = new URL(req.url);
  const id = url.searchParams.get("id") ?? "";
  const ua = req.headers.get("user-agent") ?? "";
  try {
    const html = await render(id, ua);
    return new Response(html, {
      status: 200,
      headers: {
        "content-type": "text/html; charset=utf-8",
        "cache-control": "public, max-age=60",
      },
    });
  } catch (e) {
    return new Response(
      baseShell("Shabdika", "Shabdika — where words become feelings", null,
        `<div class="card" style="text-align:center;"><div class="title">Something went wrong</div><div class="content">Please try again in a little while.</div><a class="cta" href="shabdika://home">Open Shabdika</a></div>`),
      { status: 200, headers: { "content-type": "text/html; charset=utf-8" } },
    );
  }
});
