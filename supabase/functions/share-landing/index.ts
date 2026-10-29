// Shabdika — share-landing edge function (Task 51)
//
// WHY REDIRECTS: Supabase's edge gateway rewrites EVERY text/html response
// (functions AND storage) to `text/plain` + `x-content-type-options: nosniff`
// + a sandboxing CSP — browsers therefore render the raw HTML source instead
// of the page. Probed exhaustively (all header strategies, xhtml, blob bodies,
// status codes, storage uploads): nothing HTML-ish survives on *.supabase.co.
// HTTP redirects, however, pass through perfectly — and Storage happily serves
// images / video / audio / svg with their real content types.
//
// So this function NEVER renders HTML anymore. It answers with a 302 to the
// best browser-renderable artifact for the post:
//
//   reel  + video        → the reel MP4 itself (browser video player)
//   any post + cover img → the cover image (browser image viewer)
//   audio   (no cover)   → the audio file (browser audio player)
//   text-only poetry     → a branded SVG poem card, generated right here and
//                          uploaded to Storage (image/svg+xml renders natively)
//   unknown / deleted    → a static "not available" SVG card
//
// UPGRADE PATH: when a real HTML landing page is available on a host that can
// serve text/html (e.g. GitHub Pages), set the function secret
//   LANDING_BASE=https://…/
// and this function will 302 every share link to `$LANDING_BASE/?id=<uuid>`
// instead — no app update required, old links keep working.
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
const NOT_FOUND_CARD = `${CARDS_PREFIX}/_notfound.svg`;

// 1080×1350 (4:5) — Instagram-portrait sized share card.
const W = 1080;
const H = 1350;
const PAD = 110;
const CONTENT_FONT = 44;
const CONTENT_LINE = 66;
const MAX_CONTENT_LINES = 14;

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

// #rgb / #rrggbb (#-optional) → { r, g, b } | null. Same rule as the app's
// _parsePostBgColor for the hex branch (legacy int values are ignored).
function parseHexColor(value: string | null): { r: number; g: number; b: number } | null {
  if (!value) return null;
  const s = value.trim().replace(/^#/, "");
  if (/^[0-9a-fA-F]{6}$/.test(s)) {
    return {
      r: parseInt(s.slice(0, 2), 16),
      g: parseInt(s.slice(2, 4), 16),
      b: parseInt(s.slice(4, 6), 16),
    };
  }
  if (/^[0-9a-fA-F]{3}$/.test(s)) {
    return {
      r: parseInt(s[0] + s[0], 16),
      g: parseInt(s[1] + s[1], 16),
      b: parseInt(s[2] + s[2], 16),
    };
  }
  return null;
}

function luminance(c: { r: number; g: number; b: number }): number {
  const f = (v: number) => {
    const x = v / 255;
    return x <= 0.03928 ? x / 12.92 : Math.pow((x + 0.055) / 1.055, 2.4);
  };
  return 0.2126 * f(c.r) + 0.7152 * f(c.g) + 0.0722 * f(c.b);
}

// Naive width-aware wrap (Devanagari/emoji glyphs vary, so stay conservative).
function wrapText(text: string, maxChars: number): string[] {
  const out: string[] = [];
  for (const para of text.split(/\r?\n/)) {
    if (!para.trim()) {
      out.push("");
      continue;
    }
    let line = "";
    for (const word of para.split(/\s+/)) {
      const candidate = line ? line + " " + word : word;
      if (candidate.length <= maxChars) {
        line = candidate;
      } else {
        if (line) out.push(line);
        line = word;
        while (line.length > maxChars) {
          out.push(line.slice(0, maxChars));
          line = line.slice(maxChars);
        }
      }
    }
    if (line) out.push(line);
  }
  return out;
}

function snippet(post: PostRow): string {
  return post.title?.trim() || post.content?.trim() ||
    post.caption?.trim() || "";
}

// ─────────────────────────── SVG card generator ───────────────────────────

function poemCardSvg(post: PostRow): string {
  const bg = parseHexColor(post.background_color);
  const fg = parseHexColor(post.text_color);

  // Dark theme defaults (match the app's poetry cards).
  const bgIsLight = bg ? luminance(bg) > 0.5 : false;
  const bgColor = bg
    ? `rgb(${bg.r},${bg.g},${bg.b})`
    : "#17091f";
  const textColor = fg
    ? `rgb(${fg.r},${fg.g},${fg.b})`
    : bgIsLight ? "#2a1533" : "#f3eef9";
  const subColor = fg
    ? `rgb(${fg.r},${fg.g},${fg.b})`
    : bgIsLight ? "#8a6f4d" : "#b9a8d4";
  const gold = "#ffd76a";

  const raw = snippet(post) || "A moment from the world of words";
  const isTitle = !!post.title?.trim();

  const titleLines = isTitle
    ? wrapText(raw.toUpperCase(), 30).slice(0, 3)
    : [];
  const bodyText = isTitle
    ? (post.content?.trim() || post.caption?.trim() || "")
    : raw;
  const bodyLines = wrapText(bodyText, 34);
  const truncated = bodyLines.length > MAX_CONTENT_LINES;
  const shownBody = truncated
    ? bodyLines.slice(0, MAX_CONTENT_LINES)
    : bodyLines;

  const titleH = titleLines.length * 58 + (titleLines.length ? 26 : 0);
  const dividerH = titleLines.length || shownBody.length ? 66 : 0;
  const countsH = 74;
  const bodyH = shownBody.length * CONTENT_LINE;
  const blockH = titleH + dividerH + bodyH + countsH;
  let y = Math.max(170, (H - blockH) / 2);

  const parts: string[] = [];

  // Background
  if (bg) {
    parts.push(`<rect width="${W}" height="${H}" fill="${bgColor}"/>`);
  } else {
    parts.push(
      `<defs><radialGradient id="g" cx="50%" cy="0%" r="120%">` +
        `<stop offset="0%" stop-color="#3d1146"/>` +
        `<stop offset="45%" stop-color="#17091f"/>` +
        `<stop offset="100%" stop-color="#0d0713"/>` +
      `</radialGradient></defs>`,
      `<rect width="${W}" height="${H}" fill="url(#g)"/>`,
    );
  }

  const FONT = `-apple-system, 'Segoe UI', Roboto, 'Noto Sans Devanagari', sans-serif`;

  // Title
  for (const line of titleLines) {
    parts.push(
      `<text x="${W / 2}" y="${y}" text-anchor="middle" ` +
        `font-family="${FONT}" font-size="42" font-weight="700" ` +
        `letter-spacing="4" fill="${textColor}">${esc(line)}</text>`,
    );
    y += 58;
  }
  if (titleLines.length) y += 26;

  // Divider
  if (titleLines.length) {
    parts.push(
      `<rect x="${W / 2 - 26}" y="${y}" width="52" height="2" rx="1" ` +
        `fill="${gold}" opacity="0.55"/>`,
    );
    y += 66;
  }

  // Body
  for (const line of shownBody) {
    if (line === "") {
      y += CONTENT_LINE * 0.55;
      continue;
    }
    parts.push(
      `<text x="${W / 2}" y="${y}" text-anchor="middle" ` +
        `font-family="${FONT}" font-size="${CONTENT_FONT}" fill="${textColor}">` +
        `${esc(line)}${truncated && line === shownBody[shownBody.length - 1] ? " …" : ""}</text>`,
    );
    y += CONTENT_LINE;
  }
  y += 40;

  // Counts
  parts.push(
    `<text x="${W / 2}" y="${y}" text-anchor="middle" ` +
      `font-family="${FONT}" font-size="30" fill="${gold}">` +
      `&#9829; ${fmtCount(post.likes_count)}&#160;&#160;&#160;&#8599; ${fmtCount(post.reposts_count)}&#160;&#160;&#160;&#128172; ${fmtCount(post.comments_count)}</text>`,
  );

  // Brand mark (top-left)
  parts.push(
    `<g>`
      + `<rect x="${PAD - 34}" y="64" width="76" height="76" rx="22" fill="${gold}" opacity="0.14"/>`
      + `<text x="${PAD + 4}" y="116" text-anchor="middle" font-family="${FONT}" font-size="44" font-weight="700" fill="${gold}">&#2358;</text>`
      + `<text x="${PAD + 62}" y="102" font-family="${FONT}" font-size="34" font-weight="700" fill="${textColor}">Shabdika</text>`
      + `<text x="${PAD + 62}" y="134" font-family="${FONT}" font-size="22" fill="${subColor}">Where words become feelings</text>`
    + `</g>`,
  );

  // Footer: author + date
  const author = post.author_username
    ? `— @${post.author_username}`
    : `— ${post.author_name || "Writer"}`;
  parts.push(
    `<text x="${W - PAD}" y="${H - 84}" text-anchor="end" font-family="${FONT}" ` +
      `font-size="28" font-weight="600" fill="${subColor}">${esc(author)}</text>`,
    `<text x="${W - PAD}" y="${H - 46}" text-anchor="end" font-family="${FONT}" ` +
      `font-size="24" fill="${subColor}" opacity="0.8">${esc(fmtDate(post.created_at))}</text>`,
    `<text x="${PAD}" y="${H - 46}" font-family="${FONT}" font-size="24" fill="${subColor}" opacity="0.8">Open the app: shabdika://post/${esc(post.id)}</text>`,
  );

  return `<?xml version="1.0" encoding="UTF-8"?>\n` +
    `<svg xmlns="http://www.w3.org/2000/svg" width="${W}" height="${H}" ` +
    `viewBox="0 0 ${W} ${H}">${parts.join("\n")}</svg>`;
}

function notFoundCardSvg(): string {
  const FONT = `-apple-system, 'Segoe UI', Roboto, 'Noto Sans Devanagari', sans-serif`;
  return `<?xml version="1.0" encoding="UTF-8"?>\n` +
    `<svg xmlns="http://www.w3.org/2000/svg" width="${W}" height="${H}" viewBox="0 0 ${W} ${H}">` +
    `<defs><radialGradient id="g" cx="50%" cy="0%" r="120%">` +
    `<stop offset="0%" stop-color="#3d1146"/><stop offset="45%" stop-color="#17091f"/>` +
    `<stop offset="100%" stop-color="#0d0713"/></radialGradient></defs>` +
    `<rect width="${W}" height="${H}" fill="url(#g)"/>` +
    `<text x="${W / 2}" y="560" text-anchor="middle" font-size="120">&#129494;</text>` +
    `<text x="${W / 2}" y="680" text-anchor="middle" font-family="${FONT}" font-size="52" font-weight="700" fill="#f3eef9">This post isn&#8217;t available</text>` +
    `<text x="${W / 2}" y="748" text-anchor="middle" font-family="${FONT}" font-size="32" fill="#b9a8d4">It may have been deleted, or the link is incomplete.</text>` +
    `<text x="${W / 2}" y="880" text-anchor="middle" font-family="${FONT}" font-size="34" font-weight="700" fill="#ffd76a">Open Shabdika — amazing writing is waiting</text>` +
    `<text x="${W / 2}" y="${H - 70}" text-anchor="middle" font-family="${FONT}" font-size="26" fill="#8d7cab">Shabdika &#183; Where words become feelings</text>` +
    `</svg>`;
}

async function uploadCard(path: string, svg: string): Promise<string | null> {
  try {
    const blob = new Blob([svg], { type: "image/svg+xml" });
    const { error } = await admin.storage
      .from(CARDS_BUCKET)
      .upload(path, blob, {
        contentType: "image/svg+xml",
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
    return redirect(id ? `${landingBase}?id=${encodeURIComponent(id)}` : landingBase);
  }

  const uuidOk = /^[0-9a-fA-F-]{8,40}$/.test(id);
  let post: PostRow | null = null;

  if (uuidOk) {
    try {
      const { data } = await admin
        .from("posts")
        .select(
          "id,type,title,content,caption,video_url,audio_url,cover_image_url,author_name,author_username,background_color,text_color,likes_count,reposts_count,comments_count,created_at",
        )
        .eq("id", id)
        .eq("is_deleted", false)
        .maybeSingle();
      post = data as PostRow | null;
    } catch (e) {
      console.error("share-landing: post fetch failed", e);
    }
  }

  if (!post) {
    const nf = await uploadCard(NOT_FOUND_CARD, notFoundCardSvg());
    return redirect(nf ??
      `https://play.google.com/store/apps/details?id=com.shabdika.app`);
  }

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
  // 4. Text-only poetry → generated branded SVG card.
  const svg = poemCardSvg(post);
  const cardUrl = await uploadCard(`${CARDS_PREFIX}/${post.id}.svg`, svg);
  if (cardUrl) return redirect(cardUrl);

  // Last resort.
  return redirect(`https://play.google.com/store/apps/details?id=com.shabdika.app`);
});
