#!/usr/bin/env bash
set -euo pipefail

SITE_URL="https://eee.buet.ac.bd/"

# Output directory that will be published to GitHub Pages
OUT_DIR="public"

# Canonical base: every mirrored page points to its counterpart on this site
PRIMARY_URL="https://eee.buet.ac.bd/"
BANNER_TEXT='This is a read-only mirror for availability. The authoritative website is <a href="https://eee.buet.ac.bd/" rel="noopener noreferrer">eee.buet.ac.bd</a>.'

# Sanity thresholds: refuse to deploy a crawl smaller than this
# (the origin homepage alone links to ~60 internal pages).
MIN_HTML_FILES="${MIN_HTML_FILES:-100}"
HOMEPAGE_MARKER="Electrical and Electronic Engineering"

rm -rf "${OUT_DIR}"
mkdir -p "${OUT_DIR}"

# Crawl and convert into a static, browsable mirror.
# Individual 404s/timeouts are tolerated; the sanity checks below decide
# whether the result is deployable.
set +e
wget \
  --mirror \
  --page-requisites \
  --convert-links \
  --adjust-extension \
  --no-host-directories \
  --execute robots=off \
  --retry-connrefused \
  --waitretry=2 \
  --tries=3 \
  --timeout=60 \
  --wait=2 \
  --random-wait \
  --no-verbose \
  --directory-prefix="${OUT_DIR}" \
  "${SITE_URL}"
WGET_RC=$?
set -e
echo "wget exit code: ${WGET_RC}"

# wget reports the lowest-numbered error when several occur, so a single
# network timeout (4) masks server errors (8). Accept 0/4/8 and rely on the
# content checks below; anything else (I/O, SSL, parse errors...) is fatal.
case "${WGET_RC}" in
  0|4|8) ;;
  *) echo "wget failed with exit code ${WGET_RC}; refusing to deploy."; exit 1 ;;
esac

# --- Sanity checks: never replace a good mirror with a broken crawl ---
if [ ! -f "${OUT_DIR}/index.html" ]; then
  echo "Error: ${OUT_DIR}/index.html not found after mirroring."
  find "${OUT_DIR}" -maxdepth 3 -type f -name "*.html" | head -n 30 || true
  exit 1
fi
if ! grep -q "${HOMEPAGE_MARKER}" "${OUT_DIR}/index.html"; then
  echo "Error: homepage does not contain '${HOMEPAGE_MARKER}'; origin likely returned an error page."
  exit 1
fi
HTML_COUNT=$(find "${OUT_DIR}" -type f -name "*.html" | wc -l)
FILE_COUNT=$(find "${OUT_DIR}" -type f | wc -l)
echo "Crawled ${HTML_COUNT} HTML files, ${FILE_COUNT} files total, $(du -sh "${OUT_DIR}" | cut -f1)."
if [ "${HTML_COUNT}" -lt "${MIN_HTML_FILES}" ]; then
  echo "Error: only ${HTML_COUNT} HTML files (< ${MIN_HTML_FILES}); refusing to deploy."
  exit 1
fi

# robots.txt must NOT block HTML pages, otherwise crawlers never see the
# per-page noindex. Non-HTML documents cannot carry a meta tag (and Pages
# cannot set X-Robots-Tag), so block crawling of those instead.
cat > "${OUT_DIR}/robots.txt" <<'EOF'
User-agent: *
Disallow: /*.pdf$
Disallow: /*.doc$
Disallow: /*.docx$
Disallow: /*.ppt$
Disallow: /*.pptx$
Disallow: /*.xls$
Disallow: /*.xlsx$
EOF

# Post-process HTML (no sed). For every page:
# - replace any robots meta with noindex, nofollow
# - replace any canonical (wget rewrites the origin's to a local path) with
#   the page's own URL on the primary site
# - insert a 5-second circular-countdown banner after <body ...> (once),
#   except on pages listed in NO_BANNER
OUT_DIR="${OUT_DIR}" PRIMARY_URL="${PRIMARY_URL}" BANNER_TEXT="${BANNER_TEXT}" python3 - <<'PY'
import os, re, sys
from urllib.parse import quote

out_dir = os.environ["OUT_DIR"]
primary_url = os.environ["PRIMARY_URL"].rstrip("/") + "/"
banner_text = os.environ["BANNER_TEXT"]

banner_html = (
    '<style data-mirror-banner-style="1">'
    '@keyframes mbn-ring{to{stroke-dashoffset:100.53}}'
    '@keyframes mbn-hide{0%,99%{opacity:1;visibility:visible}100%{opacity:0;visibility:hidden}}'
    '</style>'
    '<div data-mirror-banner="1" role="status" style="position:fixed; top:0; left:0; right:0; '
    'z-index:2147483647; box-sizing:border-box; padding:10px 12px; background:#fff3cd; '
    'color:#664d03; border-bottom:1px solid #ffecb5; font:14px/1.35 Arial, sans-serif; '
    'display:flex; align-items:center; gap:12px; animation:mbn-hide 5s linear forwards;">'
    '<svg width="36" height="36" viewBox="0 0 36 36" style="flex:none" aria-hidden="true">'
    '<circle cx="18" cy="18" r="16" fill="none" stroke="#ffecb5" stroke-width="3"/>'
    '<circle cx="18" cy="18" r="16" fill="none" stroke="#664d03" stroke-width="3" '
    'stroke-dasharray="100.53" stroke-dashoffset="0" transform="rotate(-90 18 18)" '
    'style="animation:mbn-ring 5s linear forwards"/>'
    '<text data-mirror-count="1" x="18" y="22.5" text-anchor="middle" font-size="13" '
    'font-family="Arial, sans-serif" fill="#664d03">5</text></svg>'
    f'<span>{banner_text}</span>'
    '<script>(function(){var s=Date.now(),b=document.currentScript.parentNode,'
    't=b.querySelector("[data-mirror-count]"),i=setInterval(function(){'
    'var r=5-Math.floor((Date.now()-s)/1000);'
    'if(r<=0){clearInterval(i);b.remove();}else{t.textContent=r;}},200);})();</script>'
    '</div>'
)
robots_meta = '<meta name="robots" content="noindex, nofollow">'

head_re = re.compile(r"<head\b[^>]*>", re.IGNORECASE)
body_re = re.compile(r"<body\b[^>]*>", re.IGNORECASE)
robots_re = re.compile(r"<meta\b[^>]*\bname\s*=\s*[\"']?robots[\"']?[^>]*>\s*", re.IGNORECASE)
canonical_re = re.compile(r"<link\b[^>]*\brel\s*=\s*[\"']?canonical[\"']?[^>]*>\s*", re.IGNORECASE)
banner_re = re.compile(r"data-mirror-banner\s*=\s*[\"']1[\"']", re.IGNORECASE)

# Pages that must never show the banner (origin paths, no extension/slashes)
NO_BANNER = {"about/event-showcase", "people/faculty-slideshow"}

def banner_allowed(rel_path: str) -> bool:
    p = rel_path.replace(os.sep, "/")
    if p.endswith(".html"):
        p = p[: -len(".html")]
    if p.endswith("/index"):
        p = p[: -len("/index")]
    return p.strip("/") not in NO_BANNER

def origin_url(rel_path: str) -> str:
    """Map a wget output path back to the origin URL.

    The origin uses extensionless URLs (/about/history), which wget
    --adjust-extension saves as about/history.html; /x/ is saved as
    x/index.html; ?query is kept in the filename before the added .html.
    """
    p = rel_path.replace(os.sep, "/")
    if p.endswith(".html"):
        p = p[: -len(".html")]
    if p == "index" or p.endswith("/index"):
        p = p[: -len("index")]
    path, sep, query = p.partition("?")
    url = primary_url + quote(path, safe="/:@-._~!$&'()*+,;=")
    if sep:
        url += "?" + quote(query, safe="=&/:@-._~!$'()*+,;")
    return url

def process(html: str, canonical_url: str, show_banner: bool = True) -> str:
    html = robots_re.sub("", html)
    html = canonical_re.sub("", html)
    m = head_re.search(html)
    if m:
        tags = f'\n{robots_meta}\n<link rel="canonical" href="{canonical_url}">'
        html = html[: m.end()] + tags + html[m.end():]
    if show_banner and not banner_re.search(html):
        m2 = body_re.search(html)
        if m2:
            html = html[: m2.end()] + "\n" + banner_html + "\n" + html[m2.end():]
    return html

count = banners = expected = 0
for root, _, files in os.walk(out_dir):
    for fn in files:
        if not fn.lower().endswith(".html"):
            continue
        path = os.path.join(root, fn)
        try:
            with open(path, "rb") as f:
                data = f.read()
            # Try utf-8; fall back to latin-1 (lossless round trip)
            try:
                text, enc = data.decode("utf-8"), "utf-8"
            except UnicodeDecodeError:
                text, enc = data.decode("latin-1"), "latin-1"

            rel = os.path.relpath(path, out_dir)
            allowed = banner_allowed(rel)
            new_text = process(text, origin_url(rel), allowed)
            if new_text != text:
                with open(path, "wb") as f:
                    f.write(new_text.encode(enc, errors="replace"))
            count += 1
            expected += allowed
            banners += allowed and bool(banner_re.search(new_text))
        except Exception as e:
            print(f"Warning: failed to process {path}: {e}", file=sys.stderr)

print(f"Processed {count} HTML files; banner present in {banners}/{expected} eligible pages.")
if expected and banners < expected * 0.9:
    sys.exit("Error: banner missing from more than 10% of pages.")
PY

echo "Mirror generated in: ${OUT_DIR}"
