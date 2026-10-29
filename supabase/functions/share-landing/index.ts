// Shabdika — share-landing edge function (Task 51)
//
// WHY REDIRECTS: Supabase's edge gateway refuses to render HTML anywhere on
// *.supabase.co — EVERY text/html (and even application/xhtml+xml) response
// from edge functions AND storage is rewritten to `text/plain` + nosniff +
// `content-disposition: attachment` + a sandboxing CSP, so browsers show the
// raw source code instead of a page. Probed exhaustively: nothing HTML-ish
// survives, and SVG gets forced into a download via attachment.
//
// What DOES render inline and unclobbered on Supabase Storage:
//   • video/mp4   → browser video player
//   • image/png|jpeg → browser image viewer
//   • audio/*     → browser audio player
//   • text/plain  → browser text view
//
// So this function answers every share link with a 302 to the best
// browser-renderable artifact for that post:
//
//   reel  + video        → the reel MP4 itself
//   any post + cover img → the cover image
//   audio   (no cover)   → the audio file
//   text-only poetry     → a formatted plain-text card, generated right here
//                          and uploaded to Storage
//   unknown / deleted    → the Play Store page
//
// UPGRADE PATH: once a real HTML landing page exists on a host that can serve
// text/html (e.g. GitHub Pages), set the function secret
//   LANDING_BASE=https://…/
// and this function will 302 every share link to `$LANDING_BASE/?id=<uuid>`
// instead — no app update required, all old links keep working.
//
//   GET /functions/v1/share-landing?id=<post-uuid>
//   verify_jwt = false  (shared links must open for logged-out users)
import { createClient } from "npm:@supabase/supabase-js@2";

const admin = createClient(
  Deno.env.get("SUPABASE_URL")!,
  Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
);

const CARDS_BUCKET = "post_media";
const CARDS_PREFIX = "landing-cards";
const PLAY_STORE =
  "https://play.google.com/store/apps/details?id=com.shabdika.app";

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
  likes_count: number | null;
  reposts_count: number | null;
  comments_count: number | null;
  created_at: string;
}

function snippet(post: PostRow): string {
  return post.title?.trim() || post.content?.trim() ||
    post.caption?.trim() || "";
}

// ─────────────────────── plain-text card generator ────────────────────────
// Storage serves text/plain INLINE (unlike html/svg), so a text-only poem
// becomes a readable, branded page in any browser.
function poemCardTxt(post: PostRow): string {
  const line = "────────────────────────────";
  const raw = snippet(post) || "A moment from the world of words";
  const title = post.title?.trim() ?? "";
  const body = title
    ? (post.content?.trim() || post.caption?.trim() || "")
    : raw;
  const author = post.author_username
    ? `@${post.author_username}`
    : (post.author_name || "Writer");

  const parts: string[] = [
    "शब्दिका · Shabdika",
    "Where words become feelings",
    line,
    "",
  ];
  if (title) parts.push(title.toUpperCase(), "");
  if (body) parts.push(body, "");
  parts.push(
    `${line}`,
    `♥ ${fmtCount(post.likes_count)}    ↻ ${fmtCount(post.reposts_count)}    💬 ${fmtCount(post.comments_count)}`,
    `— ${author} · ${fmtDate(post.created_at)}`,
    "",
    `${line}`,
    "Open in the Shabdika app:",
    `shabdika://post/${post.id}`,
    `Get the app: ${PLAY_STORE}`,
  );
  // UTF-8 BOM — even if Storage ever drops the charset parameter, browsers
  // honor a BOM and decode Devanagari correctly instead of showing mojibake.
  return "\uFEFF" + parts.join("\n");
}

async function uploadCard(
  path: string,
  body: string,
  contentType: string,
): Promise<string | null> {
  try {
    // Task 51: pass the body as raw BYTES plus an explicit contentType.
    // Uploading a Blob makes Storage inherit the Blob's type WITHOUT the
    // charset parameter → "text/plain" alone → browsers decode UTF-8 poems
    // as Latin-1 (mojibake). Raw bytes + contentType keep "; charset=utf-8".
    const bytes = new TextEncoder().encode(body);
    const { error } = await admin.storage
      .from(CARDS_BUCKET)
      .upload(path, bytes, {
        contentType,
        upsert: true,
        cacheControl: "60",
      });
    if (error) throw error;
    return `${Deno.env.get("SUPABASE_URL")}/storage/v1/object/public/${CARDS_BUCKET}/${path}`;
  } catch (e) {
    console.error("share-landing: card upload failed", e);
    return null;
  }
}

function redirect(location: string): Response {
  return new Response(null, {
    status: 302,
    headers: {
      location,
      "cache-control": "no-store",
    },
  });
}

// ───────────────────────────────── handler ─────────────────────────────────

Deno.serve(async (req: Request) => {
  const url = new URL(req.url);
  const id = url.searchParams.get("id") ?? "";

  // Preferred path once a real HTML landing page exists elsewhere.
  const landingBase = Deno.env.get("LANDING_BASE");
  if (landingBase) {
    return redirect(
      id ? `${landingBase}?id=${encodeURIComponent(id)}` : landingBase,
    );
  }

  const uuidOk = /^[0-9a-fA-F-]{8,40}$/.test(id);
  let post: PostRow | null = null;

  if (uuidOk) {
    try {
      const { data } = await admin
        .from("posts")
        .select(
          "id,type,title,content,caption,video_url,audio_url,cover_image_url,author_name,author_username,likes_count,reposts_count,comments_count,created_at",
        )
        .eq("id", id)
        .eq("is_deleted", false)
        .maybeSingle();
      post = data as PostRow | null;
    } catch (e) {
      console.error("share-landing: post fetch failed", e);
    }
  }

  if (!post) return redirect(PLAY_STORE);

  // 1. Reels → the video itself.
  if (post.type === "reel" && post.video_url) {
    return redirect(post.video_url);
  }
  // 2. Any post with a cover image → the image.
  if (post.cover_image_url) {
    return redirect(post.cover_image_url);
  }
  // 3. Audio posts without a cover → the audio file.
  if (post.audio_url) {
    return redirect(post.audio_url);
  }
  // 4. Text-only poetry → formatted plain-text card (renders inline).
  const txt = poemCardTxt(post);
  const cardUrl = await uploadCard(
    `${CARDS_PREFIX}/${post.id}.txt`,
    txt,
    "text/plain; charset=utf-8",
  );
  if (cardUrl) return redirect(cardUrl);

  // Last resort.
  return redirect(PLAY_STORE);
});
