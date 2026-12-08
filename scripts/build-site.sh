#!/bin/sh
# Builds the website from site/ into build/site: shared parts, the newest release (version,
# download links, size, checksums) and the site's address go into every page.
#
#   scripts/build-site.sh                                   for https://ntakivich.github.io/bmd
#   SITE_URL=http://localhost:8000 scripts/build-site.sh    to look at it locally:
#   python3 -m http.server -d build/site 8000
#
# Release data comes from GitHub through gh (logged in, or GH_TOKEN in CI). BMD_TAG picks a
# release other than the newest; SITE_OUT builds somewhere other than build/site.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/site"
OUT="${SITE_OUT:-$ROOT/build/site}"
REPO_NAME="Ntakivich/bmd"
SITE="${SITE_URL:-https://ntakivich.github.io/bmd}"
SITE="${SITE%/}"
# The path part of the address: "/bmd" for a project site, "" for a site at a domain's root.
BASE="$(printf '%s' "$SITE" | sed -E 's|^[a-z]+://[^/]+||')"

fail() { echo "build-site: $*" >&2; exit 1; }

# The newest published release, pre-releases included (gh release view would skip those).
TAG="${BMD_TAG:-$(gh release list --repo "$REPO_NAME" --exclude-drafts --limit 1 --json tagName --jq '.[0].tagName')}"
[ -n "$TAG" ] || fail "no release found"
VERSION="${TAG#v}"
DMG="bmd-$VERSION.dmg"
ZIP="bmd-$VERSION.zip"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
gh release download "$TAG" --repo "$REPO_NAME" --pattern "bmd-$VERSION.sha256" --dir "$WORK"
DMG_SHA="$(awk -v n="$DMG" '$2 == n { print $1 }' "$WORK/bmd-$VERSION.sha256")"
ZIP_SHA="$(awk -v n="$ZIP" '$2 == n { print $1 }' "$WORK/bmd-$VERSION.sha256")"
DMG_BYTES="$(gh release view "$TAG" --repo "$REPO_NAME" --json assets --jq ".assets[] | select(.name == \"$DMG\") | .size")"
[ -n "$DMG_SHA" ] && [ -n "$ZIP_SHA" ] && [ -n "$DMG_BYTES" ] || fail "release $TAG lacks $DMG, $ZIP or their checksums"

export BMD_SITE="$SITE" BMD_BASE="$BASE" BMD_REPO="https://github.com/$REPO_NAME" BMD_VERSION="$VERSION" BMD_TAG="$TAG"
export BMD_DMG_URL="https://github.com/$REPO_NAME/releases/download/$TAG/$DMG"
export BMD_ZIP_URL="https://github.com/$REPO_NAME/releases/download/$TAG/$ZIP"
export BMD_DMG_SHA="$DMG_SHA" BMD_ZIP_SHA="$ZIP_SHA"
BMD_DMG_SIZE="$(awk -v b="$DMG_BYTES" 'BEGIN { printf "%.1f MB", b / 1000000 }')"
export BMD_DMG_SIZE BMD_PARTS="$SRC/_partials"

rm -rf "$OUT"
mkdir -p "$OUT"
cp -R "$SRC/." "$OUT/"
# Underscored files and folders are sources of the build, not pages.
find "$OUT" -name '_*' -prune -exec rm -rf {} +
mkdir -p "$OUT/assets/fonts" "$OUT/assets/img"
cp "$ROOT/App/Resources/Fonts/"*.ttf "$ROOT/App/Resources/Fonts/"*OFL.txt "$OUT/assets/fonts/"
cp "$ROOT/docs/images/"*.png "$OUT/assets/img/"

find "$OUT" -name '*.html' | while read -r page; do
  # The page's folder, for marking its entry in the menu: "install" for install/index.html.
  SECTION="$(basename "$(dirname "$page")")"
  [ "$(dirname "$page")" = "$OUT" ] && SECTION=""
  # When the page last changed, from git; today for a page not committed yet.
  UPDATED_ISO="$(git -C "$ROOT" log -1 --format=%cs -- "site/${page#"$OUT"/}" 2>/dev/null || true)"
  [ -n "$UPDATED_ISO" ] || UPDATED_ISO="$(date +%Y-%m-%d)"
  UPDATED="$(printf '%s' "$UPDATED_ISO" | awk -F- '{ split("Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec", m, " "); printf "%d %s %s", $3, m[$2 + 0], $1 }')"
  BMD_SECTION="$SECTION" BMD_UPDATED="$UPDATED" BMD_UPDATED_ISO="$UPDATED_ISO" perl -0pi -e '
    BEGIN {
      for my $name (qw(head header footer logo monster)) {
        open my $file, "<", "$ENV{BMD_PARTS}/$name.html" or die "missing partial $name\n";
        local $/; my $text = <$file>; chomp $text; $part{uc $name} = $text;
      }
    }
    # Twice: the header and footer hold the logo.
    for my $pass (1 .. 2) { s/<!-- \@(HEAD|HEADER|FOOTER|LOGO|MONSTER) -->/$part{$1}/g }
    my $section = $ENV{BMD_SECTION};
    s{(<a href="\@BASE\@/\Q$section\E/")(>[A-Z]+</a>)}{$1 aria-current="page"$2} if length $section;
    s/\@(SITE|BASE|REPO|VERSION|TAG|DMG_URL|ZIP_URL|DMG_SHA|ZIP_SHA|DMG_SIZE|UPDATED_ISO|UPDATED)\@/$ENV{"BMD_$1"}/g;
  ' "$page"
done
if grep -rnE '@[A-Z_]+@|<!-- @' "$OUT" --include='*.html'; then fail "unfilled placeholders above"; fi

# Every page but the 404, home first, newest change from git when known.
{
  echo '<?xml version="1.0" encoding="UTF-8"?>'
  echo '<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">'
  (echo ./index.html; cd "$SRC" && find . -mindepth 2 -name index.html ! -path './_*' | LC_ALL=C sort) | while read -r page; do
    dir="$(dirname "$page" | sed 's|^\.||')"
    changed="$(git -C "$ROOT" log -1 --format=%cs -- "site/${page#./}" 2>/dev/null || true)"
    printf '  <url><loc>%s%s/</loc>' "$SITE" "$dir"
    [ -n "$changed" ] && printf '<lastmod>%s</lastmod>' "$changed"
    printf '</url>\n'
  done
  echo '</urlset>'
} > "$OUT/sitemap.xml"
# The same addresses as plain text, a second form Search Console accepts.
sed -n 's|.*<loc>\([^<]*\)</loc>.*|\1|p' "$OUT/sitemap.xml" > "$OUT/sitemap.txt"
printf 'User-agent: *\nAllow: /\n\nSitemap: %s/sitemap.xml\n' "$SITE" > "$OUT/robots.txt"

echo "built $OUT for $SITE (bmd $VERSION)"
